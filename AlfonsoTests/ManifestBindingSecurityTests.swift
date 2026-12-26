import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

private final class BarrierKeyMaker: SecretApprovalKeyMaker, @unchecked Sendable {
    let base = SoftwareApprovalKeyMaker()
    let gate: SecretTestGate
    init(_ gate: SecretTestGate) { self.gate = gate }
    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) { try base.makeKey() }
    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
        BarrierSigner(base: base.signer(keyData: keyData, publicKey: publicKey), gate: gate)
    }
}
private struct BarrierSigner: SecretApprovalSigner {
    let base: any SecretApprovalSigner
    let gate: SecretTestGate
    func publicKeyX963() throws(SecretFault) -> Data { try base.publicKeyX963() }
    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        await gate.wait()
        return try await base.sign(bytes, reason: reason)
    }
}

@MainActor @Suite struct ManifestBindingSecurityTests {
    typealias F = ManifestCardSamples
    let helper = ManifestBindingCardTests()

    func answered(_ decision: String = "allow") throws -> ElicitationRecord {
        try #require(ElicitationReplyParser.answerOutcome(data: F.body("phone-answer-" + decision)).record)
    }
    func reply(_ card: ElicitationRecord? = nil, raw: [String: Any]? = nil, conflict: Bool = false) throws -> String {
        let object = try raw ?? F.rawCard()
        return String(decoding: try JSONSerialization.data(withJSONObject: ["ok": !conflict, "code": conflict ? "conflict" : "", "elicitation": object]), as: UTF8.self)
    }
    func publish(_ raw: [String: Any], client: ManifestCardTestClient, store: ElicitationStore) async throws {
        await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)))
        _ = await store.loadRecord(id: ElicitationRecord.key("el_1", computer: 0))
    }
    func entry(approved: Bool = true) throws -> ManifestBindingJournal.Entry {
        .init(cardComputerKey: "computer-a", cardID: "el_1", vaultComputerKey: "computer-a",
              envelope: try ManifestBindingSamples.bytes(ManifestBindingSamples.sample("envelope"), "envelope_b64url"),
              effect: "fedeffect1:approval:test", approved: approved)
    }
    func journal() -> ManifestBindingJournal {
        ManifestBindingJournal(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func aDetailCardsAbsenceFromTheFirstListVetoesTheVaultWrite() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let gate = SecretTestGate()
        await client.holdVaultAdmission(on: gate)
        await client.vault.script(.manifestApprove, .errorFrame("store_busy"))
        let store = helper.setup(clients: [client])
        try await publish(F.rawCard(), client: client, store: store)
        let key = ElicitationRecord.key("el_1", computer: 0)
        let card = try #require(store.record(id: key))
        let model = store.manifestBindingModel(for: card)
        try #require(!store.everLoaded)
        let approval = Task { await model.allow(card, store: store) }
        await gate.waitUntilEntered()
        store.apply(page: ElicitationListPage(records: [], unreadable: []))
        await gate.release()
        await approval.value

        #expect(await client.bodies(.manifestApprove).isEmpty, "the missing card must veto the write before dispatch")
        #expect(!store.canAnswer(card))
    }

    @Test func aWithdrawalDuringVaultAdmissionStopsThePendingApproval() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let gate = SecretTestGate()
        await client.holdVaultAdmission(on: gate)
        await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        let store = helper.setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        let allow = Task { await model.allow(card, store: store) }
        await gate.waitUntilEntered()
        var withdrawn = try F.rawCard()
        withdrawn["state"] = "withdrawn"
        try await publish(withdrawn, client: client, store: store)
        await gate.release()
        await allow.value

        #expect(await client.bodies(.manifestApprove).isEmpty)
        #expect(model.pending == nil)
    }

    @Test func approvedFactSurvivesEveryNonAllowCardEnding() async throws {
        for ending in ["decline", "expired", "withdrawn"] {
            let client = ManifestCardTestClient()
            await helper.scriptHome(client)
            let gate = SecretTestGate()
            await client.vault.hold(.manifestApprove, on: gate)
            await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
            var raw = try F.rawCard()
            if ending == "decline" {
                let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
                raw = try #require(root["elicitation"] as? [String: Any])
            } else { raw["state"] = ending }
            let store = helper.setup(clients: [client])
            let card = try F.record()
            let model = store.manifestBindingModel(for: card)
            model.computerNames = ["Home One"]
            let task = Task { await model.allow(card, store: store) }
            await gate.waitUntilEntered()
            try await publish(raw, client: client, store: store)
            await gate.release()
            await task.value
            #expect(model.pending?.approved == true)
            #expect(model.status(card, store: store) == "Approved on Home One, but the request closed before its answer was recorded.")
            #expect(await client.bodies(.consentAnswer).isEmpty)
        }
    }

    @Test func staleCardsAreRejectedAfterDiscoveryAndAfterFaceID() async throws {
        for phase in ["discovery", "faceID"] {
            for change in ["declined", "withdrawn", "unreadable", "replaced"] {
                let client = ManifestCardTestClient()
                await helper.scriptHome(client)
                let gate = SecretTestGate()
                let maker = BarrierKeyMaker(gate)
                let keys = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker)
                let store = ElicitationStore(clients: [client], now: { F.now }, makeSecretSession: { client in
                    SecretVaultSession(client: client, keyStore: keys, deviceFingerprint: { ManifestBindingSamples.fingerprint }, clock: { F.now })
                }, manifestBindingJournal: journal())
                if phase == "discovery" { await client.vault.hold(.secretHome, on: gate) }
                let card = try F.record()
                let model = store.manifestBindingModel(for: card)
                let task = Task { await model.allow(card, store: store) }
                await gate.waitUntilEntered()
                var raw = try F.rawCard()
                switch change {
                case "declined": raw["state"] = "answered"; raw["answeredChoiceId"] = "decline"
                case "withdrawn": raw["state"] = "withdrawn"
                case "unreadable": raw = try F.rawCard("phone-refuse-mismatch")
                default:
                    let bytes = try ManifestBindingSamples.edited { $0["repo"] = "Other/Repository" }
                    var body = try #require(raw["manifestBinding"] as? [String: Any])
                    body["statement_b64url"] = Base64URL.encode(bytes)
                    body["repo"] = "Other/Repository"
                    body["statement_sha256"] = Hex.lowercase(Data(SHA256.hash(data: bytes)))
                    raw["manifestBinding"] = body
                }
                try await publish(raw, client: client, store: store)
                await gate.release()
                await task.value
                #expect(await client.bodies(.manifestApprove).isEmpty)
                #expect(await client.bodies(.consentAnswer).isEmpty)
                #expect(model.notice != ManifestBindingCard.expired)
                if change == "withdrawn" { #expect(model.status(card, store: store) == "This request was withdrawn.") }
                #expect(maker.base.signatures == (phase == "discovery" ? 0 : 1))
            }
        }
    }

    @Test func busyAnswerSlotQueuesWithoutLatchingAndProvedNotSentIsRetried() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        model.restore(try entry())
        let gate = SecretTestGate()
        await client.vault.hold(.consentAnswer, on: gate)
        let declineRoot = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
        var otherReply = try #require(declineRoot["elicitation"] as? [String: Any])
        otherReply["elicitationId"] = "other"
        await client.vault.script(.consentAnswer, .body(try reply(raw: otherReply)),
            .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        var otherRaw = try F.rawCard(); otherRaw["elicitationId"] = "other"
        let other = try ElicitationRecord(wire: otherRaw)
        let first = Task { await store.declineManifestBinding(other) }
        await gate.waitUntilEntered()
        let queued = SecretTestGate()
        store.onManifestAnswerQueued = { Task { await queued.release() } }
        let second = Task { await model.answer(card, store: store) }
        await queued.wait()
        // Releasing the occupied slot is the only event that permits dispatch.
        #expect(model.pending?.answerStarted == false)
        await gate.release()
        await first.value
        await second.value
        #expect(await client.bodies(.consentAnswer).count == 2)

        let retryClient = ManifestCardTestClient()
        let retryStore = helper.setup(clients: [retryClient])
        let retry = retryStore.manifestBindingModel(for: card)
        var saved = try entry(); saved.answerStarted = true; saved.answerEffect = "fedeffect1:answer:test"
        retry.restore(saved)
        await retryClient.vault.settle("fedeffect1:answer:test", .notSent)
        await retryClient.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        await retry.resolve(card, store: retryStore)
        #expect(await retryClient.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow")])
        #expect(await retryClient.bodies(.consentGet).isEmpty)
        #expect(ManifestBindingCard.allowed(retryStore.records[card.id] ?? card, envelope: saved.envelope))
    }
}

extension ManifestBindingSecurityTests {
    @Test func midVaultCallHasDurableUnknownMarkerAndNeverResends() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let gate = SecretTestGate()
        await client.vault.hold(.manifestApprove, on: gate)
        await client.vault.script(.manifestApprove, .lost)
        let disk = journal()
        let store = helper.setup(clients: [client], journal: disk)
        let card = try F.record()
        let task = Task { await store.manifestBindingModel(for: card).allow(card, store: store) }
        await gate.waitUntilEntered()
        let saved = try #require(disk.entry(cardComputerKey: "computer-a", cardID: "el_1"))
        #expect(saved.effect == nil && !saved.approved)
        let relaunched = helper.setup(clients: [client], journal: ManifestBindingJournal(folder: disk.folder))
        let restored = relaunched.manifestBindingModel(for: card)
        await restored.allow(card, store: relaunched)
        await restored.resolve(card, store: relaunched)
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(restored.stage == .unconfirmed)
        await gate.release(); await task.value
    }

    @Test func rawServerTextCannotReachEitherUncertainAnswerBranch() async throws {
        // Generic declined answers still use the shared lost-answer machinery.
        for tracked in [false, true] {
            let client = ManifestCardTestClient()
            await client.vault.setTracksEffects(tracked)
            if tracked { await client.vault.script(.consentAnswer, .lost) }
            else {
                await client.vault.script(.consentAnswer, .body("{\"ok\":false,\"code\":\"EVIL_SERVER_TEXT\",\"elicitation\":\(try String(decoding: JSONSerialization.data(withJSONObject: F.rawCard()), as: UTF8.self))}"))
            }
            await client.vault.always(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
            if tracked { await client.vault.settle("fedeffect1:1:test", .notSent) }
            let store = helper.setup(clients: [client])
            let card = try F.record()
            await store.declineManifestBinding(card)
            #expect(store.failure?.text.contains("EVIL_SERVER_TEXT") != true)
            #expect(store.failure?.text == ElicitationFailure.notAnsweredLine)
        }
    }

    @Test func terminalAllowNeedsDecisionStatementAndEnvelopeBinding() throws {
        let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-allow")) as? [String: Any])
        let raw = try #require(root["elicitation"] as? [String: Any])
        #expect(ManifestBindingCard.allowed(try ElicitationRecord(wire: raw), envelope: try entry().envelope))
        for field in ["decision", "statement_sha256", "envelope_sha256"] {
            var changed = raw
            var answer = try #require(raw["manifestBindingAnswer"] as? [String: Any])
            answer[field] = field == "decision" ? "decline" : String(repeating: "0", count: 64)
            changed["manifestBindingAnswer"] = answer
            #expect(!ManifestBindingCard.allowed(try ElicitationRecord(wire: changed), envelope: try entry().envelope))
        }
    }

    @Test func aReplyForAnotherCardKindOrStatementIsUnconfirmed() async throws {
        for field in ["elicitationId", "kind", "manifestBinding"] {
            let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-allow")) as? [String: Any])
            var changed = try #require(root["elicitation"] as? [String: Any])
            changed[field] = field == "manifestBinding" ? try F.rawCard("phone-refuse-mismatch")["manifestBinding"] : "other"
            let client = ManifestCardTestClient()
            await client.vault.script(.consentAnswer, .body(try reply(raw: changed)))
            let store = helper.setup(clients: [client])
            let card = try F.record()
            let model = store.manifestBindingModel(for: card)
            model.restore(try entry())
            await model.answer(card, store: store)
            #expect(model.stage == .unconfirmed)
            #expect(store.localState(id: card.id) != .answeredHere)
            #expect(model.pending?.approved == true)
        }
    }

    @Test func aHomeClaimMustNameTheReportingComputersOwnMember() {
        let h = SecretHomeTests.self
        let report = h.report(h.alphaKey, "Alpha", h.alphaMember, h.selfNamed(h.betaMember))
        let result = h.resolve([report])
        guard case .disagreement = result else { Issue.record("a home claim borrowed another paired member"); return }
    }

    @Test func permissionNamesAreBoundedNonemptyAndCannotCollapseToOneLabel() throws {
        let invalid: [[String: String]] = [[:], [String(repeating: "a", count: 65): "read"],
            ["a\u{2028}b": "read"], ["a\u{2029}b": "read"], ["a\u{202e}b": "read"],
            ["pull_requests": "read", "pull requests": "write"],
            Dictionary(uniqueKeysWithValues: (0..<65).map { ("p_\($0)", "read") })]
        for map in invalid {
            let bytes = try ManifestBindingSamples.edited { $0["installation_permissions"] = map }
            #expect(throws: ManifestBindingFault.invalid("installation_permissions")) {
                try ManifestBindingStatement(bytes: bytes, nowMillis: ManifestBindingSamples.now)
            }
        }
        let map = ["pull_requests": "read", "pull__requests": "write", "p0": "admin"]
        let bytes = try ManifestBindingSamples.edited { $0["installation_permissions"] = map }
        let statement = try ManifestBindingStatement(bytes: bytes, nowMillis: ManifestBindingSamples.now)
        #expect(Set(statement.installationPermissions.keys.map(ManifestBindingCard.permissionLabel)).count == map.count)
    }

    @Test func foundationControlCharactersIncludesCfButNotLineSeparators() {
        for scalar in "\u{202e}\u{2066}\u{200d}".unicodeScalars {
            #expect(scalar.properties.generalCategory == .format)
            #expect(CharacterSet.controlCharacters.contains(scalar))
        }
        #expect(!CharacterSet.controlCharacters.contains("\u{2028}"))
        #expect(!CharacterSet.controlCharacters.contains("\u{2029}"))
    }

    @Test func settledPhoneNotRegisteredInvalidatesCachedRegistrationAndNamesTheHome() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let session = store.secretSession(forComputer: 0)
        _ = await session.prepare()
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        model.computerNames = ["Home One"]
        model.restore(try entry(approved: false))
        await client.vault.settle("fedeffect1:approval:test", .moduleError("phone_not_registered"))
        await model.resolve(card, store: store)
        _ = await session.prepare()
        #expect(await client.bodies(.secretPhoneKeysRegister).count == 2)
        #expect(model.notice?.contains("Home One") == true)
    }

    @Test func repositoryApprovalsNeverAwaitExecutionReports() throws {
        #expect(!ElicitationCardPresentation.awaitsExecution(try answered()))
    }

    @Test func cancellationAfterRegistrationSaysNothingWasApproved() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let maker = SoftwareApprovalKeyMaker(); maker.signingRefusal = .authenticationRefused
        let store = helper.setup(clients: [client], maker: maker)
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        model.ownerCheck = .faceID
        await model.allow(card, store: store)
        #expect(await client.bodies(.secretPhoneKeysRegister).count == 1)
        #expect(model.notice == "Nothing was approved. Verifying it’s you didn’t complete.")
    }
}

extension ManifestBindingSecurityTests {
    @Test func damagedJournalsDisableAllowAndSaveFailuresDispatchNothing() async throws {
        for damage in ["corrupt", "unreadable", "save"] {
            let disk = journal()
            let card = try F.record()
            if damage == "corrupt" {
                try disk.save(entry())
                let url = try #require(FileManager.default.contentsOfDirectory(at: disk.folder, includingPropertiesForKeys: nil).first)
                try Data("broken json".utf8).write(to: url)
            } else if damage == "unreadable" {
                try Data("not a folder".utf8).write(to: disk.folder)
            }
            let client = ManifestCardTestClient()
            await helper.scriptHome(client)
            let store = helper.setup(clients: [client], journal: disk)
            let model = store.manifestBindingModel(for: card)
            if damage == "save" {
                // Make the checked-empty directory unusable while Face ID waits.
                let gate = SecretTestGate()
                await client.vault.hold(.secretPhoneKeysRegister, on: gate)
                let task = Task { await model.allow(card, store: store) }
                await gate.waitUntilEntered()
                try Data("not a folder".utf8).write(to: disk.folder)
                await gate.release(); await task.value
            } else { await model.allow(card, store: store) }
            #expect(await client.bodies(.manifestApprove).isEmpty)
            #expect(await client.bodies(.consentAnswer).isEmpty)
            #expect(model.stage == .unconfirmed || model.notice?.contains("save") == true)
        }
    }

    @Test func oneProposalCannotBeApprovedThroughTwoCards() async throws {
        let client = ManifestCardTestClient()
        let disk = journal()
        try disk.save(entry())
        let store = helper.setup(clients: [client], journal: disk)
        var raw = try F.rawCard(); raw["elicitationId"] = "duplicate"
        let duplicate = try ElicitationRecord(wire: raw)
        let model = store.manifestBindingModel(for: duplicate)
        await model.allow(duplicate, store: store)
        #expect(model.stage == .unconfirmed)
        #expect(await client.requests.isEmpty)
    }

    @Test func anUnknownAnswerEffectSurvivesRelaunchAndRetriesOnlyTheSameAnswer() async throws {
        let client = ManifestCardTestClient()
        let disk = journal()
        let store = helper.setup(clients: [client], journal: disk)
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        model.restore(try entry())
        await client.vault.setTracksEffects(true)
        await client.vault.script(.consentAnswer, .lost)
        await client.vault.script(.consentGet, .lost)
        await model.answer(card, store: store)
        let saved = try #require(disk.entry(cardComputerKey: "computer-a", cardID: "el_1"))
        #expect(saved.answerEffect == "fedeffect1:1:test")
        let relaunched = helper.setup(clients: [client], journal: ManifestBindingJournal(folder: disk.folder))
        await client.vault.settle("fedeffect1:1:test", .lookupFailed(.timedOut))
        await client.vault.script(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        await relaunched.manifestBindingModel(for: card).resolve(card, store: relaunched)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow"), try F.answerParams("phone-answer-allow")])
        #expect(await client.bodies(.manifestApprove).isEmpty)
    }

    @Test func refusedAnswerRemainsOwedAndRetriesWithoutResigning() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        model.restore(try entry())
        await client.vault.script(.consentAnswer, .errorFrame("consent_unavailable"), .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        await client.vault.script(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
        await model.answer(card, store: store)
        #expect(await client.bodies(.consentAnswer).count == 2)
        #expect(model.stage == .finished)
        #expect(await client.bodies(.manifestApprove).isEmpty)
    }

    @Test func unknownOrDisagreeingAgentNamesFallBackToTheSignedID() throws {
        let id = try ManifestBindingSamples.statement().agentID
        let directory = AgentCreatureDirectory()
        #expect(ManifestBindingCard.agent(id, directory: directory) == nil)
        directory.update([.init(agentID: id, name: "", harness: "a", session: "1", creature: nil)])
        #expect(ManifestBindingCard.agent(id, directory: directory) == nil)
        directory.update([.init(agentID: id, name: "Alfonso", harness: "a", session: "1", creature: nil),
                          .init(agentID: id, name: "Another", harness: "b", session: "2", creature: nil)])
        #expect(ManifestBindingCard.agent(id, directory: directory) == nil)
        #expect(ManifestBindingCard.heading(statement: try ManifestBindingSamples.statement(), agentName: nil).contains(id))
    }
}

extension ManifestBindingSecurityTests {
    @Test func aConflictingDeclineDuringTheCardAnswerCannotEraseVaultApproval() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        model.computerNames = ["Home One"]; model.restore(try entry())
        let gate = SecretTestGate()
        await client.vault.hold(.consentAnswer, on: gate)
        let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
        let declined = try #require(root["elicitation"] as? [String: Any])
        await client.vault.script(.consentAnswer, .body(try reply(raw: declined, conflict: true)))
        let task = Task { await model.answer(card, store: store) }
        await gate.waitUntilEntered()
        #expect(model.pending?.answerStarted == true)
        await gate.release(); await task.value
        #expect(model.pending?.approved == true)
        #expect(model.status(card, store: store) == "Approved on Home One, but the request closed before its answer was recorded.")
    }

    @Test func failedProgressSaveAfterVaultAcceptanceKeepsTheFactAndSendsNoAnswer() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let gate = SecretTestGate()
        await client.vault.hold(.manifestApprove, on: gate)
        await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        let disk = journal(); let store = helper.setup(clients: [client], journal: disk)
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        let task = Task { await model.allow(card, store: store) }
        await gate.waitUntilEntered()
        try FileManager.default.removeItem(at: disk.folder)
        try Data("not a directory".utf8).write(to: disk.folder)
        await gate.release(); await task.value
        #expect(model.pending?.approved == true)
        #expect(model.stage == .unconfirmed)
        #expect(model.notice == "This phone couldn't save the approval's progress.")
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }
}

extension ManifestBindingSecurityTests {
    @Test func removedPendingCardCannotSignWhileItsHeldRecordStillLooksPending() async throws {
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let raw = try F.rawCard()
        let firstPage = try String(decoding: JSONSerialization.data(withJSONObject: ["revision": "one", "records": [raw]]), as: UTF8.self)
        await client.vault.script(.consentListPending, .body(firstPage), .body("{\"revision\":\"two\",\"records\":[]}"))
        let store = helper.setup(clients: [client])
        _ = await store.refresh()
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        let gate = SecretTestGate(); await client.vault.hold(.secretHome, on: gate)
        let task = Task { await model.allow(card, store: store) }
        await gate.waitUntilEntered()
        _ = await store.refresh()
        #expect(store.settledElsewhereIDs.contains(card.id))
        #expect(store.records[card.id]?.isPending == true)
        await gate.release(); await task.value
        #expect(await client.bodies(.secretPhoneKeysRegister).isEmpty)
        #expect(await client.bodies(.manifestApprove).isEmpty)
        #expect(model.status(card, store: store) == "This request is no longer pending.")
    }

    @Test func aSettledRefusalNamesTheResolvedHomeRatherThanTheFilingComputer() async throws {
        let filer = ManifestCardTestClient()
        let home = ManifestCardTestClient(SecretFakeVault(computerID: "home", memberID: SecretHomeTests.gammaMember))
        let store = helper.setup(clients: [filer, home])
        let card = try F.record(); let model = store.manifestBindingModel(for: card)
        model.computerNames = ["Filer", "Home Two"]
        var saved = try entry(approved: false)
        saved = .init(cardComputerKey: saved.cardComputerKey, cardID: saved.cardID, vaultComputerKey: "home",
                      envelope: saved.envelope, effect: saved.effect, approved: false)
        model.restore(saved)
        await home.vault.settle("fedeffect1:approval:test", .moduleError("phone_not_registered"))
        await model.resolve(card, store: store)
        #expect(model.notice == "Home Two doesn't have this phone's approval key yet.")
    }
}

extension ManifestBindingSecurityTests {
    @Test func anInconsistentTerminalAllowIsNeverReportedAsAllowedOrClosedBeforeAnswer() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let pendingCard = try F.record()
        let model = store.manifestBindingModel(for: pendingCard)
        model.computerNames = ["Home One"]; model.restore(try entry())
        let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-allow")) as? [String: Any])
        var raw = try #require(root["elicitation"] as? [String: Any])
        var answer = try #require(raw["manifestBindingAnswer"] as? [String: Any])
        answer["envelope_sha256"] = String(repeating: "0", count: 64)
        raw["manifestBindingAnswer"] = answer
        try await publish(raw, client: client, store: store)
        #expect(model.status(pendingCard, store: store) == "Approved on Home One. The request's answer couldn't be confirmed.")
    }
}

extension ManifestBindingSecurityTests {
    @Test func refusedAnswersReadBeforeRetryingAndDoNotRetryClosedCards() async throws {
        for recovered in [false, true] {
            for code in ["consent_unavailable", "future_refusal"] {
                for closed in [false, true] {
                    let client = ManifestCardTestClient()
                    let store = helper.setup(clients: [client])
                    let card = try F.record()
                    let model = store.manifestBindingModel(for: card)
                    var saved = try entry()
                    if recovered {
                        saved.answerStarted = true
                        saved.answerEffect = "fedeffect1:refusal:test"
                        await client.vault.settle("fedeffect1:refusal:test", .moduleError(code))
                    } else {
                        await client.vault.script(.consentAnswer, .errorFrame(code))
                    }
                    model.restore(saved)
                    let readBody: Data
                    if closed {
                        let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
                        readBody = try JSONSerialization.data(withJSONObject: #require(root["elicitation"]))
                    } else { readBody = try F.body("phone-get") }
                    await client.vault.script(.consentGet, .body(String(decoding: readBody, as: UTF8.self)))
                    await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
                    if recovered { await model.resolve(card, store: store) }
                    else { await model.answer(card, store: store) }
                    var expected = recovered ? [String]() : [FedOperation.consentAnswer.rawValue]
                    expected.append(FedOperation.consentGet.rawValue)
                    if !closed { expected.append(FedOperation.consentAnswer.rawValue) }
                    #expect(await client.requests.map(\.0) == expected)
                    #expect(await client.bodies(.manifestApprove).isEmpty)
                    #expect(model.stage == .finished)
                    #expect(model.pending?.approved == true)
                    #expect(store.records[card.id]?.answeredChoiceID == (closed ? "decline" : "allow"))
                    if !closed {
                        let answers = await client.bodies(.consentAnswer)
                        #expect(answers.allSatisfy { $0 == (try? F.answerParams("phone-answer-allow")) })
                    }
                }
            }
        }
    }

    @Test func aRefusedRetryStaysUnconfirmedWithoutAThirdAnswer() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        model.restore(try entry())
        await client.vault.script(.consentAnswer, .errorFrame("consent_unavailable"), .errorFrame("future_refusal"))
        await client.vault.script(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
        await model.answer(card, store: store)
        #expect(await client.requests.map(\.0) == [FedOperation.consentAnswer.rawValue, FedOperation.consentGet.rawValue, FedOperation.consentAnswer.rawValue])
        #expect(model.stage == .unconfirmed)
        #expect(await client.bodies(.manifestApprove).isEmpty)
    }
}

extension ManifestBindingSecurityTests {
    /// A decline whose reply is lost without an effect id stays awaited while
    /// the card read back can't be matched to the request answered, here a
    /// copy without its statement. It isn't sent again, and a later read of
    /// the same card settles it.
    @Test func aNoEffectDeclineReadBackAsAnotherCardStaysAwaitedUntilAValidRead() async throws {
        let client = ManifestCardTestClient()
        let store = helper.setup(clients: [client])
        let card = try F.record()
        let root = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
        let declined = try #require(root["elicitation"] as? [String: Any])
        var unmatched = declined
        unmatched.removeValue(forKey: "manifestBinding")
        await client.vault.script(.consentAnswer, .lost)
        for copy in [unmatched, declined] {
            await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: copy), as: UTF8.self)))
        }
        await store.declineManifestBinding(card)

        #expect(store.failure?.text == "The request's answer couldn't be confirmed.")
        #expect(store.localState(id: card.id) == .settling)
        #expect(!store.canAnswer(card))
        await store.declineManifestBinding(card)
        #expect(await client.bodies(.consentAnswer).count == 1)

        await store.resolveAwaitedAnswer(id: card.id)
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(await client.bodies(.consentAnswer).count == 1)
    }
}
