import Foundation
import Testing
@testable import Alfonso

enum LocalSecretServedV13Samples {
    static let folder = LocalSecretServedSamples.folder.deletingLastPathComponent()
        .appendingPathComponent("local-secret-cards-served-v1.3")
    static let ordinary = LocalSecretServedSamples.ordinary
    static let vault = ["sudo-vault", "ssh-vault"]
    static let all = ordinary + vault
    static let worker = "sudo-vault-worker"
    static let filedAt: Int64 = 1_700_000_000_000
    static let expiresAt: Int64 = 1_700_000_600_000
    static let memberID = SecretFakeVault.memberID
    static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    @MainActor static func loaded(_ name: String) async throws -> (ElicitationStore, ElicitationRecord) {
        let client = try LocalSecretServedClient(name, folder: folder, vaultMemberID: memberID, getOnly: name == worker)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        let record = try #require(await store.loadRecord(id: "el_1"))
        return (store, record)
    }
}

@MainActor
struct ElicitationLocalSecretServedV13Tests {
    @Test func vaultDurationChoicesUseTheContractWording() {
        let durations: [SecretModule.Duration] = [.once, .hour, .session, .permanent]
        #expect(durations.map(SecretUseCard.durationLabel) == ["Once", "For an hour", "For a day", "Until you revoke it"])
    }

    @Test func nonFleetSSHWithoutAnAgentOffersAllow() async throws {
        let (store, record) = try await LocalSecretServedV13Samples.loaded("ssh-vault")
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        try #require(items.count == 1)
        let statement = try #require(items.first?.statement)
        try #require(!statement.isFleet && statement.agentID == nil)
        let agent = SecretUseCard.agent(for: statement, subject: record.subject, lookup: { _ in nil })
        #expect(agent.title == "No Fonso was named")
        #expect(agent.mismatchWarning == nil)
        #expect(SecretUseCard.workerLine(record, items: items) == nil)
        let model = store.secretUseModel(for: record)
        #expect(model.allowBlocker(record, items: items, nowMillis: LocalSecretServedV13Samples.filedAt) == nil)
    }

    @Test func workerSudoShowsStampedAttributionSeparatelyFromTheVaultScope() async throws {
        let (store, record) = try await LocalSecretServedV13Samples.loaded(LocalSecretServedV13Samples.worker)
        #expect(record.subject.agentID == "agent-A")
        #expect(record.subject.viaWorker)
        #expect(record.subject.workerTitle == "Update packages")
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        let statement = try #require(items.first?.statement)
        #expect(statement.scope.kind == "worker")
        #expect(statement.agentID == nil)
        #expect(SecretUseCard.asker(record, members: store.secretVaultMembers, lookup: { _ in nil }).title
            == "Build coordinator ‹agent-A› asks")
        #expect(SecretUseCard.workerLine(record, items: items) == "A worker asked: ‹Update packages›.")
        let agent = SecretUseCard.agent(for: statement, subject: record.subject, lookup: { _ in nil })
        #expect(agent.title == "A worker")
        #expect(agent.mismatchWarning == nil)
        #expect(SecretUseAgentRow(agent: agent, askedFrom: nil).accessibilityLabel == "A worker")
        var unstamped = record.subject
        unstamped.viaWorker = false
        let unnamed = SecretUseCard.agent(for: statement, subject: unstamped, lookup: { _ in nil })
        #expect(unnamed.title == "No Fonso was named")
        #expect(unnamed.mismatchWarning == "The request calls itself Build coordinator.")
        #expect(store.secretUseModel(for: record).offeredDurations(items) == [.once])
    }

    @Test func entireReplacementFolderIsPinnedIndependentlyOfV1() throws {
        let folder = LocalSecretServedV13Samples.folder
        let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(LocalSecretServedSamples.digest(manifest) == "3e5abe39da382681f391bc8efa6cdfc47557c3552e2638a7a0de12cd71da2411")
        var names = Set<String>()
        for row in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            #expect(names.insert(name).inserted)
            #expect(LocalSecretServedSamples.digest(try Data(contentsOf: folder.appendingPathComponent(name))) == String(parts[0]), "\(name) changed")
        }
        #expect(names.count == 42)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == names.union(["SHA256SUMS"]))
    }

    @Test(arguments: LocalSecretServedV13Samples.all)
    func allSevenListGetAndCreatedRecordsAgree(_ name: String) async throws {
        let client = try LocalSecretServedClient(name, folder: LocalSecretServedV13Samples.folder,
                                               vaultMemberID: LocalSecretServedV13Samples.memberID)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        #expect(await store.refresh())
        #expect(store.unreadable.isEmpty)
        #expect(store.pending.count == 1)
        let listed = try #require(store.pending.first)
        let fetched = try #require(await store.loadRecord(id: listed.id))
        let noticeBytes = try LocalSecretServedV13Samples.bytes(name + "-watch-created")
        let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: noticeBytes)
        #expect(notice.type == ConsentWatchNotice.changed)
        let created = try ElicitationRecord(wire: #require(LocalSecretServedSamples.object(noticeBytes)["card"]))
        #expect(listed == fetched)
        #expect(created == fetched)
        #expect(fetched.elicitationID == "el_1")
        #expect(fetched.round == 0)
        #expect(fetched.kind == (LocalSecretServedV13Samples.vault.contains(name) ? "secret_use" : "consent"))
        #expect(fetched.state == "pending")
        #expect(fetched.defaultOption?.id == "decline")
        #expect(fetched.options.last?.effect.isDecline == true)
        #expect(fetched.options.dropLast().allSatisfy { $0.effect.isGrant })
        #expect(!fetched.inputsUnreadable)
        #expect(store.canAnswer(fetched))
        #expect(fetched.expiresAtMs == LocalSecretServedV13Samples.expiresAt)
        #expect(fetched.onExpiry == "deny")
        let reply = try await client.pendingConsents()
        #expect(reply.revision.hasSuffix(":secret-use"))
        #expect(reply.continuation == nil)
        let calls = await client.calls
        #expect(calls.map(\.method) == [FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue,
                                       FedOperation.consentListPending.rawValue])
        #expect(calls.allSatisfy { $0.params["clientFeatures"] as? [String] == CingulateClientFeatures.declared })
    }

    @Test(arguments: LocalSecretServedV13Samples.all)
    func allSevenCreatedNoticesUseTheProductionWatchReader(_ name: String) async throws {
        let client = try LocalSecretServedClient(name, folder: LocalSecretServedV13Samples.folder,
                                               vaultMemberID: LocalSecretServedV13Samples.memberID)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) }, noticeReadGap: .zero)
        let task = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await client.watchOpens == 1 })
        #expect(store.pending.isEmpty)
        #expect(await client.calls.isEmpty)
        await client.sendCreated(try LocalSecretServedV13Samples.bytes(name + "-watch-created"))
        let loaded = await WatchTestSupport.eventually { store.pending.count == 1 }
        task.cancel()
        await task.value
        #expect(loaded)
        #expect(store.pending.first?.elicitationID == "el_1")
        #expect(store.unreadable.isEmpty)
        #expect(await client.calls.filter { $0.method == FedOperation.consentListPending.rawValue }.count == 1)
    }

    @Test(arguments: LocalSecretServedV13Samples.vault)
    func vaultStatementsAreCanonicalAndReadableWithoutChangingTheirBytes(_ name: String) async throws {
        let (store, record) = try await LocalSecretServedV13Samples.loaded(name)
        #expect(record.isSecretUse)
        #expect(record.options.map(\.id) == ["allow", "decline"])
        let wire = try #require(record.secretUseItems?.first)
        let bytes = try #require(wire.statementB64URL.flatMap(Base64URL.decode))
        let root = try LocalSecretServedSamples.object(bytes)
        #expect(root["v"] as? String == "ck-secret-local-use-statement/v1")
        #expect(SecretCanonicalJSON.encode(root) == bytes)
        let statement = try SecretUseStatement(bytes: bytes)
        let local = try #require(statement.localUse)
        if local.program == "ssh" {
            #expect(root["purpose"] == nil)
            #expect(local.agentLines.isEmpty)
        }
        #expect(statement.requestID == wire.requestID)
        #expect(statement.memberID == LocalSecretServedV13Samples.memberID)
        #expect(statement.scope.kind == "head")
        #expect(statement.agentID == (name == "sudo-vault" ? "agent-A" : nil))
        #expect(local.command == (name == "sudo-vault" ? "apt upgrade" : "ssh alice@127.0.0.1"))
        let sample = try SecretLocalVectors.cases()[name == "sudo-vault" ? 0 : 2]
        let expected = try SecretLocalVectors.object(sample["statement"])
        #expect(bytes == (try SecretLocalVectors.bytes(expected)))
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        #expect(items.count == 1)
        let item = try #require(items.first?.readable)
        #expect(item.vaultComputer == record.computer)
        #expect(item.request.statement == bytes)
        #expect(item.request.statementSHA256 == expected["sha256"] as? String)
        let model = store.secretUseModel(for: record)
        #expect(model.allowBlocker(record, items: items, nowMillis: LocalSecretServedV13Samples.filedAt) == nil)
        #expect(model.allowBlocker(record, items: items, nowMillis: LocalSecretServedV13Samples.expiresAt) != nil)
        #expect(model.offeredDurations(items) == (name == "sudo-vault" ? [.once] : [.once, .hour, .session]))
    }

    @Test(arguments: LocalSecretServedV13Samples.vault)
    func allowingTheServedVaultCardSignsItsExactStatementAndAnswersWithTheSameEnvelope(_ name: String) async throws {
        let fixture = SecretSessionFixture()
        let client = try LocalSecretServedClient(name, folder: LocalSecretServedV13Samples.folder,
                                               vaultMemberID: LocalSecretServedV13Samples.memberID)
        let store = ElicitationStore(clients: [client], now: { LocalSecretServedV13Samples.now },
                                    makeSecretSession: { _ in fixture.session() })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        let item = try #require(items.first?.readable)
        let sample = try SecretLocalVectors.cases()[name == "sudo-vault" ? 0 : 2]
        let approval = try SecretLocalVectors.object(sample["approval"])
        let expectedEnvelope = try SecretLocalVectors.bytes(approval["envelope"])
        let expectedObject = try LocalSecretServedSamples.object(expectedEnvelope)
        let duration = try #require((expectedObject["duration"] as? String).flatMap(SecretModule.Duration.init(rawValue:)))
        await fixture.vault.script(.secretApprove, .body(String(decoding: try SecretLocalVectors.bytes(approval["reply"]), as: UTF8.self)))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = duration
        #expect(model.allowBlocker(record, items: items, nowMillis: LocalSecretServedV13Samples.filedAt) == nil)
        await model.allow(record, store: store, computer: "the computer", now: LocalSecretServedV13Samples.now)

        let calls = await fixture.vault.calls(.secretApprove)
        #expect(calls.count == 1)
        let sent = try #require(calls.first)
        let envelopeText = try #require(sent.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(envelopeText))
        #expect(envelope == expectedEnvelope)
        #expect(sent.params["card_ref"] == record.elicitationID)
        let signedObject = try LocalSecretServedSamples.object(envelope)
        let signedItems = try #require(signedObject["items"] as? [[String: String]])
        #expect(signedItems == [["request_id": item.request.requestID, "statement_sha256": item.request.statementSHA256]])
        #expect(signedObject["device_fingerprint"] as? String == SecretSessionFixture.phoneFingerprint)
        let signature = try #require(sent.params["signature_b64url"].flatMap(Base64URL.decode))
        let publicKey = try #require((SecretLocalVectors.pack()["approval_public_sec1_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(signature, for: envelope, publicKey: publicKey))
        #expect(fixture.maker.signatures == 1)

        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        #expect(answers.count == 1)
        let answer = try #require(answers.first)
        #expect(answer.params["choiceId"] as? String == "allow")
        #expect(answer.params["envelope_b64url"] as? String == envelopeText)
        #expect(model.results[item.request.requestID] == .granted)
        #expect(model.stage == .finished)
        #expect(store.localState(id: record.id) == .answeredHere)
        await model.allow(record, store: store, computer: "the computer", now: LocalSecretServedV13Samples.now)
        #expect(fixture.maker.signatures == 1)
    }

    @Test(arguments: LocalSecretServedV13Samples.ordinary)
    func ordinaryQuestionsFactsDurationsAndExpiryArePreserved(_ name: String) async throws {
        let (_, record) = try await LocalSecretServedV13Samples.loaded(name)
        let request = try LocalSecretServedSamples.object(LocalSecretServedV13Samples.bytes(name + "-request"))
        #expect(record.title == request["title"] as? String)
        #expect(record.prompt == request["prompt"] as? String)
        let facts = try #require(request["facts"] as? [[String: String]])
        #expect(record.facts.map { [$0.label, $0.value] } == facts.map { [$0["label"]!, $0["value"]!] })
        #expect(!record.facts.contains { $0.label == "Agent" })
        let typed = ["sudo-typed", "ssh-passphrase"].contains(name)
        #expect(record.options.map(\.id) == (typed ? ["send", "decline"] : ["once", "hour", "session", "decline"]))
        #expect(record.options.map(\.label) == (typed ? ["Send", "Decline"] : ["Allow once", "Allow for 1 hour", "Allow for this session", "Decline"]))
        #expect(ElicitationCardPresentation.optionGroups(record).regular == record.options)
        #expect(ElicitationCardPresentation.optionGroups(record).danger.isEmpty)
        #expect(ElicitationCardPresentation.defaultLine(record) == "If you don't answer: Decline")
        #expect(ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: LocalSecretServedV13Samples.filedAt) == "Expires in 10 min")
        #expect(ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: LocalSecretServedV13Samples.expiresAt) == "Expired")
        #expect(record.onExpiry == "deny")
        #expect(record.materialDamage == (name == "sudo-typed"))
        let note = try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: []).first)
        #expect(note.isHardToUndo == record.materialDamage)
        if !typed {
            #expect(record.prompt.hasSuffix("?"))
            #expect(record.facts.first?.label == (name == "ssh-agent" ? "What it allows" : "How it works"))
        }
        if name == "sudo-typed" {
            #expect(record.facts.first?.value == "/usr/bin/sudo -S -k -- id")
            #expect(record.facts.filter { $0.label == "The Fonso says" }.map(\.value) == ["Inspect the fake deployment"])
        }
    }

    @Test(arguments: ["sudo-typed", "ssh-passphrase"])
    func typedInputsEnforceTheirServedByteCapsAndSendOnlyOnce(_ name: String) async throws {
        let client = try LocalSecretServedClient(name, folder: LocalSecretServedV13Samples.folder)
        let store = ElicitationStore(clients: [client], now: { LocalSecretServedV13Samples.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let input = try #require(record.sealedTextInput)
        #expect(input.id == (name == "sudo-typed" ? "password" : "passphrase"))
        #expect(input.maxBytes == (name == "sudo-typed" ? 1022 : 4096))
        #expect(Base64URL.encode(input.publicKey) == "0_vt24sUrJtHzJMRhKkuA7CAd628uXGRAeAQWvTGSlw")
        let send = try #require(record.option(id: "send"))
        let entry = SealedTextEntry()
        await store.tap(send, on: record, sealedText: entry)
        #expect(store.armed == nil)
        entry.text = String(repeating: "é", count: input.maxBytes / 2 + 1)
        await store.tap(send, on: record, sealedText: entry)
        #expect(store.armed == nil)
        #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.isEmpty)
        entry.text = String(repeating: "x", count: input.maxBytes)
        await store.tap(send, on: record, sealedText: entry)
        #expect(store.isArmed(choiceID: "send", cardKey: record.id))
        await store.tap(send, on: record, sealedText: entry)
        #expect(entry.text.isEmpty)
        #expect(!store.canAnswer(record))
        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        #expect(answers.count == 1)
        let sealed = try #require(answers.first?.params["inputs"] as? [[String: String]])
        #expect(sealed.count == 1)
        #expect(sealed.first?["id"] == input.id)
        #expect(sealed.first?["ciphertext"] != nil)
        entry.text = "do not send again"
        await store.tap(send, on: record, sealedText: entry)
        await store.tap(send, on: record, sealedText: entry)
        #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 1)
    }
}
