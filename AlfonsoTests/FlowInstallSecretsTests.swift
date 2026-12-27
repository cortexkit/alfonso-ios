import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Cingulate's flow-install secret samples, pinned byte for byte.
struct FlowSecretsSampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it, and each matches its listed hash.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try FlowSecretsSamples.bytes("SHA256SUMS")
        #expect(FlowSecretsSamples.sha256(sums) == FlowSecretsSamples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: FlowSecretsSamples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 15)
        for (name, digest) in listed {
            #expect(FlowSecretsSamples.sha256(try FlowSecretsSamples.bytes(name)) == digest, "\(name)")
        }
    }
}

/// The card is read strictly, through the app's own reply path and decoder,
/// and any part that doesn't match makes the whole card unreadable.
@MainActor
struct FlowSecretsParseTests {
    /// The served card reads in full: the flow's signed identity and one item
    /// per secret, each from its own statement.
    @Test func theServedCardReads() throws {
        let record = try FlowSecretsSamples.phoneRecord()
        #expect(record.kind == "flow_install")
        #expect(record.isFlowInstallSecrets)
        #expect(record.isSecretApproval)
        #expect(!record.isSecretUse)
        let body = try #require(FlowSecretsCard.body(record, members: .oneFakeVault))
        let identity = try SecretFlowIdentity.sample
        #expect(body.flow == identity)
        #expect(body.memberID == "fed-computer:22222222222222222222222222222222")
        #expect(body.items.map(\.requestID) == [FlowSecretsSamples.firstID, FlowSecretsSamples.secondID])
        #expect(body.items.map(\.statement.entry.name) == ["key", "other-key"])
        #expect(body.items.allSatisfy {
            $0.statement.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"])
        })
        #expect(FlowSecretsCard.earliestExpiry(body) == 1_700_000_600_000)
        #expect(FlowSecretsCardModel().allowBlocker(record, members: .oneFakeVault, nowMillis: 1_700_000_000_000) == nil)
    }

    /// Each row says what the statement says, in the Secrets page's words.
    @Test func eachRowIsWordedFromItsStatement() throws {
        let body = try #require(FlowSecretsCard.body(try FlowSecretsSamples.phoneRecord(), members: .oneFakeVault))
        #expect(FlowSecretsCard.heading(body.flow) == "Install daily-fetch")
        #expect(FlowSecretsCard.versionLine(body.flow, computer: "Studio") == "Version 7 on Studio")
        let secret = FlowSecretsCard.secretLine(body.items[1].statement)
        #expect(secret.name == "other-key")
        #expect(secret.kind == "API key")
        #expect(FlowSecretsCard.useLines(body.items[0].statement) == [
            "Used on x.test, under /repos/a", "Key goes in the X-Api-Key header", "Only GET requests",
        ])
        #expect(FlowSecretsCard.methodsLine(["GET", "POST", "PUT"]) == "Only GET, POST and PUT requests")
        let login = try SecretFlowStatement(bytes: FlowSecretsSamples.statement { object in
            object["secret"] = ["name": "login", "kind": "site_login", "incarnation": "fedcba9876543210fedcba9876543210"]
            object["use"] = ["origin": "https://x.test"]
        })
        #expect(FlowSecretsCard.useLines(login) == ["Signs in at https://x.test"])
    }

    /// A statement whose flow names version 8 on a card for version 7.
    @Test func aMismatchedFlowIsUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "mismatched-flow.json"))
        // Each field is compared on its own.
        for (key, value) in [("flow_id", "other-flow"), ("install_id", "install-B"),
                             ("code_hash", String(repeating: "f", count: 64))] as [(String, Any)] {
            let statement = try FlowSecretsSamples.statement { object in
                var flow = object["flow"] as? [String: Any] ?? [:]
                flow[key] = value
                object["flow"] = flow
            }
            try expectUnreadable(try FlowSecretsSamples.record { body in
                body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, statement)])
            })
        }
    }

    /// Durations other than exactly `["version"]`.
    @Test func wrongDurationsAreUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "wrong-durations.json"))
        for durations in [["version", "version"], ["permanent"], [], ["version", "permanent"]] {
            let statement = try FlowSecretsSamples.statement { $0["durations"] = durations }
            try expectUnreadable(try FlowSecretsSamples.record { body in
                body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, statement)])
            })
        }
    }

    /// Seventeen entries, whether they share a request id (Cingulate's
    /// sample) or each name their own; sixteen distinct ones are readable.
    @Test func seventeenEntriesAreUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "seventeen-entries.json"))
        func card(_ count: Int) throws -> ElicitationRecord {
            let items = try (1...count).map { n in
                let id = FlowSecretsSamples.requestID(n)
                return (id, try FlowSecretsSamples.statement { $0["request_id"] = id })
            }
            return try FlowSecretsSamples.record { $0["secrets"] = FlowSecretsSamples.entries(items) }
        }
        try expectUnreadable(try card(17))
        #expect(FlowSecretsCard.body(try card(16), members: .oneFakeVault)?.items.count == 16)
    }

    /// Two entries for one request, no entries, a missing identity, an entry
    /// naming another statement's request, a statement that isn't JCS, an
    /// agent's statement, and two vaults on one card.
    @Test func everyOtherMismatchIsUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "duplicate-request.json"))
        try expectUnreadable(try FlowSecretsSamples.record { $0["secrets"] = [] })
        try expectUnreadable(try FlowSecretsSamples.record { $0["secrets"] = "none" })
        try expectUnreadable(try FlowSecretsSamples.record { $0["flow_identity"] = nil })
        try expectUnreadable(try FlowSecretsSamples.record { body in
            var identity = body["flow_identity"] as? [String: Any] ?? [:]
            identity["version"] = 0
            body["flow_identity"] = identity
        })
        let first = try FlowSecretsSamples.statement()
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.secondID, first)])
        })
        var pretty = try FlowSecretsSamples.statementObject()
        pretty["request_id"] = FlowSecretsSamples.firstID
        let notCanonical = try JSONSerialization.data(withJSONObject: pretty, options: [.prettyPrinted])
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, notCanonical)])
        })
        let agentStatement = try SecretVectors.cases()[0].statementBytes[0]
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, agentStatement)])
        })
        let otherVault = try FlowSecretsSamples.statement { object in
            object["request_id"] = FlowSecretsSamples.secondID
            object["member_id"] = "fed-computer:33333333333333333333333333333333"
        }
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([
                (FlowSecretsSamples.firstID, first), (FlowSecretsSamples.secondID, otherVault),
            ])
        })
    }

    /// The flow statement parser on its own: methods must be uppercase,
    /// sorted and unrepeated, and a login carries none.
    @Test func theParserChecksMethods() throws {
        #expect(throws: Never.self) { try SecretFlowStatement(bytes: FlowSecretsSamples.statement()) }
        for methods in [[], ["get"], ["POST", "GET"], ["GET", "GET"], [String(repeating: "A", count: 17)]] {
            let bytes = try FlowSecretsSamples.statement { object in
                var use = object["use"] as? [String: Any] ?? [:]
                use["methods"] = methods
                object["use"] = use
            }
            #expect(throws: SecretReplyFault.malformed("use")) { try SecretFlowStatement(bytes: bytes) }
        }
        let loginWithMethods = try FlowSecretsSamples.statement { object in
            object["secret"] = ["name": "login", "kind": "site_login", "incarnation": "fedcba9876543210fedcba9876543210"]
            object["use"] = ["origin": "https://x.test", "methods": ["GET"]]
        }
        #expect(throws: SecretReplyFault.malformed("use")) { try SecretFlowStatement(bytes: loginWithMethods) }
    }

    /// An unreadable card offers no Allow, and an Allow asked for anyway
    /// signs nothing and sends nothing.
    private func expectUnreadable(
        _ record: ElicitationRecord, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(record.isFlowInstallSecrets, sourceLocation: sourceLocation)
        #expect(FlowSecretsCard.body(record, members: .oneFakeVault) == nil, sourceLocation: sourceLocation)
        #expect(FlowSecretsCardModel().allowBlocker(record, members: .oneFakeVault, nowMillis: 1_700_000_000_000)
            == FlowSecretsCard.unreadableLine, sourceLocation: sourceLocation)
    }
}

extension SecretFlowIdentity {
    /// The identity every sample names.
    static var sample: SecretFlowIdentity {
        get throws {
            try SecretFlowIdentity(object: [
                "flow_id": "daily-fetch", "version": 7, "install_id": "install-A",
                "code_hash": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            ] as [String: Any])
        }
    }
}

/// Allow, Decline and every way they end, over a fake computer that serves
/// both the vault and Cingulate and records every call in order.
@MainActor
struct FlowSecretsFlowTests {
    private let fixture = SecretSessionFixture()
    private let now = SecretSessionFixture.issuedAt
    private static let allGranted =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#
    private static let secondRefused =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"refused","code":"approval_invalid"}]}"#

    private func store() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { _ in fixture.session() })
    }

    private func allow(in store: ElicitationStore) async throws -> (ElicitationRecord, FlowSecretsCardModel) {
        let record = try FlowSecretsSamples.phoneRecord()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        await model.allow(record, store: store, computer: "Studio", now: now)
        return (record, model)
    }

    /// One Face ID signs one `version` envelope over every secret; the vault
    /// is sent it first; and once it grants them all, the card is answered
    /// with Cingulate's `allow.json` params exactly, envelope bytes included.
    @Test func allowAnswersWithTheSamplesEnvelope() async throws {
        await fixture.vault.script(.secretApprove, .body(Self.allGranted))
        await fixture.vault.script(.consentAnswer, .body(try FlowSecretsSamples.resultText("allow.json")))
        let store = store()
        let (record, model) = try await allow(in: store)

        let calls = await fixture.vault.calls.filter { $0.method != FedOperation.secretPhoneKeysRegister.rawValue }
        #expect(calls.map(\.method) == [FedOperation.secretApprove.rawValue, FedOperation.consentAnswer.rawValue])
        let approve = calls[0].params
        let answer = calls[1].params
        let sample = try FlowSecretsSamples.params("allow.json")
        let sampleEnvelope = try #require(sample["envelope_b64url"] as? String)
        #expect(approve["envelope_b64url"] == sampleEnvelope)
        #expect(approve["card_ref"] == "el_1")
        #expect(answer["envelope_b64url"] == sampleEnvelope)
        #expect(answer["choiceId"] == sample["choiceId"] as? String)
        #expect(answer["elicitationId"] == sample["elicitationId"] as? String)
        #expect(Set(answer.keys) == ["choiceId", "elicitationId", "envelope_b64url"],
                "the string params differ from the sample's")
        let envelope = try #require(Base64URL.decode(sampleEnvelope))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        #expect(object["duration"] as? String == "version")
        #expect(object["grant_expires_at_ms"] as? Int == 0)
        #expect(fixture.maker.signatures == 1)
        #expect(model.stage == .finished)
        #expect(model.heldEnvelope == nil)
        #expect(model.results.values.allSatisfy { $0 == .granted })
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    /// The Face ID prompt is the app's own sentence, never the flow's name.
    @Test func theFaceIDReasonIsFixedAppText() {
        #expect(SecretVaultSession.flowApproveReason == "Install a flow and let it use secrets on the computer.")
        #expect(!SecretVaultSession.flowApproveReason.contains("daily-fetch"))
    }

    /// A vault that refuses any one secret leaves the card unanswered, says
    /// which and why, and offers only Decline.
    @Test func aPartialRefusalNeverAnswersAllow() async throws {
        await fixture.vault.script(.secretApprove, .body(Self.secondRefused))
        await fixture.vault.script(.consentAnswer, .body(try FlowSecretsSamples.resultText("decline.json")))
        let store = store()
        let (record, model) = try await allow(in: store)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty, "the card was answered after a refusal")
        #expect(model.stage == .notAllAllowed)
        #expect(model.notice == FlowSecretsCard.notAllAllowedLine)
        #expect(model.offersDecline)
        #expect(model.results[FlowSecretsSamples.firstID] == .granted)
        let refused = try #require(model.results[FlowSecretsSamples.secondID])
        #expect(FlowSecretsCard.resultLine(refused) == "Not allowed. \(SecretCode.approvalInvalid.sentence)")
        // The granted secret mustn't read as allowed for the flow: the flow
        // wasn't installed.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/Elicitations/FlowSecretsCardView.swift"),
            encoding: .utf8)
        #expect(source.contains("outcome == .granted && model.stage == .notAllAllowed"))
        #expect(source.contains("if model.stage == .choosing, answerable {"))
        #expect(store.canAnswer(record))

        // Allow can't be asked for again from here; Decline goes out alone.
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(await fixture.vault.calls(.secretApprove).count == 1)
        await store.declineSecretUse(record)
        let answers = await fixture.vault.calls(.consentAnswer)
        #expect(answers.map { $0.params["choiceId"] } == ["decline"])
        #expect(answers.first?.params["envelope_b64url"] == nil)
    }

    /// An unknown refusal code is still named on its secret's line.
    @Test func anUnknownRefusalCodeIsNamed() {
        #expect(FlowSecretsCard.resultLine(.refused(code: "flow_frozen", refusal: nil))
            == "Not allowed. The computer refused the request (flow_frozen).")
        #expect(FlowSecretsCard.resultLine(.refused(code: nil, refusal: nil))
            == "Not allowed. The computer didn't make this grant.")
    }

    /// Decline answers the card with `decline.json`'s params and sends
    /// nothing to the vault.
    @Test func declineCallsNoVault() async throws {
        await fixture.vault.script(.consentAnswer, .body(try FlowSecretsSamples.resultText("decline.json")))
        let store = store()
        let record = try FlowSecretsSamples.phoneRecord()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await store.declineSecretUse(record)
        let calls = await fixture.vault.calls
        #expect(calls.map(\.method) == [FedOperation.consentAnswer.rawValue])
        let sample = try FlowSecretsSamples.params("decline.json")
        let choice = try #require(sample["choiceId"] as? String)
        let card = try #require(sample["elicitationId"] as? String)
        #expect(calls[0].params == ["choiceId": choice, "elicitationId": card])
        #expect(fixture.maker.signatures == 0)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    /// The generic option path can't send a bare Install for this card.
    @Test func aBareInstallIsNeverSent() async throws {
        let store = store()
        let record = try FlowSecretsSamples.phoneRecord()
        try #require(record.option(id: "install") != nil)
        expectSpecializedApprovalScreen(record, in: store, body: FlowSecretsCardView.self)
        #expect(await fixture.vault.calls.isEmpty)
    }

    /// A flow install that asks for no secrets is the card it always was:
    /// not a vault approval, and Install goes out from the shared page with no envelope.
    @Test func aCardWithoutSecretsIsUnchanged() async throws {
        let object = try FlowSecretsSamples.object { body in
            body["secrets"] = nil
            body["flow_identity"] = nil
        }
        let record = try ElicitationRecord(wire: object)
        #expect(record.kind == "flow_install")
        #expect(record.flowSecrets == nil)
        #expect(!record.isFlowInstallSecrets)
        #expect(!record.isSecretApproval)
        #expect(FlowSecretsCard.body(record, members: .oneFakeVault) == nil)
        // Only `secrets` makes the card a vault approval; an identity alone
        // doesn't.
        #expect(!(try ElicitationRecord(wire: FlowSecretsSamples.object { $0["secrets"] = nil })).isFlowInstallSecrets)

        var answered = object
        answered["state"] = "answered"
        answered["answeredChoiceId"] = "install"
        let reply: [String: Any] = ["ok": true, "alreadyAnswered": false, "elicitation": answered]
        await fixture.vault.script(.consentAnswer, .body(
            String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))
        let phone = try ApprovalPageTests.Phone(record)
        phone.advance(1_000)
        #expect(phone.page?.options.first { $0.id == "install" }?.takesTwoTaps == false)
        try phone.tap("install")
        #expect(phone.asked.count { if case .answer = $0 { true } else { false } } == 1)
        #expect(await fixture.vault.calls.isEmpty)
        guard case let .answer(number, call, _, _, _)? = phone.asked.last else {
            Issue.record("The approval did not send Install"); return
        }
        let now = phone.now, vault = fixture.vault
        let runner = ApprovalCalls(client: { _ in vault }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        phone.tell(.answered(number: number, end: await runner.answer(call, mayLeave: { true })))
        let calls = await fixture.vault.calls
        #expect(calls.map(\.method) == [FedOperation.consentAnswer.rawValue])
        #expect(calls.first?.params.filter { $0.key != "clientFeatures" } == ["choiceId": "install", "elicitationId": "el_1"])
        #expect(fixture.maker.signatures == 0)
    }

    /// A malformed card offers no Allow, and an Allow asked for anyway
    /// reaches neither Face ID nor the vault.
    @Test(arguments: ["mismatched-flow.json", "wrong-durations.json", "seventeen-entries.json"])
    func aMalformedCardSendsNothing(sample: String) async throws {
        let store = store()
        let record = try FlowSecretsSamples.record(withSecretsOf: sample)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(model.stage == .choosing)
        #expect(fixture.maker.signatures == 0)
        #expect(await fixture.vault.calls.isEmpty)
        #expect(model.offersDecline)
    }
}

/// A flow approval whose vault reply was lost, resolved from the transport's
/// record of the call through the journal, as a `secret_use` card's is. The
/// envelope is never sent again.
@MainActor
struct FlowSecretsLostApprovalTests {
    private let fixture = SecretSessionFixture()
    private static let effect = "fedeffect1:1:test"
    private static let allGranted =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#

    private func store() -> ElicitationStore {
        let fixture = fixture
        return ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { _ in fixture.session() })
    }

    /// The lost approval is journaled and the card offers no Decline; after
    /// a relaunch, the recorded results answer the card with the envelope
    /// first sent.
    @Test func aLostReplyIsResolvedFromTheJournalAfterARelaunch() async throws {
        await fixture.vault.setTracksEffects(true)
        await fixture.vault.script(.secretApprove, .lost)
        let first = store()
        let record = try FlowSecretsSamples.phoneRecord()
        first.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = first.flowSecretsModel(for: record)
        await model.allow(record, store: first, computer: "Studio", now: SecretSessionFixture.issuedAt)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline)
        await first.declineSecretUse(record)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty, "the card was declined after a lost approval")
        let sent = try #require(await fixture.vault.calls(.secretApprove).first?.params["envelope_b64url"])
        #expect(fixture.journal.entries().map(\.cardID) == ["el_1"])

        await fixture.vault.settle(Self.effect, .body(Self.allGranted))
        await fixture.vault.script(.consentGet, .body(
            String(decoding: try JSONSerialization.data(withJSONObject: FlowSecretsSamples.phoneObject()), as: UTF8.self)))
        await fixture.vault.script(.consentAnswer, .body(try FlowSecretsSamples.resultText("allow.json")))
        let relaunched = store()
        await relaunched.resolveJournaledSecretApprovals()
        let restored = relaunched.flowSecretsModel(for: record)
        #expect(restored.stage == .finished)
        let answer = try #require(await fixture.vault.calls(.consentAnswer).first)
        #expect(answer.params["envelope_b64url"] == sent)
        #expect(await fixture.vault.calls(.secretApprove).count == 1, "the envelope was sent again")
        #expect(fixture.maker.signatures == 1)
        #expect(fixture.journal.entries().isEmpty)
    }

    /// Recorded results that refuse a secret don't answer the card either.
    @Test func recordedPartialRefusalDoesNotAnswer() async throws {
        await fixture.vault.setTracksEffects(true)
        await fixture.vault.script(.secretApprove, .lost)
        let store = store()
        let record = try FlowSecretsSamples.phoneRecord()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        await fixture.vault.settle(Self.effect, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"refused","code":"approval_invalid"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#))
        await model.resolveUnconfirmed(record, store: store)
        #expect(model.stage == .notAllAllowed)
        #expect(model.offersDecline)
        #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
        #expect(fixture.journal.entries().isEmpty)
    }
}


/// Cingulate's v2 flow-install secret samples, pinned byte for byte.
struct FlowSecretsV2SampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it and matches its listed hash, and it lists the
    /// vault vector file under the digest the vault published for it.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try FlowSecretsV2Samples.bytes("SHA256SUMS")
        #expect(FlowSecretsSamples.sha256(sums) == FlowSecretsV2Samples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: FlowSecretsV2Samples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 7)
        for (name, digest) in listed {
            #expect(FlowSecretsSamples.sha256(try FlowSecretsV2Samples.bytes(name)) == digest, "\(name)")
        }
        #expect(listed["secret-flow-approval-v2.json"] == SecretForwardedVectors.flow.sha256)
    }

    /// The served card decodes through the production reply path and carries
    /// the vault's statement bytes unchanged.
    @Test func theServedCardCarriesTheVaultsStatements() throws {
        let record = try FlowSecretsV2Samples.phoneRecord()
        #expect(record.isFlowInstallSecrets)
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        #expect(record.flowSecrets?.entries?.map(\.statementB64URL) == vectors.map { Base64URL.encode($0.bytes) })
    }
}

/// A flow install card filed on one computer whose secrets the home vault on
/// another serves (`v2` statements), read from Cingulate's served sample:
/// the approval goes only to the home, the card is answered only on the
/// computer that filed it, and a lost approval is looked up at the home.
@MainActor
struct FlowSecretsForwardedTests {
    /// Computer A (index 0) filed the card; computer B (index 1) is the home.
    private let asking = SecretFakeVault(computerID: "computer-a", memberID: SecretForwardedVectors.askingMemberID)
    private let home = SecretFakeVault(computerID: "computer-b", memberID: SecretForwardedVectors.homeMemberID)
    private let fixture = SecretSessionFixture()
    private static let effect = "fedeffect1:1:test"
    private static let allGranted =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#

    private func store() -> ElicitationStore {
        let fixture = fixture
        // The store's dispatch deadline and the vault use the same sample clock.
        return ElicitationStore(clients: [asking, home], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { client in
            fixture.session(over: client as? SecretFakeVault)
        })
    }

    private func allow(_ record: ElicitationRecord, in store: ElicitationStore) async -> FlowSecretsCardModel {
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        return model
    }

    /// `secret.approve` goes to B alone and the card is answered on A alone,
    /// with exactly the params of Cingulate's `allow.json`, envelope bytes
    /// included; A's vault is never called.
    @Test func theApprovalGoesToTheHomeAndTheAnswerToTheCardsComputer() async throws {
        await home.script(.secretApprove, .body(Self.allGranted))
        await asking.script(.consentAnswer, .body(try FlowSecretsV2Samples.resultText("allow.json")))
        let store = store()
        let record = try FlowSecretsV2Samples.phoneRecord()
        let body = try #require(FlowSecretsCard.body(record, members: store.secretVaultMembers))
        #expect(body.vaultComputer == 1)
        #expect(body.askingMemberID == SecretForwardedVectors.askingMemberID)
        let model = await allow(record, in: store)

        #expect(model.stage == .finished)
        #expect(await asking.calls.filter { $0.method.hasPrefix("secret.") }.isEmpty, "the card's own vault was called")
        #expect(await home.calls.filter { $0.method.hasPrefix("consent.") }.isEmpty, "the card was answered on the home")
        let approve = try #require(await home.calls(.secretApprove).first)
        let answer = try #require(await asking.calls(.consentAnswer).first)
        let sample = try FlowSecretsV2Samples.params("allow.json")
        #expect(approve.params["envelope_b64url"] == sample["envelope_b64url"] as? String)
        #expect(answer.params["envelope_b64url"] == sample["envelope_b64url"] as? String)
        #expect(answer.params["choiceId"] == sample["choiceId"] as? String)
        #expect(answer.params["elicitationId"] == sample["elicitationId"] as? String)
        let envelopeText = try #require(approve.params["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(envelopeText))
        let object = try #require(try JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        let items = try #require(object["items"] as? [[String: String]])
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        #expect(items.map { $0["statement_sha256"] } == vectors.map(\.statementSHA256))
    }

    /// Decline answers the card on A with `decline.json`'s params and sends
    /// nothing to either vault.
    @Test func declineAnswersOnlyTheCardsComputer() async throws {
        await asking.script(.consentAnswer, .body(try FlowSecretsV2Samples.resultText("decline.json")))
        let store = store()
        let record = try FlowSecretsV2Samples.phoneRecord()
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await store.declineSecretUse(record)
        let answer = try #require(await asking.calls(.consentAnswer).first)
        let sample = try FlowSecretsV2Samples.params("decline.json")
        #expect(answer.params["choiceId"] == sample["choiceId"] as? String)
        #expect(answer.params["elicitationId"] == sample["elicitationId"] as? String)
        #expect(answer.params["envelope_b64url"] == nil)
        #expect(await asking.calls.filter { $0.method.hasPrefix("secret.") }.isEmpty)
        #expect(await home.calls.isEmpty)
    }

    /// A local card has no asker.
    @Test func aLocalCardHasNoAsker() throws {
        let body = try #require(FlowSecretsCard.body(try FlowSecretsSamples.phoneRecord(), members: .oneFakeVault))
        #expect(body.askingMemberID == nil)
    }

    /// The flow card names the computer the flow runs on once, in its version
    /// line ("Version 7 on Studio"). A forwarded card's asker is that same
    /// computer, so the card adds no line naming it again.
    @Test func aForwardedFlowCardNamesItsComputerOnce() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/Elicitations/FlowSecretsCardView.swift"),
            encoding: .utf8)
        #expect(source.contains("FlowSecretsCard.versionLine(flow, computer: computerName)"))
        #expect(!source.contains("Asked from"))
        #expect(!source.contains("askedFrom"))
    }

    /// Each filing that Cingulate's flow-install sample lists as refused is
    /// unreadable on the phone too, should it ever be served.
    @Test func everyFilingCingulateRefusesIsUnreadable() throws {
        let refusals = try FlowSecretsV2Samples.refusals()
        #expect(refusals.count == 14)
        #expect(refusals.map(\.name).contains("mixed-asking-members"))
        let members = store().secretVaultMembers
        for refusal in refusals {
            let record = try FlowSecretsV2Samples.record(secrets: refusal.secrets)
            #expect(record.isFlowInstallSecrets, "\(refusal.name): setup carried no secrets")
            #expect(FlowSecretsCard.body(record, members: members) == nil, "\(refusal.name) was read")
        }
    }

    /// The whole card is unreadable, and Allow sends nothing, when its
    /// statements' asker isn't the card's computer, when their vault is no
    /// paired computer, or when a local card names another computer's vault.
    @Test func aCardThePairedComputersDontMatchCanNotBeAllowed() async throws {
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        func edited(_ edit: (inout [String: Any]) -> Void) throws -> ElicitationRecord {
            try FlowSecretsV2Samples.record(secrets: FlowSecretsSamples.entries(vectors.map { vector in
                var object = vector.object
                edit(&object)
                return (vector.requestID, try #require(SecretCanonicalJSON.encode(object)))
            }))
        }
        let refused: [(String, ElicitationRecord)] = [
            ("an asker that isn't the card's computer",
             try edited { $0["asking_member_id"] = "fed-computer:33333333333333333333333333333333" }),
            ("a vault that is no paired computer",
             try edited { $0["member_id"] = "fed-computer:55555555555555555555555555555555" }),
            ("a local card naming another computer's vault", try FlowSecretsSamples.phoneRecord()),
        ]
        for (what, record) in refused {
            let store = store()
            #expect(FlowSecretsCard.body(record, members: store.secretVaultMembers) == nil, "\(what) was read")
            let model = await allow(record, in: store)
            #expect(model.stage == .choosing, "\(what) was allowed")
        }
        #expect(await asking.calls.isEmpty)
        #expect(await home.calls.isEmpty)
        #expect(fixture.maker.signatures == 0)
    }

    /// A lost reply from the home is journaled under the home with A beside
    /// it; after a relaunch its outcome is read from the home's transport,
    /// never A's, and the card is answered on A with the envelope first sent.
    @Test func aLostApprovalIsLookedUpAtTheHomeAfterARelaunch() async throws {
        await home.setTracksEffects(true)
        await home.script(.secretApprove, .lost)
        let record = try FlowSecretsV2Samples.phoneRecord()
        let model = await allow(record, in: store())
        #expect(model.stage == .unconfirmed)
        let sent = try #require(await home.calls(.secretApprove).first?.params["envelope_b64url"])
        #expect(fixture.journal.entries().map(\.computerKey) == ["computer-b"])
        #expect(fixture.journal.entries().map(\.cardComputerKey) == ["computer-a"])

        await home.settle(Self.effect, .body(Self.allGranted))
        await asking.script(.consentGet, .body(
            String(decoding: try JSONSerialization.data(withJSONObject: FlowSecretsV2Samples.phoneObject()), as: UTF8.self)))
        await asking.script(.consentAnswer, .body(try FlowSecretsV2Samples.resultText("allow.json")))
        let relaunched = store()
        await relaunched.resolveJournaledSecretApprovals()
        #expect(relaunched.flowSecretsModel(for: record).stage == .finished)
        #expect(await home.settledLookups == [Self.effect])
        #expect(await asking.settledLookups.isEmpty)
        #expect(await asking.calls(.consentAnswer).first?.params["envelope_b64url"] == sent)
        #expect(await home.calls(.secretApprove).count == 1, "the envelope was sent again")
        #expect(fixture.journal.entries().isEmpty)
    }
}
