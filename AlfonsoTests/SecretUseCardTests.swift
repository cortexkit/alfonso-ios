import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Cingulate's two served `secret_use` samples, pinned and read through the
/// app's decoders.
struct SecretUseSampleTests {
    /// Both samples are the bytes the brief and the folder's SHA256SUMS name.
    @Test func theSamplesArePinnedByteForByte() throws {
        let single = try SecretUseSamples.bytes("single-phone-get.json")
        let batch = try SecretUseSamples.bytes("batch-phone-get.json")
        #expect(SecretUseSamples.sha256(single) == SecretUseSamples.singleSHA256)
        #expect(SecretUseSamples.sha256(batch) == SecretUseSamples.batchSHA256)
        #expect(single.count == 1_439)
        #expect(batch.count == 2_196)

        let sums = String(decoding: try SecretUseSamples.bytes("SHA256SUMS"), as: UTF8.self)
        let listed = Dictionary(uniqueKeysWithValues: sums.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return (String(parts[1]), String(parts[0]))
        })
        #expect(listed["single-phone-get.json"] == SecretUseSamples.singleSHA256)
        #expect(listed["batch-phone-get.json"] == SecretUseSamples.batchSHA256)
        #expect(listed["README.md"] == SecretUseSamples.sha256(try SecretUseSamples.bytes("README.md")))
        // The vault vector file the samples were filed from is the one this
        // app already pins.
        #expect(listed["secret-approval-v1.json"] == SecretVectors.fileSHA256)
    }

    @Test func theSingleCardDecodes() throws {
        let record = try SecretUseSamples.record("single-phone-get.json")
        #expect(record.isSecretUse)
        #expect(record.elicitationID == "el_1")
        #expect(record.isPending)
        #expect(record.options.map(\.id) == ["allow", "decline"])
        #expect(record.secretUseItems?.count == 1)
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        let statement = try #require(items.first?.statement)
        #expect(items.first?.readable?.request.statement == (try SecretVectors.cases()[0].statementBytes[0]))
        #expect(statement.agentID == "agent-A")
        #expect(statement.secret.name == "key")
        #expect(SecretUseCard.bodyProblem(record) == nil)
        #expect(SecretUseCard.earliestExpiry(items) == record.expiresAtMs)
        #expect(SecretUseCard.offeredDurations(items) == [.once, .hour, .session, .permanent])
    }

    @Test func theBatchCardDecodes() throws {
        let record = try SecretUseSamples.record("batch-phone-get.json")
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.readable != nil })
        #expect(items.map(\.requestID) == [SecretUseSamples.firstID, SecretUseSamples.secondID])
        #expect(items[1].statement?.requestID == SecretUseSamples.secondID)
        #expect(SecretUseCard.earliestExpiry(items) == 1_700_000_600_000)
    }
}

/// The secret-use feature is declared on device builds only: a simulator has
/// no Secure Enclave and must never be offered these cards.
struct SecretUseFeatureTests {
    @Test func theFeatureIsDeclaredOnDevicesOnly() {
        let declared = CingulateClientFeatures.declared
        #expect(declared.first == ElicitationWireKeys.featureOptionGroup)
        #expect(ElicitationWireKeys.featureSecretUseApproval == "secret-use-approval")
        #if targetEnvironment(simulator)
        #expect(!declared.contains("secret-use-approval"))
        #else
        #expect(declared.contains("secret-use-approval"))
        #endif
    }

    /// A device reads fleet-mode cards too (`secret-use-envelope`), on the
    /// card list and each opened card; without it Cingulate hides them.
    /// Ordinary answers, a forwarded card's included, keep their features,
    /// and only a fleet allow declares it.
    @Test func fleetCardsAreReadOnDevicesOnly() {
        #expect(ElicitationWireKeys.featureSecretUseEnvelope == "secret-use-envelope")
        #expect(CingulateClientFeatures.device.filter { $0 == "secret-use-envelope" }.count == 1)
        #expect(CingulateClientFeatures.fleetSecretUseAnswer
            == ["secret-use-approval", "secret-use-envelope", "secret-hour", "secret-sign-in"])
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("secret-use-envelope"))
        #else
        #expect(CingulateClientFeatures.declared.contains("secret-use-envelope"))
        #endif
    }
}

/// Each statement is read strictly; an item that doesn't match is unreadable
/// and can't be allowed.
@MainActor
struct SecretUseStatementParseTests {
    @Test func anItemThatDoesNotMatchIsUnreadable() throws {
        let good = try SecretUseSamples.statement()
        var pretty = try SecretUseSamples.statementObject()
        pretty["agent_id"] = "agent-A"
        // The same content, not in JCS form: spaces and unsorted keys.
        let notCanonical = try JSONSerialization.data(withJSONObject: pretty, options: [.prettyPrinted])
        let wrongTag = try SecretUseSamples.statement { $0["v"] = "ck-secret-use-statement/v3" }
        let extraKey = try SecretUseSamples.statement { $0["agent"] = "ALF" }
        let unknownCoverage = try SecretUseSamples.statement { $0["coverage"] = "everyone" }
        let record = try SecretUseSamples.record(items: [
            (SecretUseSamples.firstID, good),
            (SecretUseSamples.firstID, notCanonical),
            (SecretUseSamples.firstID, wrongTag),
            (SecretUseSamples.firstID, extraKey),
            (SecretUseSamples.secondID, good),  // names the first request, not this one
            (SecretUseSamples.firstID, unknownCoverage),
            (nil, good),
            (SecretUseSamples.firstID, nil),
            (SecretUseSamples.firstID, good),  // a second item for one request
        ])
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        #expect(items.map { $0.readable != nil } == [true, false, false, false, false, false, false, false, false])

        // A card whose only item is unreadable offers no Allow.
        let lone = try SecretUseSamples.record(items: [(SecretUseSamples.firstID, notCanonical)])
        let model = SecretUseCardModel()
        #expect(model.allowBlocker(lone, items: SecretUseCard.items(lone, members: .oneFakeVault), nowMillis: 1_700_000_000_000)
            == SecretUseCard.unreadableLine)
        // The good statement alone is allowable.
        let fine = try SecretUseSamples.record(items: [(SecretUseSamples.firstID, good)])
        #expect(model.allowBlocker(fine, items: SecretUseCard.items(fine, members: .oneFakeVault), nowMillis: 1_700_000_000_000) == nil)
        #expect(model.allowBlocker(fine, items: SecretUseCard.items(fine, members: .oneFakeVault), nowMillis: 1_700_000_600_000)
            == "This request has expired. The Fonso has to ask again.")
    }

    /// The layer's parser refuses non-canonical bytes by itself.
    @Test func theParserRefusesBytesOutsideJCS() throws {
        let canonical = try SecretUseSamples.statement()
        #expect(try SecretUseStatement(bytes: canonical).agentID == "agent-A")
        var spaced = canonical
        spaced.insert(0x20, at: 1)
        #expect(throws: SecretReplyFault.malformed("statement")) { try SecretUseStatement(bytes: spaced) }
        let text = String(decoding: canonical, as: UTF8.self)
        let escaped = Data(text.replacingOccurrences(of: "/repos/a", with: "\\/repos\\/a").utf8)
        #expect(throws: SecretReplyFault.malformed("statement")) { try SecretUseStatement(bytes: escaped) }
    }
}

/// The agent is named by the statement's signed `agent_id`, from this phone's
/// own agent list, in all four cases. None hides Allow.
@MainActor
struct SecretUseAgentTests {
    private let directory = SecretUseSamples.directory()
    private func lookup(_ id: String) -> AgentCreatureDirectory.Entry? { directory.entry(agentID: id) }

    private func subject(_ id: String?, label: String) -> ElicitationRecord.Subject {
        .init(agentID: id, headAgentID: id, label: label)
    }

    @Test func aKnownAgentIsNamedFromTheAgentList() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement())
        let agent = SecretUseCard.agent(for: statement, subject: subject("agent-A", label: "agent-A"), lookup: lookup)
        #expect(agent.identity == .known(name: "ALF"))
        #expect(agent.title == "ALF")
        #expect(agent.note == nil)
        #expect(agent.mismatchWarning == nil)
    }

    @Test func aSubjectNamingSomeoneElseIsWarnedAbout() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement())
        let known = SecretUseCard.agent(for: statement, subject: subject("agent-B", label: "agent-B"), lookup: lookup)
        #expect(known.identity == .known(name: "ALF"), "the statement names the agent, not the subject")
        #expect(known.mismatchWarning == "The request calls itself PLEX.")
        let stranger = SecretUseCard.agent(for: statement, subject: subject("agent-Z", label: "Zed"), lookup: lookup)
        #expect(stranger.mismatchWarning == "The request calls itself Zed.")
    }

    @Test func theWorkerSamplesMatchTheirManifest() throws {
        let vectors = try SecretWorkerSamples.vectors()
        #expect(Set(vectors.compactMap { $0["case"] as? String }) == [
            "worker-local-v1", "worker-forwarded-v2", "worker-multi-host-v3", "worker-without-agent", "worker-grant-secret-list",
        ])
        let sums = try String(contentsOf: SecretWorkerSamples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums == SecretWorkerSamples.digest + "  secret-worker-agent-v1.json\n")
    }

    @Test(arguments: ["worker-local-v1", "worker-forwarded-v2", "worker-multi-host-v3"])
    func aWorkerNamesItsHeadWithoutClaimingTheHeadAsked(_ name: String) throws {
        let creature = UIImage(systemName: "hare.fill")
        let directory = SecretUseSamples.directory(creature: creature)
        let bytes = try SecretWorkerSamples.statement(name)
        let vector = try SecretWorkerSamples.vector(name)
        #expect(SecretUseSamples.sha256(bytes) == vector["statement_sha256"] as? String)
        let statement = try SecretUseStatement(bytes: bytes)
        #expect(statement.scope.kind == "worker")
        #expect(statement.agentID == "agent_x")
        let agent = SecretUseCard.agent(
            for: statement,
            subject: .init(agentID: "worker-7", headAgentID: "agent_x", label: "ALF", viaWorker: true)
        ) { directory.entry(agentID: $0) }
        #expect(agent.identity == .known(name: "ALF"))
        #expect(agent.title == "A worker of ALF")
        #expect(SecretUseAgentRow(agent: agent, askedFrom: nil).accessibilityLabel == "A worker of ALF")
        #expect(agent.asker.title == "A worker of ALF")
        #expect(agent.creature === creature)
        #expect(agent.tint == directory.entry(agentID: "agent_x")?.tint)
        #expect(agent.mismatchWarning == nil, "the subject's headAgentID names the signed agent")
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        let members = statement.askingMemberID == nil ? SecretVaultMembers.oneFakeVault
            : SecretVaultMembers(memberIDs: [SecretForwardedVectors.askingMemberID, SecretForwardedVectors.homeMemberID])
        #expect(SecretUseCard.items(record, members: members).first?.statement == statement)
        let asker = SecretUseCard.asker(record, members: members) { directory.entry(agentID: $0) }
        #expect(asker.title == "A worker of ALF asks")
        #expect(asker.creature === creature)
        #expect(asker.tint == agent.tint)
    }

    @Test func anUnknownWorkerHeadIsNotPresentedAsTheWorkerID() throws {
        let bytes = try SecretWorkerSamples.statement()
        let statement = try SecretUseStatement(bytes: bytes)
        let unknown: (String) -> AgentCreatureDirectory.Entry? = { _ in nil }
        let agent = SecretUseCard.agent(for: statement, subject: subject("agent_x", label: "agent_x"), lookup: unknown)
        #expect(agent.title == "A worker of a Fonso this phone doesn't know")
        #expect(agent.creature == nil)
        #expect(agent.tint == .neutral)
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        #expect(SecretUseCard.asker(record, members: .oneFakeVault, lookup: unknown).title
            == "A worker of a Fonso this phone doesn't know asks")
    }

    @Test func aWorkerWithoutAnAgentKeepsTheUnnamedWording() throws {
        let bytes = try SecretWorkerSamples.statement("worker-without-agent")
        let vector = try SecretWorkerSamples.vector("worker-without-agent")
        #expect(SecretUseSamples.sha256(bytes) == vector["statement_sha256"] as? String)
        let statement = try SecretUseStatement(bytes: bytes)
        let agent = SecretUseCard.agent(for: statement, subject: subject(nil, label: "AFT"), lookup: lookup)
        #expect(agent.title == "No Fonso was named")
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        #expect(SecretUseCard.asker(record, members: .oneFakeVault, lookup: lookup).title == "A Fonso asks")
    }

    @Test(arguments: [
        ("head", "head", "ALF asks"),
        ("worker", "worker", "A worker of ALF asks"),
        ("head", "worker", "A Fonso asks"),
        ("worker", "head", "A Fonso asks"),
        ("future-scope", "future-scope", "A Fonso asks"),
    ])
    func theTopBarNamesOnlyAUniformHeadOrWorkerScope(_ first: String, _ second: String, _ title: String) throws {
        func bytes(_ id: String, kind: String) throws -> Data {
            if kind == "worker" { return try SecretWorkerSamples.statement(requestID: id) }
            return try SecretUseSamples.statement { object in
                object["request_id"] = id
                object["agent_id"] = "agent_x"
                var scope = object["scope"] as? [String: Any] ?? [:]
                scope["kind"] = kind
                object["scope"] = scope
            }
        }
        let record = try SecretUseSamples.record(items: [
            (SecretUseSamples.firstID, bytes(SecretUseSamples.firstID, kind: first)),
            (SecretUseSamples.secondID, bytes(SecretUseSamples.secondID, kind: second)),
        ])
        let asker = SecretUseCard.asker(record, members: .oneFakeVault, lookup: lookup)
        #expect(SecretUseCard.items(record, members: .oneFakeVault).allSatisfy { $0.readable != nil })
        #expect(asker.title == title)
        #expect(asker.tint == (title == "A Fonso asks" ? .neutral : directory.entry(agentID: "agent_x")?.tint))
    }

    @Test func anUnknownIDIsShownRaw() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement { $0["agent_id"] = "agent-Q" })
        let agent = SecretUseCard.agent(for: statement, subject: subject("agent-Q", label: "agent-Q"), lookup: lookup)
        #expect(agent.identity == .unknown(id: "agent-Q"))
        #expect(agent.title == "agent-Q")
        #expect(agent.note == "Not one of your Fonsos.")
        #expect(agent.mismatchWarning == nil)
    }

    /// A subject without ids whose label names another agent is warned about
    /// too, by the label. A label that is the agent's own name in any case,
    /// or only its id, is not; nor is a worker's card, whose label names its
    /// head agent; nor a label for an agent this phone doesn't know.
    @Test func aLabelNamingSomeoneElseIsWarnedAbout() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement())
        func warning(_ subject: ElicitationRecord.Subject, _ statement: SecretUseStatement) -> String? {
            SecretUseCard.agent(for: statement, subject: subject, lookup: lookup).mismatchWarning
        }
        #expect(warning(.init(agentID: nil, headAgentID: nil, label: "PLEX"), statement)
            == "The request calls itself PLEX.")
        #expect(warning(.init(agentID: "agent-A", headAgentID: "agent-A", label: "Mallory"), statement)
            == "The request calls itself Mallory.", "matching ids don't excuse a label naming someone else")
        #expect(warning(.init(agentID: nil, headAgentID: nil, label: " alf "), statement) == nil)
        #expect(warning(.init(agentID: nil, headAgentID: nil, label: "agent-A"), statement) == nil)
        #expect(warning(.init(agentID: nil, headAgentID: nil, label: ""), statement) == nil)
        #expect(warning(.init(agentID: "agent-A", headAgentID: "agent-A", label: "ALF", viaWorker: true), statement)
            == nil, "a worker's card names its head")
        let stranger = try SecretUseStatement(bytes: SecretUseSamples.statement { $0["agent_id"] = "worker-7" })
        #expect(warning(.init(agentID: nil, headAgentID: nil, label: "ALF", viaWorker: true), stranger) == nil,
                "an id this phone doesn't know can't be checked against a label")
    }

    @Test func aNullIDSaysNoAgentWasNamed() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement { $0["agent_id"] = NSNull() })
        let agent = SecretUseCard.agent(for: statement, subject: subject(nil, label: "AFT"), lookup: lookup)
        #expect(agent.identity == .unnamed)
        #expect(agent.title == "No Fonso was named")
        #expect(agent.mismatchWarning == nil)
    }

    @Test(arguments: [false, true])
    func onlyFleetCardsRequireAnAgentToOfferAllow(_ fleet: Bool) throws {
        for agentID in ["agent-Q", NSNull()] as [Any] {
            let bytes = try SecretUseSamples.statement { statement in
                statement["request_id"] = SecretUseSamples.firstID
                statement["agent_id"] = agentID
                if fleet {
                    statement["v"] = SecretUseStatement.fleetTag
                    statement["mode"] = "fleet"
                    statement["durations"] = ["once"]
                }
            }
            let record = try SecretUseSamples.record(
                items: [(SecretUseSamples.firstID, bytes)],
                subject: ["agentId": "agent-B", "headAgentId": "agent-B", "label": "PLEX"])
            let model = SecretUseCardModel()
            let items = SecretUseCard.items(record, members: .oneFakeVault)
            try #require(items.first?.statement?.isFleet == fleet)
            let offersAllow = !fleet || agentID is String
            #expect(model.offersAllow(items) == offersAllow)
            #expect((model.allowBlocker(record, items: items, nowMillis: 1_700_000_000_000) == nil) == offersAllow)
        }
    }
}

/// Allow, Decline and every way they end, over a fake computer that serves
/// both the vault and Cingulate and records every call in order.
@MainActor
struct SecretUseFlowTests {
    private let fixture = SecretSessionFixture()
    private let now = SecretSessionFixture.issuedAt

    private func store() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { _ in fixture.session() })
    }

    private func single() throws -> ElicitationRecord {
        try SecretUseSamples.record("single-phone-get.json")
    }

    private func allow(
        _ record: ElicitationRecord, in store: ElicitationStore, duration: SecretModule.Duration = .hour
    ) async -> SecretUseCardModel {
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = duration
        await model.allow(record, store: store, computer: "Studio", now: now)
        return model
    }

    @Test(arguments: SignedAllowOptionVariant.allCases)
    func noSignedAllowWithoutOneOrdinaryGrant(_ variant: SignedAllowOptionVariant) async throws {
        let original = try single()
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        try #require(SecretUseCardModel().allowBlocker(original,
            items: SecretUseCard.items(original, members: .oneFakeVault), nowMillis: nowMillis) == nil)
        var object = try SecretUseSamples.singleObject()
        try variant.apply(to: &object)
        let record = try ElicitationRecord(wire: object)
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        let store = store()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = .hour
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))

        try #require(store.canAnswer(record))
        #expect(model.allowBlocker(record, items: items, nowMillis: nowMillis) == SecretUseCard.unreadableLine)
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(model.stage == .choosing)
        await fixture.expectSignedAllowRefused(record, in: store)
    }

    enum DeclineOptions: String, CaseIterable {
        case renamed, groupedOnly, ambiguous
    }

    @Test(arguments: DeclineOptions.allCases, [false, true])
    func specializedDeclineRequiresOneOrdinaryChoiceAndFallbackSendsTheDefaultNo(_ variant: DeclineOptions, inputsUnreadable: Bool) async throws {
        for var object in [try SecretUseSamples.singleObject(), try FlowSecretsSamples.phoneObject()] {
            let choice = "not_now"
            var options = try #require(object["options"] as? [[String: Any]])
            let decline = try #require(options.firstIndex { $0["effect"] as? String == "decline" })
            options[decline]["id"] = choice
            switch variant {
            case .renamed: break
            case .groupedOnly: options[decline]["group"] = "danger"
            case .ambiguous:
                options.append(["id": "deny", "effect": "decline", "label": "Deny"])
            }
            object["options"] = options
            if inputsUnreadable { object["inputs"] = ["unreadable"] }
            let record = try ElicitationRecord(wire: object)
            let fixture = SecretSessionFixture()
            let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: choice, object: object)))

            if inputsUnreadable {
                let phone = try ApprovalPageTests.Phone(record)
                phone.advance(1_000)
                #expect(phone.page?.options.map(\.id) == [choice])
                if variant == .ambiguous {
                    try phone.tap("deny")
                    #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
                }
                try phone.tap(choice)
                let answers = phone.asked.compactMap { action in
                    if case let .answer(_, call, _, _, _) = action { return call }
                    return nil
                }
                try #require(answers.count == 1)
                let params = try #require(JSONSerialization.jsonObject(with: Data(answers[0].params.utf8)) as? [String: Any])
                let plain = params.filter { $0.key != ElicitationWireKeys.paramClientFeatures }
                #expect(plain as NSDictionary == ["choiceId": choice, "elicitationId": record.elicitationID] as NSDictionary)
            } else {
                await store.declineSecretUse(record)
            }
            let calls = await fixture.vault.calls
            let expectsDirect = !inputsUnreadable && variant == .renamed
            #expect(calls.map(\.method) == (expectsDirect ? [FedOperation.consentAnswer.rawValue] : []))
            #expect(calls.compactMap { $0.params["choiceId"] } == (expectsDirect ? [choice] : []))
            #expect(fixture.maker.signatures == 0)
        }
    }

    /// The vault is answered first; only then is the card answered allow,
    /// carrying the exact envelope text the vault was sent, and the vault was
    /// told the card's id.
    @Test func theVaultIsAnsweredBeforeTheCard() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)

        let calls = await fixture.vault.calls.filter { $0.method != FedOperation.secretPhoneKeysRegister.rawValue }
        #expect(calls.map(\.method) == [FedOperation.secretApprove.rawValue, FedOperation.consentAnswer.rawValue])
        let approve = calls[0].params
        let answer = calls[1].params
        #expect(approve["card_ref"] == "el_1")
        #expect(answer["elicitationId"] == "el_1")
        #expect(answer["choiceId"] == "allow")
        #expect(answer["envelope_b64url"] == approve["envelope_b64url"])
        // The envelope is the vault's own golden allow: one item, an hour.
        let golden = try SecretGolden.object(SecretGolden.approveRequest)
        #expect(approve["envelope_b64url"] == golden["envelope_b64url"])
        #expect(model.stage == .finished)
        #expect(model.heldEnvelope == nil)
        #expect(model.results[SecretUseSamples.firstID] == .granted)
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(fixture.maker.signatures == 1)
    }

    /// A lost vault reply is never answered by sending the envelope again,
    /// and nothing guesses whether it landed: the card stays unconfirmed with
    /// its envelope kept, offers no Decline, and reads no list. A grant in
    /// the list that matches the request by name, scope, coverage and
    /// duration could be an older one, so it doesn't answer the card either.
    @Test func aLostVaultReplyStaysUnconfirmedWhateverTheListShows() async throws {
        await fixture.vault.script(.secretApprove, .lost)
        let issued = Int64(now.timeIntervalSince1970 * 1000)
        await fixture.vault.always(.secretList, .body("""
        {"secrets":[{"name":"key","kind":"agent_api_key","incarnation":"00000000000000000000000000000149","state":"active","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key","grants":[{"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},"coverage":"scope","duration":"hour","expires_at_ms":\(issued + 3_600_000)}]}]}
        """))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline, "Decline would leave a grant that landed live")
        let approve = try #require(await fixture.vault.calls(.secretApprove).first)
        #expect(model.unconfirmed.map { Base64URL.encode($0.envelope) } == approve.params["envelope_b64url"],
                "the exact envelope is kept")

        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .unconfirmed)
        #expect(model.notice == nil)
        #expect(await fixture.vault.calls(.secretList).isEmpty, "the list was read to guess the outcome")
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(fixture.maker.signatures == 1)
    }

    /// While an approval is unconfirmed, the store refuses to decline the card
    /// even when asked directly: declining only the card would leave a grant
    /// the vault did make live.
    @Test func aLostVaultReplyCanNotBeDeclined() async throws {
        await fixture.vault.script(.secretApprove, .lost)
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "decline")))
        let store = store()
        let record = try single()
        _ = await allow(record, in: store)
        await store.declineSecretUse(record)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty, "the card was declined after a lost approval")
        #expect(store.localState(id: record.id) == .none)
    }

    /// A vault that says this phone isn't registered (as after a new pairing)
    /// makes the next Allow register again before Face ID, and sign afresh.
    /// The refused signature is never sent again.
    @Test func aPhoneNotRegisteredRefusalRegistersAgainOnTheNextAllow() async throws {
        await fixture.vault.script(
            .secretApprove, .refusal("phone_not_registered", "permanent"),
            .body(#"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        let session = fixture.session()
        let request = try #require(SecretUseCard.items(try single(), members: .oneFakeVault).first?.readable?.request)
        let first = await session.approveUse([request], duration: .hour, cardRef: "el_1", cardComputerKey: "computer-a")
        #expect(first == .refused(SecretRefusal(code: "phone_not_registered", sentClass: "permanent")))
        let second = await session.approveUse([request], duration: .hour, cardRef: "el_1", cardComputerKey: "computer-a")
        guard case .answered = second else {
            Issue.record("the second Allow did not reach the vault: \(second)")
            return
        }
        let methods = await fixture.vault.calls.map(\.method)
        #expect(methods == [
            FedOperation.secretPhoneKeysRegister.rawValue, FedOperation.secretApprove.rawValue,
            FedOperation.secretPhoneKeysRegister.rawValue, FedOperation.secretApprove.rawValue,
        ], "the next Allow didn't register again first")
        #expect(fixture.maker.signatures == 2, "the second Allow didn't sign afresh")
    }

    /// The same holds for a signed delete the vault refused that way.
    @Test func aPhoneNotRegisteredDeleteRegistersAgainNextTime() async throws {
        await fixture.vault.script(
            .secretDelete, .body(SecretGolden.deleteStatementResult), .refusal("phone_not_registered", "permanent"))
        let session = fixture.session()
        _ = await session.prepare()
        let proposal = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        #expect(await session.confirmDelete(proposal)
            == .refused(SecretRefusal(code: "phone_not_registered", sentClass: "permanent")))
        #expect(await session.prepare() == .ready)
        #expect(await fixture.vault.calls(.secretPhoneKeysRegister).count == 2,
                "the phone still thought it was registered")
    }

    /// Access until revoked takes a confirmation of its own before Face ID:
    /// the first Allow only shows it, and changing the duration puts it away.
    @Test func permanentAccessIsConfirmedBeforeFaceID() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store, duration: .permanent)
        #expect(model.stage == .choosing)
        #expect(model.isConfirmingPermanent)
        #expect(fixture.maker.signatures == 0, "Face ID was asked for before the confirmation")
        #expect(await fixture.vault.calls(.secretApprove).isEmpty)

        model.chosenDuration = .hour
        #expect(!model.isConfirmingPermanent, "a new duration keeps the confirmation open")
        model.chosenDuration = .permanent
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(model.isConfirmingPermanent)
        #expect(fixture.maker.signatures == 0)

        // The confirmation's own button goes on to Face ID.
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(fixture.maker.signatures == 1)
        let approve = try #require(await fixture.vault.calls(.secretApprove).first)
        let envelope = try #require(approve.params["envelope_b64url"].flatMap(Base64URL.decode))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        #expect(object["duration"] as? String == "permanent")
        #expect(model.stage == .finished)
    }

    /// The second request doesn't offer the length that was chosen for the
    /// first. Switching it off again must not bring that length back.
    @Test func aLengthThatASwitchTookAwayStaysAway() throws {
        func statement(_ id: String, _ durations: [String]) throws -> Data {
            try SecretUseSamples.statement {
                $0["request_id"] = id
                $0["durations"] = durations
            }
        }
        let record = try SecretUseSamples.record(items: [
            (SecretUseSamples.firstID, statement(SecretUseSamples.firstID, ["once", "hour", "permanent"])),
            (SecretUseSamples.secondID, statement(SecretUseSamples.secondID, ["once", "hour"])),
        ])
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        try #require(items.count == 2 && items.allSatisfy { $0.readable != nil })
        let model = SecretUseCardModel()
        model.setOn(false, item: items[1], among: items)
        model.chosenDuration = .permanent
        #expect(model.duration(items) == .permanent)
        model.setOn(true, item: items[1], among: items)
        #expect(model.duration(items) == .once)
        model.setOn(false, item: items[1], among: items)
        #expect(model.duration(items) == .once, "a longer access came back by itself")

        // One that every request offers stays chosen.
        model.chosenDuration = .hour
        model.setOn(true, item: items[1], among: items)
        #expect(model.duration(items) == .hour)
    }

    /// A request covering the agent's workers offers only permanent access,
    /// which is the default then, and still takes the confirmation, worded
    /// with the workers.
    @Test func coverageWithWorkersIsConfirmedToo() async throws {
        let statement = try SecretUseSamples.statement {
            $0["coverage"] = "agent_and_workers"
            $0["durations"] = ["permanent"]
        }
        let record = try SecretUseSamples.record(items: [(SecretUseSamples.firstID, statement)])
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        let model = SecretUseCardModel()
        #expect(model.duration(items) == .permanent)
        #expect(model.needsPermanentConfirmation(items))
        let directory = SecretUseSamples.directory()
        #expect(SecretUseCard.permanentLines(items, subject: record.subject) { directory.entry(agentID: $0) }
            == ["ALF and its workers can use key until you revoke it."])
        let scopedRecord = try single()
        let scoped = SecretUseCard.items(scopedRecord, members: .oneFakeVault)
        #expect(!model.needsPermanentConfirmation(scoped), "the shortest duration needs no confirmation")
        #expect(SecretUseCard.permanentLines(scoped, subject: scopedRecord.subject) { directory.entry(agentID: $0) }
            == ["ALF can use key until you revoke it."])
    }

    /// The default is the narrowest duration by the contract's order, never
    /// the first in a list.
    @Test func theDefaultIsTheShortestByTheSafetyOrder() throws {
        #expect(SecretModule.Duration.shortest(of: [.permanent, .session, .hour]) == .hour)
        #expect(SecretModule.Duration.shortest(of: [.permanent]) == .permanent)
        #expect(SecretModule.Duration.shortest(of: [.none]) == nil)
        #expect(SecretModule.Duration.shortest(of: []) == nil)
        let items = SecretUseCard.items(try single(), members: .oneFakeVault)
        #expect(SecretUseCardModel().duration(items) == .once)
    }

    /// A vault refusal of the whole envelope leaves the card unanswered.
    @Test func aWholeEnvelopeRefusalDoesNotAnswerTheCard() async throws {
        await fixture.vault.script(.secretApprove, .refusal("approval_invalid", "permanent"))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(model.stage == .choosing)
        #expect(model.notice == "Nothing was allowed. \(SecretCode.approvalInvalid.sentence)")
        #expect(store.localState(id: record.id) == .none)
        #expect(store.canAnswer(record))
    }

    /// The same refusal sent as a transport error frame, rather than a result
    /// body, is classified by its code the same way.
    @Test func aRefusalFrameIsReadTheSameWay() async throws {
        await fixture.vault.script(.secretApprove, .errorFrame("approval_invalid"))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(model.stage == .choosing)
        #expect(model.notice == "Nothing was allowed. \(SecretCode.approvalInvalid.sentence)")
    }

    /// A vault that answers but grants none of the items leaves the card
    /// unanswered too, and each item says why.
    @Test func noneGrantedLeavesTheCardOpen() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"refused","code":"approval_invalid"}]}"#))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(model.stage == .noneGranted)
        let outcome = try #require(model.results[SecretUseSamples.firstID])
        #expect(SecretUseCard.resultLine(outcome, duration: .hour)
            == "Not allowed. \(SecretCode.approvalInvalid.sentence)")
    }

    /// Decline answers the card and sends nothing to the vault.
    @Test func declineSendsNothingToTheVault() async throws {
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "decline")))
        let store = store()
        let record = try single()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await store.declineSecretUse(record)
        let calls = await fixture.vault.calls
        #expect(calls.map(\.method) == [FedOperation.consentAnswer.rawValue])
        #expect(calls[0].params["choiceId"] == "decline")
        #expect(calls[0].params["envelope_b64url"] == nil)
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(fixture.maker.signatures == 0)
    }

    /// The generic option path can't send a bare allow for this kind.
    @Test func aBareAllowIsNeverSent() async throws {
        let store = store()
        let record = try single()
        try #require(record.option(id: "allow") != nil)
        expectSpecializedApprovalScreen(record, in: store, body: SecretUseCardView.self)
        #expect(await fixture.vault.calls.isEmpty)
    }

    /// Items switched off are left out of the envelope.
    @Test func switchedOffItemsAreLeftOut() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        let store = store()
        let record = try SecretUseSamples.record("batch-phone-get.json")
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        #expect(items.allSatisfy(model.isOn), "every item starts on")
        model.setOn(false, item: items[1], among: items)
        await model.allow(record, store: store, computer: "Studio", now: now)

        let approve = try #require(await fixture.vault.calls(.secretApprove).first)
        let envelopeText = try #require(approve.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(envelopeText))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        let sent = try #require(object["items"] as? [[String: String]])
        #expect(sent.map { $0["request_id"] } == [SecretUseSamples.firstID])
        #expect(model.sentIndexes == [0])
        #expect(model.stage == .finished)
    }

    /// Cingulate's refusal of the card answer, after the vault granted, is
    /// shown by its code, and the envelope is kept to send the answer again.
    @Test func aCardRefusalIsShownByCode() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await fixture.vault.script(.consentAnswer, .errorFrame("invalid_params"))
        await fixture.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(
            withJSONObject: SecretUseSamples.singleObject()), as: UTF8.self)))
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(store.failure?.text == SecretUseCard.cardRefusalSentence(code: "invalid_params"))
        #expect(model.stage == .finished)
        #expect(model.heldEnvelope != nil, "the vault holds it; only the card answer is retried")
    }

    @Test func expiredAnswerResultSurfacesTheSecretUseExpiryLine() async throws {
        await fixture.vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await fixture.vault.script(.consentAnswer, .body(
            #"{"ok":false,"code":"elicitation_expired","message":"This is not the phone's wording."}"#))
        await fixture.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(
            withJSONObject: SecretUseSamples.singleObject()), as: UTF8.self)))
        let store = store()
        _ = await allow(try single(), in: store)
        #expect(store.failure?.text == "This request has expired. The Fonso has to ask again.")
    }
}

/// The plain sentences for Cingulate's refusal codes, read by code alone.
struct SecretUseRefusalTests {
    @Test func cingulateCodesHaveSentences() {
        #expect(SecretUseCard.cardRefusalSentence(code: "elicitation_secret_use_approval_required")
            == "Only a phone that can approve secrets can answer this request.")
        #expect(SecretUseCard.cardRefusalSentence(code: "elicitation_expired")
            == "This request has expired. The Fonso has to ask again.")
        #expect(SecretUseCard.cardRefusalSentence(code: "invalid_params")
            == "The computer didn't accept the answer. This version of Alfonso may not match the computer's.")
        #expect(SecretUseCard.cardRefusalSentence(code: "elicitation_invalid_request")
            == "The computer didn't accept the approval's details, so the request wasn't answered.")
        #expect(SecretUseCard.cardRefusalSentence(code: "something_new") == nil)
        #expect(SecretUseCard.cardRefusalSentence(code: nil) == nil)
    }

    /// The vault's codes go through the layer's `SecretCode`.
    @Test func vaultCodesUseSecretCode() {
        #expect(SecretUseCard.vaultRefusalLine(SecretRefusal(code: "phone_key_conflict"))
            == "Nothing was allowed. \(SecretCode.phoneKeyConflict.sentence)")
        #expect(SecretUseCard.resultLine(.refused(code: "store_error", refusal: SecretRefusal(code: "store_error")),
                                         duration: .once) == "Not allowed. \(SecretCode.storeError.sentence)")
        #expect(SecretUseCard.resultLine(.granted, duration: .session) == "Allowed. For a day.")
    }

    /// No copy says "your computer" or "Mac".
    @Test func copyNamesTheComputerPlainly() {
        let lines = [
            SecretUseCard.explanation(logins: 0, signingIn: 0, others: 1), SecretUseCard.explanation(logins: 1, signingIn: 0, others: 0),
            SecretUseCard.explanation(logins: 1, signingIn: 1, others: 0), SecretUseCard.explanation(logins: 1, signingIn: 1, others: 1), SecretUseCard.unconfirmedTitle, SecretUseCard.unconfirmedDetail,
            ElicitationFailure.notAnsweredLine, SecretUseCard.noneGrantedLine, SecretUseCard.notSentAfterAllLine,
            SecretUseCard.permanentTitle, SecretUseCard.permanentFooter, "Allow until revoked, then verify it’s you",
            SecretUseCard.cancelledLine, SecretUseCard.leftOutLine, SecretUseCard.unreadableLine,
            SecretVaultSession.approveReason,
        ] + ["elicitation_secret_use_approval_required", "elicitation_expired", "invalid_params",
             "elicitation_invalid_request"].compactMap { SecretUseCard.cardRefusalSentence(code: $0) }
        for line in lines {
            #expect(!line.localizedCaseInsensitiveContains("your computer"), "\(line)")
            #expect(!line.contains("Mac"), "\(line)")
        }
    }
}

/// An approval whose answer was lost, resolved from the transport's record of
/// the call, never by sending the envelope again, and kept in the journal
/// until it is.
@MainActor
struct SecretLostApprovalTests {
    private let fixture = SecretSessionFixture()
    private let now = SecretSessionFixture.issuedAt
    private static let effect = "fedeffect1:1:test"
    private static let granted = #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#

    private func store() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { _ in fixture.session() })
    }

    private func single() throws -> ElicitationRecord {
        try SecretUseSamples.record("single-phone-get.json")
    }

    /// Allows the single card in `store`, with the vault's answer lost.
    private func allowLost(in store: ElicitationStore) async throws -> (ElicitationRecord, SecretUseCardModel) {
        await fixture.vault.setTracksEffects(true)
        await fixture.vault.script(.secretApprove, .lost)
        let record = try single()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = .hour
        await model.allow(record, store: store, computer: "Studio", now: now)
        return (record, model)
    }

    private func sentEnvelope() async throws -> String {
        try #require(await fixture.vault.calls(.secretApprove).first?.params["envelope_b64url"])
    }

    /// The journal entry is written before the card shows it couldn't
    /// confirm, and holds the effect id, the computer's key, the card's id and
    /// the exact envelope, and nothing else.
    @Test func aLostReplyIsJournaledWithOnlyIdsAndTheEnvelope() async throws {
        let (_, model) = try await allowLost(in: store())
        #expect(model.stage == .unconfirmed)
        let envelope = try #require(Base64URL.decode(try await sentEnvelope()))
        let expected = SecretApprovalJournal.Entry(
            effect: Self.effect, computerKey: "computer-a", cardID: "el_1", envelope: envelope)
        #expect(fixture.journal.entries() == [expected])
        let files = try FileManager.default.contentsOfDirectory(at: fixture.journalFolder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: files[0])) as? [String: Any])
        #expect(Set(saved.keys) == ["effect", "computerKey", "cardID", "envelope"])
    }

    @Test func recoveryDoesNotAnswerWithoutAnOrdinaryGrant() async throws {
        let store = store()
        let (_, model) = try await allowLost(in: store)
        let approval = try #require(model.unconfirmed)
        var object = try SecretUseSamples.singleObject()
        try SignedAllowOptionVariant.unknownGroup.apply(to: &object)
        let record = try ElicitationRecord(wire: object)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await fixture.vault.settle(Self.effect, .body(Self.granted))
        let callsBeforeRecovery = await fixture.vault.calls

        await model.resolveUnconfirmed(record, store: store)

        #expect(model.unconfirmed == approval)
        #expect(fixture.journal.entries().count == 1)
        #expect(fixture.maker.signatures == 1)
        #expect(await fixture.vault.calls == callsBeforeRecovery)
        #expect(await fixture.vault.settledLookups.isEmpty)
    }

    /// Recorded results answer the card with the saved envelope, as a direct
    /// reply does, and the entry is deleted once the card is answered.
    @Test func recordedResultsAnswerTheCardWithTheSavedEnvelope() async throws {
        let store = store()
        let (record, model) = try await allowLost(in: store)
        await fixture.vault.settle(Self.effect, .body(Self.granted))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .finished)
        #expect(model.results[SecretUseSamples.firstID] == .granted)
        let answer = try #require(await fixture.vault.calls(.consentAnswer).first)
        let envelope = try await sentEnvelope()
        #expect(answer.params["envelope_b64url"] == envelope)
        #expect(await fixture.vault.calls(.secretApprove).count == 1, "the envelope was sent again")
        #expect(await fixture.vault.settledLookups == [Self.effect])
        #expect(fixture.journal.entries().isEmpty, "the entry outlived the answered card")
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    /// A recorded refusal reads as a direct refusal, whether it was recorded
    /// as a result body or as a module error, and settles the entry.
    @Test(arguments: [true, false])
    func aRecordedRefusalReadsAsADirectOne(asBody: Bool) async throws {
        let store = store()
        let (record, model) = try await allowLost(in: store)
        await fixture.vault.settle(Self.effect, asBody
            ? .body(#"{"error":{"code":"approval_invalid","class":"permanent"}}"#)
            : .moduleError("approval_invalid"))
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .choosing)
        #expect(model.notice == SecretUseCard.vaultRefusalLine(SecretRefusal(code: "approval_invalid")))
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.journal.entries().isEmpty)
    }

    /// A call that never reached the vault granted nothing: the entry is
    /// dropped, and Allow signs a fresh approval.
    @Test func notSentDropsTheEntryAndAllowSignsAfresh() async throws {
        let store = store()
        let (record, model) = try await allowLost(in: store)
        await fixture.vault.settle(Self.effect, .notSent)
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .choosing)
        #expect(model.notice == SecretUseCard.notSentAfterAllLine)
        #expect(model.offersDecline)
        #expect(fixture.journal.entries().isEmpty)

        await fixture.vault.script(.secretApprove, .body(Self.granted))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(model.stage == .finished)
        #expect(fixture.maker.signatures == 2, "the second Allow didn't sign afresh")
        #expect(await fixture.vault.calls(.secretApprove).count == 2)
    }

    /// A call that may have arrived, or a lookup that failed, keeps the card
    /// unconfirmed with its entry, its Secrets page action and no Decline.
    @Test(arguments: [
        SecretFakeVault.Settled.indeterminate, .lookupFailed(.timedOut), .lookupFailed(.unknownEffect),
        .lookupFailed(.storeClosed), .lookupFailed(.resultNotRetained),
    ])
    func anUnknownOutcomeStaysUnconfirmed(outcome: SecretFakeVault.Settled) async throws {
        let store = store()
        let (record, model) = try await allowLost(in: store)
        await fixture.vault.settle(Self.effect, outcome)
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline)
        #expect(fixture.journal.entries().count == 1)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
    }

    /// After a relaunch, a new store over the same journal folder finds the
    /// entry as the app starts, reads the card, and answers it with the
    /// envelope from before the relaunch. Nothing is signed or sent again.
    @Test func theJournalSurvivesARelaunch() async throws {
        _ = try await allowLost(in: store())
        let envelope = try await sentEnvelope()
        await fixture.vault.settle(Self.effect, .body(Self.granted))
        await fixture.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(
            withJSONObject: SecretUseSamples.singleObject()), as: UTF8.self)))
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))

        let relaunched = store()
        let record = try single()
        #expect(relaunched.secretSession(forComputer: 0).journaledCards() == [SecretJournaledCard(cardID: "el_1", cardComputerKey: "computer-a")])
        await relaunched.resolveJournaledSecretApprovals()
        let model = relaunched.secretUseModel(for: record)
        #expect(model.stage == .finished)
        let answer = try #require(await fixture.vault.calls(.consentAnswer).first)
        #expect(answer.params["envelope_b64url"] == envelope)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
        #expect(fixture.journal.entries().isEmpty)
    }

    /// A card shown after a relaunch, before the start-up pass, opens
    /// unconfirmed from the journal: no Decline, the same envelope.
    @Test func aCardShownAfterARelaunchStartsUnconfirmed() async throws {
        _ = try await allowLost(in: store())
        let relaunched = store()
        let record = try single()
        relaunched.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = relaunched.secretUseModel(for: record)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline)
        #expect(model.sentDuration == .hour)
        let envelope = try await sentEnvelope()
        #expect(model.unconfirmed.map { Base64URL.encode($0.envelope) } == envelope)
        #expect(model.unconfirmed?.effect == Self.effect)
    }
}

@MainActor
struct SignedApprovalRecoveryGuardTests {
    private let fixture = SecretSessionFixture()

    private func makeStore() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt },
            makeSecretSession: { _ in fixture.session() })
    }

    private func loseVaultReply(_ kind: SignedApprovalSample, in store: ElicitationStore) async throws -> ElicitationRecord {
        let record = try ElicitationRecord(wire: kind.object())
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await fixture.vault.setTracksEffects(true)
        await fixture.vault.script(.secretApprove, .lost)
        await kind.allow(record, in: store)
        let approval = try #require(kind.unconfirmed(record, in: store))
        let effect = try #require(approval.effect)
        await fixture.vault.settle(effect, .body(try kind.grantedResults()))
        return record
    }

    @Test(arguments: SignedApprovalSample.allCases)
    func genericDeclineCannotBypassAnUnconfirmedModel(_ kind: SignedApprovalSample) async throws {
        let store = makeStore()
        let record = try await loseVaultReply(kind, in: store)
        try #require(store.canAnswer(record))
        let calls = await fixture.vault.calls
        var wire = try kind.object()
        wire["inputs"] = ["unreadable"]
        var unreadable = try ElicitationRecord(wire: wire)
        unreadable.computer = record.computer
        try #require(unreadable.id == record.id && unreadable.inputsUnreadable)
        #expect(store.hasOpenSpecializedAnswer(unreadable))
        if record.isSecretUse {
            expectSpecializedApprovalScreen(unreadable, in: store, body: SecretUseCardView.self)
            #expect(!store.secretUseModel(for: unreadable).offersDecline)
        } else {
            expectSpecializedApprovalScreen(unreadable, in: store, body: FlowSecretsCardView.self)
            #expect(!store.flowSecretsModel(for: unreadable).offersDecline)
        }

        #expect(await fixture.vault.calls == calls)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(await fixture.vault.settledLookups.isEmpty)
        #expect(fixture.maker.signatures == 1)
    }

    @Test(arguments: SignedApprovalSample.allCases, SignedAllowOptionVariant.allCases)
    func openCardRecoveryRefusesBadOptions(_ kind: SignedApprovalSample, _ variant: SignedAllowOptionVariant) async throws {
        let store = makeStore()
        let original = try await loseVaultReply(kind, in: store)
        let saved = try #require(kind.unconfirmed(original, in: store))
        var object = try kind.object()
        try variant.apply(to: &object)
        let record = try ElicitationRecord(wire: object)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        try #require(store.canAnswer(record))

        switch kind {
        case .secretUse: await store.secretUseModel(for: record).resolveUnconfirmed(record, store: store)
        case .flowSecrets: await store.flowSecretsModel(for: record).resolveUnconfirmed(record, store: store)
        }

        #expect(kind.unconfirmed(record, in: store) == saved)
        #expect(await fixture.vault.settledLookups.isEmpty)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
    }

    @Test(arguments: SignedApprovalSample.allCases, SignedAllowOptionVariant.allCases)
    func startupRecoveryRefusesBadOptions(_ kind: SignedApprovalSample, _ variant: SignedAllowOptionVariant) async throws {
        let first = makeStore()
        let original = try await loseVaultReply(kind, in: first)
        let saved = try #require(kind.unconfirmed(original, in: first))
        var object = try kind.object()
        try variant.apply(to: &object)
        let record = try ElicitationRecord(wire: object)
        let journal = fixture.journal.entries()
        try #require(journal.count == 1)
        await fixture.vault.script(.consentGet, .body(
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)))
        let relaunched = makeStore()

        await relaunched.resolveJournaledSecretApprovals()

        #expect(await fixture.vault.calls(.consentGet).count == 1)
        #expect(relaunched.record(id: record.id) == record)
        #expect(kind.unconfirmed(record, in: relaunched) == saved)
        #expect(fixture.journal.entries() == journal)
        #expect(await fixture.vault.settledLookups.isEmpty)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
    }

    /// The vault granted access, but the card's answer failed and the app was
    /// closed. The card finishes that approval after the relaunch, and never
    /// offers a Decline, which would leave the access in place.
    @Test(arguments: SignedApprovalSample.allCases)
    func aGrantedApprovalOutlivesTheApp(_ kind: SignedApprovalSample) async throws {
        let first = makeStore()
        let object = try kind.object()
        let record = try ElicitationRecord(wire: object)
        first.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await fixture.vault.script(.secretApprove, .body(try kind.grantedResults()))
        await fixture.vault.script(.consentAnswer, .errorFrame("invalid_params"))
        let card = SecretFakeVault.Reply.body(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
        await fixture.vault.script(.consentGet, card)
        await kind.allow(record, in: first)
        let sent = try #require(await fixture.vault.calls(.secretApprove).first?.params["envelope_b64url"])
        let kept = try #require(fixture.journal.entries().first)
        #expect(Base64URL.encode(kept.envelope) == sent && kept.granted?.isEmpty == false)

        let relaunched = makeStore()
        relaunched.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let offersDecline = switch kind {
        case .secretUse: relaunched.secretUseModel(for: record).offersDecline
        case .flowSecrets: relaunched.flowSecretsModel(for: record).offersDecline
        }
        #expect(!offersDecline)
        await fixture.vault.script(.consentGet, card)
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: kind == .flowSecrets ? "install" : "allow", object: object)))
        await relaunched.resolveJournaledSecretApprovals()

        let answers = await fixture.vault.calls(.consentAnswer)
        #expect(answers.count == 2 && answers.last?.params["envelope_b64url"] == sent)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(await fixture.vault.settledLookups.isEmpty)
        #expect(fixture.maker.signatures == 1)
        #expect(relaunched.localState(id: record.id) == .answeredHere)
        #expect(fixture.journal.entries().isEmpty)
    }

    @Test(arguments: SignedApprovalSample.allCases, SignedAllowOptionVariant.allCases)
    func resendRefusesBadOptions(_ kind: SignedApprovalSample, _ variant: SignedAllowOptionVariant) async throws {
        let store = makeStore()
        var object = try kind.object()
        let original = try ElicitationRecord(wire: object)
        store.apply(page: ElicitationListPage(records: [original], unreadable: []))
        await fixture.vault.script(.secretApprove, .body(try kind.grantedResults()))
        await fixture.vault.script(.consentAnswer, .errorFrame("invalid_params"))
        await fixture.vault.script(.consentGet, .body(
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)))
        await kind.allow(original, in: store)
        let saved = try #require(kind.heldEnvelope(original, in: store))
        try variant.apply(to: &object)
        let record = try ElicitationRecord(wire: object)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        try #require(store.canAnswer(record))
        let calls = await fixture.vault.calls
        try #require(await fixture.vault.calls(.consentAnswer).count == 1)

        switch kind {
        case .secretUse: await store.secretUseModel(for: record).resendCardAnswer(record, store: store)
        case .flowSecrets: await store.flowSecretsModel(for: record).resendCardAnswer(record, store: store)
        }

        #expect(kind.heldEnvelope(record, in: store) == saved)
        #expect(await fixture.vault.calls == calls)
        #expect(await fixture.vault.calls(.consentAnswer).count == 1)
        #expect(fixture.maker.signatures == 1)
    }
}

@MainActor
struct VaultApprovalBindingTests {
    private enum Resolution: String, CaseIterable {
        case liveUnchanged, liveChanged, journalUnchanged, journalChanged

        var restored: Bool { self == .journalUnchanged || self == .journalChanged }
        var changed: Bool { self == .liveChanged || self == .journalChanged }
    }

    private let fixture = SecretSessionFixture()
    private let asker = SecretFakeVault(computerID: "asker", memberID: SecretForwardedVectors.askingMemberID)
    private let otherVault = SecretFakeVault(computerID: "other", memberID: VaultApprovalBindingTests.otherMemberID)
    private static let otherMemberID = "fed-computer:33333333333333333333333333333333"
    private static let computerNames = ["Asker", "Vault X", "Vault Y"]

    private func store() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [asker, fixture.vault, otherVault], now: { SecretSessionFixture.issuedAt },
            makeSecretSession: { fixture.session(over: $0 as? SecretFakeVault) })
    }

    private func object(_ kind: SignedApprovalSample) throws -> [String: Any] {
        var wire = switch kind {
        case .secretUse: try SecretUseV2Samples.object("single-phone-get.json")
        case .flowSecrets: try FlowSecretsV2Samples.phoneObject()
        }
        wire["round"] = 3
        return wire
    }

    private func replacingStatements(
        _ wire: [String: Any], kind: SignedApprovalSample,
        edit: (inout [String: Any]) throws -> Void
    ) throws -> [String: Any] {
        var wire = wire
        let (bodyKey, itemsKey) = kind == .secretUse ? ("secretUse", "items") : ("flowInstall", "secrets")
        var body = try #require(wire[bodyKey] as? [String: Any])
        let items = try #require(body[itemsKey] as? [[String: Any]])
        body[itemsKey] = try items.map { item in
            var item = item
            let encoded = try #require(item["statement_b64url"] as? String)
            let bytes = try #require(Base64URL.decode(encoded))
            var statement = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            try edit(&statement)
            item["statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
            return item
        }
        wire[bodyKey] = body
        return wire
    }

    private func changingStatements(_ wire: [String: Any], kind: SignedApprovalSample) throws -> [String: Any] {
        try replacingStatements(wire, kind: kind) { statement in
            let expiry = try #require(statement["request_expires_at_ms"] as? Int64)
            statement["request_expires_at_ms"] = expiry + 1_000
        }
    }

    private func publish(_ wire: [String: Any], in store: ElicitationStore) throws -> ElicitationRecord {
        let record = try ElicitationRecord(wire: wire)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return record
    }

    private func scriptRead(_ wire: [String: Any]) async throws {
        await asker.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: wire), as: UTF8.self)))
    }

    private func loseVaultReply(_ record: ElicitationRecord, kind: SignedApprovalSample, in store: ElicitationStore) async throws {
        await fixture.vault.setTracksEffects(true)
        await fixture.vault.script(.secretApprove, .lost)
        await kind.allow(record, in: store)
        let approval = try #require(kind.unconfirmed(record, in: store))
        let effect = try #require(approval.effect)
        await fixture.vault.settle(effect, .body(try kind.grantedResults()))
    }

    @Test(arguments: SignedApprovalSample.allCases, [false, true])
    func secretsButtonOpensTheSentToVault(_ kind: SignedApprovalSample, restored: Bool) async throws {
        let first = store()
        let wire = try object(kind)
        let original = try publish(wire, in: first)
        try #require(first.secretVaultComputer(for: original) == 1)
        try await loseVaultReply(original, kind: kind, in: first)
        let currentStore = restored ? store() : first
        let changed = try replacingStatements(wire, kind: kind) { $0["member_id"] = Self.otherMemberID }
        let current = try publish(changed, in: currentStore)
        try #require(current.id == original.id && current.round == original.round)
        try #require(currentStore.secretVaultComputer(for: current) == 2)
        try #require(kind.unconfirmed(current, in: currentStore) != nil)

        var opened: SecretsViewModel?
        let card: ApprovalCardBody = switch kind {
        case .secretUse:
            SecretUseCardView(store: currentStore, record: current, computerNames: Self.computerNames, showVault: { opened = $0 })
        case .flowSecrets:
            FlowSecretsCardView(store: currentStore, record: current, computerNames: Self.computerNames) { opened = $0 }
        }
        func buttons(in view: UIView) -> [AskPageButton] {
            if let button = view as? AskPageButton { return [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        let button = try #require(card.rows().flatMap { buttons(in: $0) }.first {
            $0.accessibilityLabel?.hasPrefix("Open Secrets on ") == true
        })

        #expect(button.accessibilityLabel == "Open Secrets on Vault X")
        #expect(button.accessibilityActivate())
        #expect(opened?.session === currentStore.secretSession(forComputer: 1))
        #expect(opened?.computerLabel == "Vault X")
        card.disappeared()
    }

    @Test(arguments: SignedApprovalSample.allCases, Resolution.allCases)
    private func resendRequiresTheSameStatements(_ kind: SignedApprovalSample, resolution: Resolution) async throws {
        let first = store()
        let wire = try object(kind)
        let original = try publish(wire, in: first)
        let answerStore = resolution.restored ? store() : first
        await asker.script(.consentAnswer, .errorFrame("invalid_params"))
        try await scriptRead(wire)
        if resolution.restored {
            try await loseVaultReply(original, kind: kind, in: first)
            try await scriptRead(wire)
            await answerStore.resolveJournaledSecretApprovals()
        } else {
            await fixture.vault.script(.secretApprove, .body(try kind.grantedResults()))
            await kind.allow(original, in: answerStore)
        }
        let envelope = try #require(kind.heldEnvelope(original, in: answerStore))
        let sent = try #require(await fixture.vault.calls(.secretApprove).first?.params["envelope_b64url"])
        try #require(Base64URL.encode(envelope) == sent)
        try #require(await asker.calls(.consentAnswer).count == 1)

        let currentWire = try resolution.changed ? changingStatements(wire, kind: kind) : wire
        let current = try publish(currentWire, in: answerStore)
        try #require(current.id == original.id && current.round == original.round)
        try #require(answerStore.canAnswer(current) && answerStore.secretVaultComputer(for: current) == 1)
        let choice = kind == .flowSecrets ? "install" : "allow"
        await asker.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: choice, object: currentWire)))
        switch kind {
        case .secretUse: await answerStore.secretUseModel(for: current).resendCardAnswer(current, store: answerStore)
        case .flowSecrets: await answerStore.flowSecretsModel(for: current).resendCardAnswer(current, store: answerStore)
        }

        let answers = await asker.calls(.consentAnswer).compactMap { $0.params["envelope_b64url"] }
        #expect(answers == (resolution.changed ? [sent] : [sent, sent]))
        #expect(await asker.calls(.consentAnswer).map { $0.params["choiceId"] } == (resolution.changed ? [choice] : [choice, choice]))
        #expect(kind.heldEnvelope(current, in: answerStore) == (resolution.changed ? envelope : nil))
        #expect(fixture.journal.entries().count == (resolution.changed ? 1 : 0))
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
    }

    @Test(arguments: SignedApprovalSample.allCases, Resolution.allCases)
    private func resolutionRequiresTheSameStatements(_ kind: SignedApprovalSample, resolution: Resolution) async throws {
        let first = store()
        let wire = try object(kind)
        let original = try publish(wire, in: first)
        try await loseVaultReply(original, kind: kind, in: first)
        let envelope = try #require(kind.unconfirmed(original, in: first)?.envelope)
        let currentWire = try resolution.changed ? changingStatements(wire, kind: kind) : wire
        let currentStore = resolution.restored ? store() : first
        let current = try resolution.restored ? ElicitationRecord(wire: currentWire) : publish(currentWire, in: currentStore)
        try #require(current.id == original.id && current.round == original.round)
        try #require(currentStore.canAnswer(current) && currentStore.secretVaultComputer(for: current) == 1)
        let choice = kind == .flowSecrets ? "install" : "allow"
        await asker.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: choice, object: currentWire)))

        if resolution.restored {
            try await scriptRead(currentWire)
            await currentStore.resolveJournaledSecretApprovals()
            #expect(await asker.calls(.consentGet).count == 1)
        } else {
            switch kind {
            case .secretUse: await currentStore.secretUseModel(for: current).resolveUnconfirmed(current, store: currentStore)
            case .flowSecrets: await currentStore.flowSecretsModel(for: current).resolveUnconfirmed(current, store: currentStore)
            }
        }

        let answers = await asker.calls(.consentAnswer).compactMap { $0.params["envelope_b64url"] }
        #expect(answers == (resolution.changed ? [] : [Base64URL.encode(envelope)]))
        #expect(await asker.calls(.consentAnswer).map { $0.params["choiceId"] } == (resolution.changed ? [] : [choice]))
        #expect(kind.heldEnvelope(current, in: currentStore) == (resolution.changed ? envelope : nil))
        #expect(fixture.journal.entries().count == (resolution.changed ? 1 : 0))
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
    }
}

@MainActor
struct SignedApprovalMalformedOptionTests {
    enum Malformation: String, CaseIterable {
        case droppedOption, emptyGroup, booleanGroup, numericGroup, sharedID

        func apply(to object: inout [String: Any], effect: String) throws {
            var options = try #require(object["options"] as? [[String: Any]])
            let option = try #require(options.firstIndex { $0["effect"] as? String == effect })
            switch self {
            case .droppedOption:
                options.append(["id": "incomplete", "effect": effect])
            case .emptyGroup:
                options[option]["group"] = ""
            case .booleanGroup:
                options[option]["group"] = true
            case .numericGroup:
                options[option]["group"] = 1
            case .sharedID:
                let id = try #require(options[option]["id"] as? String)
                options.append(["id": id, "label": "Another choice", "effect": "choose", "group": "future-group"])
            }
            object["options"] = options
        }
    }

    private let fixture = SecretSessionFixture()

    private func show(_ record: ElicitationRecord) -> ElicitationStore {
        let fixture = fixture
        let store = ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt },
            makeSecretSession: { _ in fixture.session() })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return store
    }

    @Test(arguments: SignedApprovalSample.allCases, Malformation.allCases)
    func malformedAllowSignsAndSendsNothing(_ kind: SignedApprovalSample, _ malformation: Malformation) async throws {
        var object = try kind.object()
        try malformation.apply(to: &object, effect: "grant")
        let record = try ElicitationRecord(wire: object)
        let store = show(record)
        try #require(store.canAnswer(record))
        let now = Int64(SecretSessionFixture.issuedAt.timeIntervalSince1970 * 1_000)
        switch kind {
        case .secretUse:
            let items = SecretUseCard.items(record, members: store.secretVaultMembers)
            #expect(store.secretUseModel(for: record).allowBlocker(record, items: items, nowMillis: now)
                == SecretUseCard.unreadableLine)
        case .flowSecrets:
            #expect(store.flowSecretsModel(for: record).allowBlocker(record, members: store.secretVaultMembers, nowMillis: now)
                == FlowSecretsCard.unreadableLine)
        }
        await fixture.vault.script(.secretApprove, .body(try kind.grantedResults()))

        await kind.allow(record, in: store)

        await fixture.expectSignedAllowRefused(record, in: store)
    }

    @Test(arguments: SignedApprovalSample.allCases, Malformation.allCases)
    func malformedDeclineSendsNothing(_ kind: SignedApprovalSample, _ malformation: Malformation) async throws {
        var object = try kind.object()
        try malformation.apply(to: &object, effect: "decline")
        let record = try ElicitationRecord(wire: object)
        let decline = try #require(record.options.first { $0.effect.isDecline })
        let direct = show(record)
        try #require(direct.canAnswer(record))
        await direct.declineSecretUse(record)

        object["inputs"] = ["unreadable"]
        let unreadable = try ElicitationRecord(wire: object)
        let fallback = try ApprovalPageTests.Phone(unreadable)
        try fallback.tap(decline.id)
        #expect(!fallback.asked.contains { if case .answer = $0 { true } else { false } })

        #expect(await fixture.vault.calls.isEmpty)
        #expect(fixture.maker.signatures == 0)
    }
}

/// The journal itself: entries survive a new journal over the same folder,
/// are removed by effect id, and are dropped once the transport can no longer
/// say what happened.
struct SecretApprovalJournalTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("secret-journal-\(UUID().uuidString)", isDirectory: true)

    private func entry(_ effect: String) -> SecretApprovalJournal.Entry {
        .init(effect: effect, computerKey: "computer-a", cardID: "el_\(effect)", envelope: Data([1, 2, 3]))
    }

    @Test func entriesSurviveANewJournalAndAreRemovedByEffect() throws {
        try SecretApprovalJournal(folder: folder).save(entry("a"))
        try SecretApprovalJournal(folder: folder).save(entry("b"))
        let reopened = SecretApprovalJournal(folder: folder)
        #expect(reopened.entries() == [entry("a"), entry("b")])
        #expect(reopened.entry(computerKey: "computer-a", cardID: "el_b") == entry("b"))
        #expect(reopened.entry(computerKey: "computer-b", cardID: "el_b") == nil)
        reopened.remove(effect: "a")
        #expect(SecretApprovalJournal(folder: folder).entries() == [entry("b")])
    }

    @Test func anEntryPastRetentionIsDropped() throws {
        try SecretApprovalJournal(folder: folder).save(entry("a"))
        let later = SecretApprovalJournal(
            folder: folder, now: { Date().addingTimeInterval(SecretApprovalJournal.retention + 60) })
        #expect(later.entries().isEmpty)
        #expect(SecretApprovalJournal(folder: folder).entries().isEmpty, "the expired file was kept")
    }
}

/// Cingulate's v2 `secret_use` samples, pinned byte for byte.
struct SecretUseV2SampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it and matches its listed hash, and it lists the
    /// vault vector file under the digest the vault published for it.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try SecretUseV2Samples.bytes("SHA256SUMS")
        #expect(SecretUseSamples.sha256(sums) == SecretUseV2Samples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: SecretUseV2Samples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 9)
        for (name, digest) in listed {
            #expect(SecretUseSamples.sha256(try SecretUseV2Samples.bytes(name)) == digest, "\(name)")
        }
        #expect(listed["secret-approval-v2.json"] == SecretForwardedVectors.use.sha256)
    }

    /// Both served cards decode through the production reply path, and each
    /// item carries the vault's statement bytes unchanged.
    @Test func theServedCardsCarryTheVaultsStatements() throws {
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.use)
        let single = try SecretUseV2Samples.record("single-phone-get.json")
        #expect(single.isSecretUse)
        #expect(single.secretUseItems?.map(\.statementB64URL) == [Base64URL.encode(vectors[0].bytes)])
        let batch = try SecretUseV2Samples.record("batch-phone-get.json")
        #expect(batch.secretUseItems?.map(\.requestID) == vectors.map(\.requestID))
        #expect(batch.secretUseItems?.map(\.statementB64URL) == vectors.map { Base64URL.encode($0.bytes) })
    }
}

/// A `secret_use` card filed on one computer for a request it forwarded to
/// the home vault on another (a `v2` statement), read from Cingulate's
/// served samples. The approval goes only to the home, which holds the
/// request and makes the grant; the card is answered only on the computer
/// that filed it; and an approval whose answer was lost is looked up at the
/// home.
@MainActor
struct SecretForwardedApprovalTests {
    /// Computer A (index 0) filed the card; computer B (index 1) is the home.
    private let asking = SecretFakeVault(computerID: "computer-a", memberID: SecretForwardedVectors.askingMemberID)
    private let home = SecretFakeVault(computerID: "computer-b", memberID: SecretForwardedVectors.homeMemberID)
    /// The phone's keys and one journal, shared by both computers' sessions
    /// as the app's are.
    private let fixture = SecretSessionFixture()
    private let now = SecretSessionFixture.issuedAt
    private static let effect = "fedeffect1:1:test"
    private static let granted = #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#
    private static let bothGranted =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#

    private func store() -> ElicitationStore {
        let fixture = fixture
        // The store's dispatch deadline and the vault use the same sample clock.
        return ElicitationStore(clients: [asking, home], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { client in
            fixture.session(over: client as? SecretFakeVault)
        })
    }

    private func single() throws -> ElicitationRecord {
        try SecretUseV2Samples.record("single-phone-get.json")
    }

    private func allow(_ record: ElicitationRecord, in store: ElicitationStore) async -> SecretUseCardModel {
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = .hour
        await model.allow(record, store: store, computer: "Studio", now: now)
        return model
    }

    private func vaultCalls(_ vault: SecretFakeVault) async -> [SecretFakeVault.Call] {
        await vault.calls.filter { $0.method.hasPrefix("secret.") }
    }

    /// The vault checks the time in an approval by its own computer's clock,
    /// which neither the card's computer nor this phone has to share.
    @Test func anApprovalCarriesTheTimeOfTheVaultsComputer() async throws {
        let phone = Int64(now.timeIntervalSince1970 * 1_000)
        for (client, ahead) in [(asking, Int64(-40_000)), (home, 45_000)] {
            var card = ConsentFixture.record()
            card[ElicitationWireKeys.servedAtMs] = phone + ahead
            await client.script(.consentListPending, .body(String(decoding: ConsentFixture.list([card]), as: UTF8.self)))
        }
        await home.script(.secretApprove, .body(Self.granted))
        let fixture = fixture, moment = ContinuousClock.now
        let store = ElicitationStore(
            clients: [asking, home], now: { SecretSessionFixture.issuedAt }, dispatchNow: { moment },
            makeSecretSession: { fixture.session(over: $0 as? SecretFakeVault) })
        await store.refresh()
        #expect((0..<2).map { store.nowMillis(for: $0) } == [phone - 40_000, phone + 45_000].map { UInt64($0) })
        _ = await allow(try single(), in: store)

        let approve = try #require(await home.calls(.secretApprove).first)
        let text = try #require(approve.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(text))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        #expect(object["issued_at_ms"] as? Int64 == phone + 45_000)
    }

    /// Allowing the served batch card for an hour sends `secret.approve` to B
    /// alone and answers the card on A alone, with exactly the params of
    /// Cingulate's `phone-allow.json`, envelope bytes included; A's vault is
    /// never called.
    @Test func theApprovalGoesToTheHomeAndTheAnswerToTheCardsComputer() async throws {
        await home.script(.secretApprove, .body(Self.bothGranted))
        await asking.script(.consentAnswer, .body(try SecretUseV2Samples.resultText("phone-allow.json")))
        let store = store()
        let record = try SecretUseV2Samples.record("batch-phone-get.json")
        #expect(store.secretVaultComputer(for: record) == 1)
        let model = await allow(record, in: store)

        #expect(model.stage == .finished)
        #expect(await vaultCalls(asking).isEmpty, "the card's own vault was called")
        #expect(await home.calls(.secretApprove).count == 1)
        #expect(await home.calls.filter { $0.method.hasPrefix("consent.") }.isEmpty, "the card was answered on the home")
        let approve = try #require(await home.calls(.secretApprove).first)
        let answer = try #require(await asking.calls(.consentAnswer).first)
        let sample = try SecretUseV2Samples.params("phone-allow.json")
        #expect(approve.params["envelope_b64url"] == sample["envelope_b64url"] as? String)
        #expect(approve.params["card_ref"] == "el_1")
        #expect(answer.params["envelope_b64url"] == sample["envelope_b64url"] as? String)
        #expect(answer.params["choiceId"] == sample["choiceId"] as? String)
        #expect(answer.params["elicitationId"] == sample["elicitationId"] as? String)
        // The envelope binds the vault's own statement digests.
        let envelopeText = try #require(approve.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(envelopeText))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        let items = try #require(object["items"] as? [[String: String]])
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.use)
        #expect(items.map { $0["statement_sha256"] } == vectors.map(\.statementSHA256))
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    /// Decline answers the card on A alone and sends nothing to either vault.
    @Test func declineAnswersOnlyTheCardsComputer() async throws {
        await asking.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: "decline", object: SecretUseV2Samples.object("single-phone-get.json"))))
        let store = store()
        let record = try single()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await store.declineSecretUse(record)
        let answers = await asking.calls(.consentAnswer)
        #expect(answers.map { $0.params["choiceId"] } == ["decline"])
        #expect(answers.first?.params["envelope_b64url"] == nil)
        #expect(await vaultCalls(asking).isEmpty)
        #expect(await home.calls.isEmpty)
    }

    /// A local statement still goes to the card's own computer: the card's
    /// vault is the one `member_id` names, and for v1 that is the card's.
    @Test func aLocalStatementStillGoesToTheCardsComputer() async throws {
        await home.script(.secretApprove, .body(Self.granted))
        await home.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        let store = store()
        var record = try SecretUseSamples.record("single-phone-get.json")
        record.computer = 1
        let model = await allow(record, in: store)
        #expect(model.stage == .finished)
        #expect(await home.calls(.secretApprove).count == 1)
        #expect(await home.calls(.consentAnswer).count == 1)
        #expect(await asking.calls.isEmpty)
    }

    /// Each filing Cingulate's v2 secret-use sample lists as refused (a v1
    /// statement with an asker, a v2 one without, a malformed asker, an asker
    /// that is the vault, the flow version, two askers on one card, a v1
    /// statement beside a v2 one) is refused by the phone too, should it ever
    /// be served: no item reads.
    @Test func everyFilingCingulateRefusesIsUnreadable() throws {
        let refusals = try SecretUseV2Samples.refusals()
        #expect(refusals.count == 14)
        #expect(refusals.map(\.name).contains("mixed-asking-members"))
        let members = store().secretVaultMembers
        for refusal in refusals {
            var object = try SecretUseV2Samples.object("single-phone-get.json")
            object["secretUse"] = ["items": refusal.items]
            let record = try ElicitationRecord(wire: object)
            let items = SecretUseCard.items(record, members: members)
            #expect(!items.isEmpty, "\(refusal.name): setup carried no items")
            #expect(items.allSatisfy { $0.readable == nil }, "\(refusal.name) was read")
        }
    }

    /// Two askers on one card make every item unreadable, even when one of
    /// them is the card's own computer and so would read alone.
    @Test func twoAskersOnOneCardAreAllUnreadable() throws {
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.use)
        let stranger = try SecretForwardedVectors.useStatement { object in
            object["request_id"] = vectors[1].requestID
            object["asking_member_id"] = "fed-computer:33333333333333333333333333333333"
        }
        let members = store().secretVaultMembers
        let mixed = try SecretUseV2Samples.record(items: [(vectors[0].requestID, vectors[0].bytes), (vectors[1].requestID, stranger)])
        #expect(SecretUseCard.items(mixed, members: members).allSatisfy { $0.readable == nil })
        let alone = try SecretUseV2Samples.record(items: [(vectors[0].requestID, vectors[0].bytes)])
        #expect(SecretUseCard.items(alone, members: members).map(\.readable?.vaultComputer) == [1])
    }

    /// Each refusal the phone makes against its paired computers leaves the
    /// item unreadable, so Allow sends nothing to either computer.
    @Test(arguments: [
        "an asker that isn't the card's computer",
        "a vault that is no paired computer",
        "a local statement naming another computer's vault",
    ])
    func aStatementThePairedComputersDontMatchCanNotBeAllowed(_ refusal: String) async throws {
        let store = store()
        let record: ElicitationRecord
        switch refusal {
        case "an asker that isn't the card's computer":
            record = try SecretUseV2Samples.record(items: [(SecretUseSamples.firstID, SecretForwardedVectors.useStatement {
                $0["asking_member_id"] = "fed-computer:33333333333333333333333333333333"
            })])
        case "a vault that is no paired computer":
            record = try SecretUseV2Samples.record(items: [(SecretUseSamples.firstID, SecretForwardedVectors.useStatement {
                $0["member_id"] = "fed-computer:55555555555555555555555555555555"
            })])
        default:
            // Cingulate's v1 card, filed by A but naming B's vault.
            record = try SecretUseSamples.record("single-phone-get.json")
        }
        #expect(SecretUseCard.items(record, members: store.secretVaultMembers).map { $0.readable == nil } == [true],
                "\(refusal) was read")
        #expect(store.secretVaultComputer(for: record) == nil)
        let model = await allow(record, in: store)
        #expect(model.stage == .choosing)
        #expect(await asking.calls.isEmpty)
        #expect(await home.calls.isEmpty)
        #expect(fixture.maker.signatures == 0)
    }

    /// A forwarded card names the computer that asked; a local card doesn't
    /// change.
    @Test func aForwardedCardNamesTheComputerItWasAskedFrom() throws {
        let item = try #require(SecretUseCard.items(try single(), members: store().secretVaultMembers).first)
        let forwarded = try #require(item.statement)
        #expect(SecretUseCard.askedFromLine(forwarded, computer: "Studio") == "Asked from Studio")
        let local = try SecretUseStatement(bytes: SecretUseSamples.statement())
        #expect(SecretUseCard.askedFromLine(local, computer: "Studio") == nil)
    }

    /// A lost reply from the home is journaled under the home, with the
    /// card's computer beside it; its outcome is read from the home's
    /// transport, never A's; and the card is answered on A with the envelope
    /// first sent.
    @Test func aLostApprovalIsLookedUpAtTheHome() async throws {
        await home.setTracksEffects(true)
        await home.script(.secretApprove, .lost)
        let store = store()
        let record = try single()
        let model = await allow(record, in: store)
        #expect(model.stage == .unconfirmed)
        let sent = try #require(await home.calls(.secretApprove).first?.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(sent))
        #expect(fixture.journal.entries() == [SecretApprovalJournal.Entry(
            effect: Self.effect, computerKey: "computer-b", cardID: "el_1", envelope: envelope,
            cardComputerKey: "computer-a")])

        await home.settle(Self.effect, .body(Self.granted))
        await asking.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: "allow", object: SecretUseV2Samples.object("single-phone-get.json"))))
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .finished)
        #expect(await home.settledLookups == [Self.effect])
        #expect(await asking.settledLookups.isEmpty)
        #expect(await asking.calls(.consentAnswer).first?.params["envelope_b64url"] == sent)
        #expect(await home.calls(.secretApprove).count == 1, "the envelope was sent again")
        #expect(await vaultCalls(asking).isEmpty)
        #expect(fixture.journal.entries().isEmpty)
    }

    /// After a relaunch, the start-up pass finds the entry under the home,
    /// reads the card from A, resolves it at the home and answers it on A. A
    /// card shown before that pass opens unconfirmed from the same entry.
    @Test func aLostApprovalSurvivesARelaunch() async throws {
        await home.setTracksEffects(true)
        await home.script(.secretApprove, .lost)
        let record = try single()
        _ = await allow(record, in: store())
        let sent = try #require(await home.calls(.secretApprove).first?.params["envelope_b64url"])

        let shown = store()
        shown.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let restored = shown.secretUseModel(for: record)
        #expect(restored.stage == .unconfirmed)
        #expect(restored.unconfirmed.map { Base64URL.encode($0.envelope) } == sent)
        #expect(!restored.offersDecline)

        await home.settle(Self.effect, .body(Self.granted))
        await asking.script(.consentGet, .body(String(decoding: try JSONSerialization.data(
            withJSONObject: SecretUseV2Samples.object("single-phone-get.json")), as: UTF8.self)))
        await asking.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: "allow", object: SecretUseV2Samples.object("single-phone-get.json"))))
        let relaunched = store()
        #expect(relaunched.secretSession(forComputer: 1).journaledCards()
            == [SecretJournaledCard(cardID: "el_1", cardComputerKey: "computer-a")])
        #expect(relaunched.secretSession(forComputer: 0).journaledCards().isEmpty)
        await relaunched.resolveJournaledSecretApprovals()
        let model = relaunched.secretUseModel(for: record)
        #expect(model.stage == .finished)
        #expect(await asking.calls(.consentAnswer).first?.params["envelope_b64url"] == sent)
        #expect(await home.calls.filter { $0.method.hasPrefix("consent.") }.isEmpty)
        #expect(await home.settledLookups == [Self.effect])
        #expect(await home.calls(.secretApprove).count == 1)
        #expect(fixture.maker.signatures == 1)
        #expect(fixture.journal.entries().isEmpty)
    }
}
