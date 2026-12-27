import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The pinned `secret-use-fleet-statements-v1` set (tag
/// `secret-use-fleet-statements-v1.9`), read as the computer recorded it.
enum SecretFleetStatementSamples {
    private typealias F = SecretFleetReaderSamples

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1")

    static func file(_ name: String) throws -> [String: Any] {
        try F.object(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))))
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String) throws -> [String: Any] {
        try result(of: file(name))
    }

    static func result(of call: [String: Any]) throws -> [String: Any] {
        try F.object(try F.object(call["reply"])["result"])
    }

    /// A recorded `consent.get` reply, through the production reply path
    /// and record decoder.
    static func record(_ name: String) throws -> ElicitationRecord {
        let reply = try JSONSerialization.data(withJSONObject: try F.object(try file(name)["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The one statement a `consent.request` call's params file.
    static func filedStatement(_ params: [String: Any]) throws -> Data {
        let use = try F.object(params["secret_use"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try F.bytes(items[0]["statement_b64url"])
    }

    /// The one statement a served card carries, as the card read it.
    static func servedStatement(_ record: ElicitationRecord) throws -> Data {
        let items = try #require(record.secretUseItems)
        try #require(items.count == 1)
        return try #require(items[0].statementB64URL.flatMap(Base64URL.decode))
    }

    /// The card a `get` file serves, with its one item carrying `statement`
    /// instead: the card the computer would have served had it filed it.
    static func record(_ name: String, carrying statement: Data) throws -> ElicitationRecord {
        var object = try result(name)
        var use = try F.object(object["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        var item = items[0]
        item["statement_b64url"] = Base64URL.encode(statement)
        use["items"] = [item]
        object["secretUse"] = use
        return try ElicitationRecord(wire: object)
    }

    /// The code a refused `consent.request` reply carries, read through the
    /// production reply path, which throws it as the call's error.
    static func refusalCode(_ reply: Any?) throws -> String? {
        let body = try JSONSerialization.data(withJSONObject: try F.object(reply))
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: "consent.request")
        } catch {
            return error.managementCode
        }
        Issue.record("a refused filing read as a result")
        return nil
    }

    /// The fixture's paired static-key fingerprint, not its daemon machine ID.
    static let vaultMemberID = "fed-computer:11111111111111111111111111111111"
    static let members = SecretVaultMembers(memberIDs: [vaultMemberID])

    @MainActor static func vault() -> SecretFakeVault {
        SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: vaultMemberID)
    }

    /// A card store reading `vault` alone, whose clocks all read `issued`,
    /// whose consent registry is `consent`'s, and whose vault session holds
    /// a software approval key from the maker it returns.
    @MainActor
    static func store(
        _ vault: SecretFakeVault, consent: SecretFleetConsent, at issued: Date
    ) -> (ElicitationStore, SoftwareApprovalKeyMaker) {
        let maker = SoftwareApprovalKeyMaker()
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker)
        let store = ElicitationStore(clients: [vault], now: { issued }, makeSecretSession: { client in
            SecretVaultSession(client: client, keyStore: keyStore,
                               deviceFingerprint: { SecretSessionFixture.phoneFingerprint },
                               clock: { issued }, pairedComputers: { [] })
        }, configConsent: consent.registry)
        return (store, maker)
    }
}

/// The v4 statements with a flat `use` (one exact host, with or without a
/// path prefix, or one login origin), as the vault writes them for a secret
/// with a single destination, read through the production statement reader
/// and card.
struct SecretFleetFlatStatementTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples

    /// Each flat case: its file prefix, the `use` its statement names, and
    /// the duration its recorded answer chose.
    static let flatCases: [(name: String, use: SecretUseStatement.Use, answered: SecretModule.Duration)] = [
        ("v4-flat-host", .apiKey(host: "api.example.test", pathPrefix: "", location: "authorization_bearer"), .session),
        ("v4-flat-prefix", .apiKey(host: "api.example.test", pathPrefix: "/repos/a", location: "header:X-Api-Key"), .once),
        ("v4-flat-login", .siteLogin(origin: "https://login.example.test"), .once),
    ]

    /// The filed, served and answered statement is one set of bytes, read
    /// as the flat `use` it names, and the card offers `once` and `session`.
    @Test func flatStatementsReadOnTheirCards() throws {
        for (name, use, answered) in Self.flatCases {
            let filed = try S.filedStatement(try F.object(try S.file("\(name)-filing.json")["params"]))
            let record = try S.record("\(name)-get.json")
            #expect(try S.servedStatement(record) == filed, "\(name): the card serves another statement")
            let statement: SecretUseStatement
            do { statement = try SecretUseStatement(bytes: filed) } catch {
                Issue.record("\(name): the statement was refused: \(error)")
                continue
            }
            #expect(statement.isFleet && statement.askingMemberID == nil, "\(name)")
            #expect(statement.memberID == S.vaultMemberID, "\(name)")
            #expect(statement.agentID == "agent-A" && statement.coverage == "scope", "\(name)")
            #expect(statement.use == use, "\(name): read as \(statement.use)")
            #expect(statement.durations == [.once, .session], "\(name)")

            let items = SecretUseCard.items(record, members: S.members)
            #expect(items.count == 1 && items[0].readable?.vaultComputer == 0, "\(name): the card isn't readable")
            #expect(SecretUseCard.offeredDurations(items) == [.once, .session], "\(name)")
            #expect(SecretUseCard.offeredDurations(items).contains(answered), "\(name): \(answered) isn't offered")

            // The computer's settled answer and the requester's later read
            // name the same statement.
            guard case let .settled(receipt) = try ElicitationReplyParser.answerOutcome(
                from: S.result("\(name)-answer.json")) else {
                Issue.record("\(name): the recorded answer didn't read as settled")
                continue
            }
            #expect(receipt.elicitationID == record.elicitationID && !receipt.isPending, "\(name)")
            #expect(receipt.answeredChoiceID == "allow", "\(name)")
            #expect(try S.servedStatement(receipt) == filed, "\(name)")
            let requester = try F.object(try S.result("\(name)-requester-get.json")["secret_use"])
            #expect(try S.filedStatement(["secret_use": requester]) == filed, "\(name)")
        }
    }

    @Test func servedComputerMetadataDoesNotReplaceThePairedMember() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: S.folder.path).sorted()
        var served = 0
        for file in files where file.hasSuffix("-get.json") {
            let call = try S.file(file)
            guard call["method"] as? String == "consent.get",
                  let reply = call["reply"] as? [String: Any], let result = reply["result"] as? [String: Any]
            else { continue }
            // Requester receipts use snake_case and are replayed at their reply boundary.
            guard result["secret_use"] == nil else { continue }
            served += 1
            let use = try F.object(result["secretUse"])
            let computer = try F.object(use["computer"])
            let record = try S.record(file)
            let statement = try SecretUseStatement(bytes: S.servedStatement(record))
            #expect(statement.memberID == computer["member_id"] as? String, "\(file)")
            let items = SecretUseCard.items(record, members: S.members)
            if file == "unmatched-member-get.json" {
                #expect(computer["machine_id"] == nil && computer["name_source"] as? String == "unknown")
                #expect(items.count == 1 && items.first?.readable == nil)
            } else {
                let machine = try #require(computer["machine_id"] as? String, "\(file)")
                #expect(computer["name_source"] as? String == "paired", "\(file)")
                #expect(statement.memberID == S.vaultMemberID && statement.memberID != "fed-computer:\(machine)", "\(file)")
                #expect(items.count == 1 && items.first?.readable?.vaultComputer == 0, "\(file)")
                let usingMachine = SecretVaultMembers(memberIDs: ["fed-computer:\(machine)"])
                #expect(SecretUseCard.items(record, members: usingMachine).first?.readable == nil, "\(file)")
            }
        }
        #expect(served == 14)
    }

    /// The flat forms the computer refuses to file (an API key's flat `use`
    /// on a login, a login's on an API key, a wildcard host): the phone
    /// reads each refusal's code, refuses each statement, and a card
    /// carrying one offers nothing to answer.
    @Test func flatFilingRefusalsAreRefusedHereToo() throws {
        let expected = [
            "flat-api-key-for-a-login": "elicitation_invalid_request",
            "flat-login-for-an-api-key": "elicitation_invalid_request",
            "flat-wildcard-host": "elicitation_invalid_request",
        ]
        let cases = try #require(try S.file("v4-flat-filing-refusals.json")["cases"] as? [[String: Any]])
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for refusal in cases {
            let name = refusal["case"] as? String ?? "?"
            let request = try F.object(refusal["request"])
            #expect(try S.refusalCode(request["reply"]) == expected[name], "\(name)")
            let filed = try S.filedStatement(try F.object(request["params"]))
            // The statement the case names is the one it filed, byte for byte.
            #expect(SecretCanonicalJSON.encode(try F.object(refusal["statement"])) == filed, "\(name)")
            #expect(throws: SecretReplyFault.self, "\(name) was read") { try SecretUseStatement(bytes: filed) }
            let items = SecretUseCard.items(try S.record("v4-flat-host-get.json", carrying: filed), members: S.members)
            #expect(items.count == 1 && items.allSatisfy { $0.readable == nil }, "\(name): the card was read")
            #expect(SecretUseCard.offeredDurations(items).isEmpty, "\(name)")
        }
    }

    /// The vault's own filing refusals: a forwarded-mode statement from the
    /// vault's route, and a `dedup_key` from another requester. The phone
    /// reads each code, and a refused filing serves no card to answer.
    @Test func vaultFilingRefusalsServeNoCard() throws {
        let expected = [
            "forwarded-statement-from-the-vault": "elicitation_requester_refused",
            "dedup-key-from-aft": "elicitation_invalid_request",
        ]
        let cases = try #require(try S.file("vault-filing-refusals.json")["cases"] as? [[String: Any]])
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for refusal in cases {
            let name = refusal["case"] as? String ?? "?"
            let request = try F.object(refusal["request"])
            #expect(request["method"] as? String == "consent.request", "\(name)")
            let reply = try F.object(request["reply"])
            #expect(reply["result"] == nil, "\(name): the refusal names a card")
            #expect(try S.refusalCode(reply) == expected[name], "\(name)")
        }
    }

    @Test(arguments: ["aft-fleet-filing-refusal.json", "aft-fleet-local-v2-filing-refusal.json",
                      "cerebellum-fleet-filing-refusal.json"])
    func moduleFilingRefusalIsWellFormed(file: String) throws {
        // These are replies to filing modules, not replies the phone receives.
        let recording = try S.file(file)
        #expect(recording["requester_label"] as? String == (file.hasPrefix("aft-") ? "reserved:aft" : "reserved:cerebellum"))
        let call = try F.object(recording["request"])
        #expect(call["method"] as? String == "consent.request")
        let params = try F.object(call["params"])
        #expect(params["kind"] as? String == "secret_use")
        #expect(!(try S.filedStatement(params)).isEmpty)
        let reply = try F.object(call["reply"])
        #expect(Set(reply.keys) == ["error"])
        let error = try F.object(reply["error"])
        #expect(error["code"] as? String == "elicitation_requester_refused")
        #expect((error["message"] as? String)?.isEmpty == false)
    }
}

/// Each recorded signed fleet answer, replayed through the production card, card
/// model and vault session: the phone offers the recorded duration, builds
/// the recorded envelope's signed fields naming its own consent key, signs
/// them with that key, and answers the card through Cingulate with the
/// recorded fields plus the phone's reader features. Nothing goes to the vault, which
/// reads the answer from the card. These tests used to expect the envelope
/// to go to the vault as `secret.approve` first; that was the wrong path for
/// a fleet card.
@MainActor
struct SecretFleetFlatAnswerTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples

    /// One recorded fleet case, filed on a computer that holds this phone's
    /// consent key, ready to be allowed.
    struct Answering {
        let record: ElicitationRecord
        let requestID: String
        /// The recorded `consent.answer` params.
        let params: [String: Any]
        let result: [String: Any]
        let duration: SecretModule.Duration
        let issued: Date
        /// The recorded envelope naming this phone's consent key instead of
        /// the recording's: the bytes the phone must sign and send.
        let expected: Data
        /// The recorded envelope itself, naming another key.
        let recorded: Data
        let vault: SecretFakeVault
        let consent: SecretFleetConsent
        let store: ElicitationStore
        /// The approval key's maker, which must sign nothing.
        let maker: SoftwareApprovalKeyMaker
    }

    static func answering(_ name: String, answer: [String: Any]? = nil) async throws -> Answering {
        let record = try S.record("\(name)-get.json")
        let statement = try SecretUseStatement(bytes: try S.servedStatement(record))
        let answer = try answer ?? S.file("\(name)-answer.json")
        let params = try F.object(answer["params"])
        let result = try S.result(of: answer)
        let recorded = try F.bytes(params["envelope_b64url"])
        var fields = try F.object(try JSONSerialization.jsonObject(with: recorded))
        // The envelope is canonical JSON, so rewriting one field and
        // encoding again gives exactly the bytes the phone must build.
        try #require(SecretCanonicalJSON.encode(fields) == recorded)
        let recordedFingerprint = try #require(fields["device_fingerprint"] as? String)
        let issuedAt = try #require(fields["issued_at_ms"] as? Int64)
        let duration = try #require((fields["duration"] as? String).flatMap(SecretModule.Duration.init(rawValue:)))
        let issued = F.date(millis: issuedAt)
        // The card's computer holds this phone's consent key, which is not
        // the recording's, so only a fingerprint the phone derives from its
        // own key can match.
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        #expect(consent.fingerprint != recordedFingerprint)
        fields["device_fingerprint"] = consent.fingerprint
        let expected = try #require(SecretCanonicalJSON.encode(fields))
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return Answering(record: record, requestID: statement.requestID, params: params, result: result, duration: duration,
                         issued: issued, expected: expected, recorded: recorded, vault: vault, consent: consent,
                         store: store, maker: maker)
    }

    /// The recorded answered card, its signed answer carrying `envelope`.
    static func answeredCard(_ result: [String: Any], envelope: Data) throws -> [String: Any] {
        var card = try F.object(result["elicitation"])
        var answer = try F.object(card["secretUseAnswer"])
        answer["envelope_b64url"] = Base64URL.encode(envelope)
        card["secretUseAnswer"] = answer
        return card
    }

    /// The recorded `consent.answer` reply, its signed answer carrying
    /// `envelope`.
    static func answerReply(_ result: [String: Any], envelope: Data) throws -> String {
        var result = result
        result["elicitation"] = try answeredCard(result, envelope: envelope)
        return try F.text(result)
    }

    /// Allow with the recorded duration, through the production card model.
    static func allow(_ a: Answering) async -> SecretUseCardModel {
        let model = a.store.secretUseModel(for: a.record)
        model.chosenDuration = a.duration
        await model.allow(a.record, store: a.store, computer: "Study computer", now: a.issued)
        return model
    }

    @Test(arguments: ["v4", "v4-flat-host", "v4-flat-prefix", "v4-flat-login", "local-v2"])
    func answerSendsTheRecordedParams(name: String) async throws {
        try await checkSignedAnswer(Self.answering(name))
    }

    /// The browser asks nothing more before the Fonso signs in, so the card says that a yes means that.
    @Test func aSavedLoginsCardAsksWhetherToSignIn() async throws {
        let login = try await Self.answering("v4-flat-login")
        let items = SecretUseCard.items(login.record, members: login.store.secretVaultMembers)
        let name = try #require(items.first?.statement?.secret.name)
        let title = "Sign in to login.example.test with the saved login “\(name)”?"
        #expect(SecretUseCard.heading(login.record, items: items, computer: nil) == title)
        let view = SecretUseCardView(store: login.store, record: login.record, clock: { login.issued })
        view.refreshContent()
        #expect(SecretUseSamples.accessibilityLabels(in: view).contains(title))
        let typed = "The Fonso never sees the password. The computer types it into the sign-in form."
        #expect(SecretUseSamples.accessibilityLabels(in: view).contains(typed))

        let key = try await Self.answering("v4-flat-host")
        let others = SecretUseCard.items(key.record, members: key.store.secretVaultMembers)
        #expect(SecretUseCard.heading(key.record, items: others, computer: nil) == "A Fonso wants to use a secret")

        #expect(SecretUseCard.explanation(others) == "The Fonso never sees the secret. The computer adds it to the Fonso's requests.")
        #expect(SecretUseCard.explanation(items + others) == "The Fonso never sees these secrets.")

        #expect(SecretUseCard.signInHeading(name: "site", origins: ["https://a.test:443"])
            == "Sign in to a.test with the saved login “site”?")
        #expect(SecretUseCard.signInHeading(name: "site", origins: ["https://a.test:8443"])
            == "Sign in to a.test:8443 with the saved login “site”?")
        #expect(SecretUseCard.signInHeading(name: "site", origins: ["http://nas.local:5000"])
            == "Sign in to http://nas.local:5000 with the saved login “site”?")
        #expect(SecretUseCard.signInHeading(name: "site", origins: ["https://a.test", "https://b.test"])
            == "Sign in with the saved login “site”?")
    }

    @Test
    func sshAnswerSendsTheRecordedParams() async throws {
        let a = try await Self.answering("local-v2-ssh")
        #expect(a.record.subject.label == "Cedar")
        #expect(a.record.subject.agentID == "agent-A" && a.record.subject.headAgentID == "agent-A")
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-A", name: "Cedar", harness: "pi", session: "s-cedar", creature: nil)])
        let summary = ElicitationScreen.attentionSummary(a.record, directory: directory,
                                                         members: a.store.secretVaultMembers, computerNames: [])
        #expect(summary.asker == "Cedar asks")
        let view = SecretUseCardView(store: a.store, record: a.record, directory: directory, clock: { a.issued })
        view.refreshContent()
        func controls(_ root: UIView) -> [UIControl] {
            ((root as? UIControl).map { [$0] } ?? []) + root.subviews.flatMap(controls)
        }
        let labels = controls(view).compactMap(\.accessibilityLabel)
        #expect(labels.contains("Verify it’s you to approve"), "\(labels)")
        #expect(labels.contains("Decline"), "\(labels)")
        #expect(a.duration == .once)
        try await checkSignedAnswer(a)
    }

    @Test func aMatchedLocalCardNamesThePhonePairingNotTheServedComputer() async throws {
        let a = try await Self.answering("local-v2")
        let source = try #require(a.vault.computerID)
        let fields = try F.object(try F.object(try S.result("local-v2-get.json")["secretUse"])["computer"])
        let servedName = try #require(fields["name"] as? String)
        let pairedName = "Locally paired computer"
        try #require(pairedName != servedName)
        a.store.pairedDisplayNames = { ComputerDisplayNames(names: [source: pairedName], machineIDs: [:]) }
        let view = SecretUseCardView(store: a.store, record: a.record, clock: { a.issued })
        view.refreshContent()
        let labels = SecretUseSamples.accessibilityLabels(in: view)
        #expect(labels.contains { $0.contains(pairedName) }, "\(labels)")
        #expect(!labels.contains { $0.contains(servedName) }, "\(labels)")
    }

    @Test func anUnmatchedMemberDrawsUnreadableAndCannotAllow() async throws {
        let record = try S.record("unmatched-member-get.json")
        let nowMillis = try #require(record.createdAtMs)
        let issued = F.date(millis: nowMillis)
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        try #require(items.count == 1 && items.first?.readable == nil)
        let model = store.secretUseModel(for: record)
        #expect(model.offersDecline)
        #expect(model.allowBlocker(record, items: items, nowMillis: nowMillis) == SecretUseCard.unreadableLine)

        let view = SecretUseCardView(store: store, record: record, clock: { issued })
        view.refreshContent()
        let labels = SecretUseSamples.accessibilityLabels(in: view)
        #expect(labels.contains("A Fonso wants to use a secret"), "\(labels)")
        #expect(labels.contains("This request can't be read here, so it can't be allowed."), "\(labels)")
        #expect(labels.contains("Decline"), "\(labels)")
        #expect(!labels.contains { $0.contains("Unknown computer ‹33333333›") }, "\(labels)")
        model.chosenDuration = .once
        await model.allow(record, store: store, computer: "Locally paired computer", now: issued)
        #expect(consent.maker.signatures == 0 && maker.signatures == 0)
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(await vault.calls(.consentAnswer).isEmpty)
    }

    @Test func pairedDesktopAllowUsesTheSignedFleetAnswerShape() async throws {
        try await checkSignedAnswer(Self.answering("v4", answer: S.file("paired-desktop-v4-allow.json")))
    }

    @Test func acceptedFleetEnvelopeUsesTheSignedFleetAnswerShape() async throws {
        let file = S.folder.deletingLastPathComponent().appendingPathComponent("secret-use-envelope-v1/accepted-answer.json")
        let answer = try F.object(JSONSerialization.jsonObject(with: Data(contentsOf: file)))
        try await checkSignedAnswer(Self.answering("v4", answer: answer))
    }

    private func checkSignedAnswer(_ a: Answering) async throws {
        await a.vault.script(.consentAnswer, .body(try Self.answerReply(a.result, envelope: a.expected)))
        let items = SecretUseCard.items(a.record, members: a.store.secretVaultMembers)
        #expect(items.count == 1 && items[0].readable?.vaultComputer == 0, "the card isn't readable")
        #expect(a.store.offersSecretApproval(items))
        let statement = try #require(items.first?.statement)
        let offered = a.store.secretUseModel(for: a.record).offeredDurations(items)
        #expect(offered == (statement.localUse == nil ? [.once, .session] : [.once]))
        #expect(offered.contains(a.duration))
        let model = await Self.allow(a)

        // Nothing goes to the vault.
        #expect(await a.vault.calls(.secretApprove).isEmpty, "a fleet approval went to the vault")
        #expect(await a.vault.calls(.secretPhoneKeysRegister).isEmpty)
        // One `consent.answer` with the recorded fields and the phone's reader
        // features. The envelope names this phone's consent key, which signs it.
        let answers = await a.vault.calls(.consentAnswer)
        try #require(answers.count == 1)
        #expect(answers[0].keys == Set(a.params.keys))
        #expect(answers[0].params["choiceId"] == a.params["choiceId"] as? String)
        #expect(answers[0].params["elicitationId"] == a.params["elicitationId"] as? String)
        let recordedFeatures = try #require(a.params["clientFeatures"] as? [String])
        #expect(answers[0].clientFeatures == ConsentFixture.answerFeatures(recordedFeatures + ElicitationWireKeys.savedSecretFeatures))
        let sentEnvelope = try #require(answers[0].params["envelope_b64url"].flatMap(Base64URL.decode))
        #expect(sentEnvelope == a.expected, "the phone built a different envelope")
        let sentSignature = try #require(answers[0].params["signature_b64url"].flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: a.consent.publicKey),
                "not signed with the consent key")
        // One device check, with the consent key.
        #expect(a.consent.maker.signatures == 1 && a.maker.signatures == 0)
        #expect(model.results[a.requestID] == .granted)
        #expect(model.stage == .finished)
        #expect(a.store.localState(id: a.record.id) == .answeredHere)
    }

    @Test func pairedPhoneDeclineDeclaresFleetSupportWithoutSigning() async throws {
        let name = "paired-phone-v4-decline.json"
        let answer = try F.object(try S.file(name)["answer"])
        let params = try F.object(answer["params"])
        let record = try S.record("v4-get.json")
        let issued = F.date(millis: try #require(record.createdAtMs))
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        await vault.script(.consentAnswer, .body(try F.text(S.result(of: answer))))

        await store.declineSecretUse(record)

        let answers = await vault.calls(.consentAnswer)
        try #require(answers.count == 1, "\(name)")
        let sent = answers[0]
        #expect(sent.keys == Set(params.keys) && sent.keys == ["choiceId", "elicitationId", "clientFeatures"], "\(name)")
        #expect(sent.params["choiceId"] == "decline" && sent.params["choiceId"] == params["choiceId"] as? String, "\(name)")
        #expect(sent.params["elicitationId"] == record.elicitationID &&
                sent.params["elicitationId"] == params["elicitationId"] as? String, "\(name)")
        let features = try #require(sent.clientFeatures, "\(name)")
        #expect(features.contains("secret-use-envelope"), "\(name)")
        let recordedFeatures = try #require(params["clientFeatures"] as? [String])
        #expect(features == ConsentFixture.answerFeatures(recordedFeatures + ElicitationWireKeys.savedSecretFeatures), "\(name)")
        #expect(consent.maker.signatures == 0 && maker.signatures == 0)
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test(arguments: ["paired-phone-v4-decline.json", "paired-desktop-v4-decline.json"])
    func pairedDeclineReplyDecodesWithAnAnsweringDevice(file: String) throws {
        let answer = try F.object(try S.file(file)["answer"])
        let reply = try JSONSerialization.data(withJSONObject: try F.object(answer["reply"]))
        let result = try S.result(of: answer)
        let wire = try F.object(result["elicitation"])
        try #require(wire["answeredDevice"] as? String != nil, "\(file)")
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentAnswer.rawValue)
        guard case let .settled(receipt) = try ElicitationReplyParser.answerOutcome(data: body) else {
            Issue.record("\(file): the decline did not settle the card")
            return
        }
        #expect(receipt.elicitationID == (try S.record("v4-get.json")).elicitationID, "\(file)")
        #expect(receipt.answeredChoiceID == "decline" && !receipt.isPending, "\(file)")
        #expect(receipt.secretUseAnswerEnvelope == nil, "\(file)")
    }

    /// The recorded unsigned-answer refusal is definite: nothing was
    /// recorded, the pending card is read back, and the answer is not sent
    /// again. The phone's own fleet allow carries both the envelope and a
    /// valid signature, so it never sends the unsigned request refused here.
    @Test func anUnsignedAnswerRefusalIsDefiniteAndNeverSentAgain() async throws {
        let a = try await Self.answering("v4")
        let refusal = try S.file("v4-unsigned-answer.json")
        let unsignedParams = try F.object(refusal["params"])
        #expect(refusal["method"] as? String == "consent.answer")
        #expect(unsignedParams["envelope_b64url"] != nil && unsignedParams["signature_b64url"] == nil)
        let code = try Self.recordedRefusalCode(refusal)
        #expect(code == "elicitation_invalid_answer")
        let pending = try S.record("v4-unsigned-get.json")
        #expect(pending.isPending && pending.elicitationID == a.record.elicitationID)
        #expect(try S.servedStatement(pending) == S.servedStatement(a.record))
        await a.vault.setTracksEffects(true)
        // The fake hands a `.body` to the reply reader as the unwrapped
        // result, so the recorded `{error}` reply is replayed as the module
        // error frame the transport turns it into, carrying the recorded
        // code, and the recorded card as its `result` alone.
        await a.vault.script(.consentAnswer, .errorFrame(code))
        await a.vault.script(.consentGet, .body(try F.text(try S.result("v4-unsigned-get.json"))))

        let model = await Self.allow(a)

        let answers = await a.vault.calls(.consentAnswer)
        try #require(answers.count == 1)
        let sentEnvelopeText = try #require(answers[0].params["envelope_b64url"])
        let sentSignatureText = try #require(answers[0].params["signature_b64url"])
        #expect(!sentEnvelopeText.isEmpty && !sentSignatureText.isEmpty)
        let sentEnvelope = try #require(Base64URL.decode(sentEnvelopeText))
        let sentSignature = try #require(Base64URL.decode(sentSignatureText))
        #expect(!sentEnvelope.isEmpty && !sentSignature.isEmpty)
        #expect(sentEnvelope == a.expected)
        #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: a.consent.publicKey))
        #expect(model.stage == .choosing, "a definite refusal was left as may have arrived")
        #expect(model.results.isEmpty && model.offersDecline)
        #expect(a.store.failure?.text == ElicitationFailure.notAnsweredLine)
        #expect(a.store.localState(id: a.record.id) == .none)
        #expect(a.store.records[a.record.id]?.isPending == true)
        #expect(a.store.pending.map(\.elicitationID).contains(a.record.elicitationID))
        #expect(await a.vault.calls(.consentGet).count == 1)
        #expect(await a.vault.settledLookups.isEmpty)
        #expect(a.consent.maker.signatures == 1 && a.maker.signatures == 0)

        await model.resolveUnconfirmed(a.record, store: a.store)
        #expect(await a.vault.calls(.consentAnswer).count == 1, "the refused answer was sent again")
        #expect(await a.vault.calls(.consentGet).count == 1)
    }

    /// The code the recorded unsigned-answer refusal carries, read through
    /// the production reply path, which throws it as the call's error.
    static func recordedRefusalCode(_ refusal: [String: Any]) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: try F.object(refusal["reply"]))
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.consentAnswer.rawValue)
        } catch {
            return try #require(error.managementCode, "the recorded refusal carries no code")
        }
        Issue.record("the recorded unsigned answer read as a result")
        throw CancellationError()
    }

    /// The same refusal when the card can't be read back afterwards: the
    /// refusal alone says nothing was recorded, so the card is still
    /// answerable, with Decline, and is not left waiting as an answer that
    /// may have arrived.
    @Test func anUnsignedAnswerRefusalIsDefiniteWithoutAReadBack() async throws {
        let a = try await Self.answering("v4")
        let code = try Self.recordedRefusalCode(try S.file("v4-unsigned-answer.json"))
        await a.vault.setTracksEffects(true)
        await a.vault.script(.consentAnswer, .errorFrame(code))
        await a.vault.script(.consentGet, .lost)

        let model = await Self.allow(a)

        #expect(model.stage == .choosing, "a definite refusal was left as may have arrived")
        #expect(model.results.isEmpty && model.offersDecline)
        #expect(a.store.failure?.text == ElicitationFailure.notAnsweredLine)
        #expect(a.store.localState(id: a.record.id) == .none)
        #expect(a.store.pending.map(\.elicitationID).contains(a.record.elicitationID))
        #expect(await a.vault.settledLookups.isEmpty)
        await model.resolveUnconfirmed(a.record, store: a.store)
        #expect(await a.vault.calls(.consentAnswer).count == 1, "the refused answer was sent again")
    }

    /// A fleet answer whose reply is lost is never sent again: the card waits
    /// unconfirmed, without Decline, until the transport's record or the
    /// card read back says what happened.
    @Test func aLostReplyIsReadBackAndNeverSentAgain() async throws {
        let name = "v4-flat-host"
        let a = try await Self.answering(name)
        await a.vault.setTracksEffects(true)
        await a.vault.script(.consentAnswer, .lost)
        // The card can't be read at first either.
        await a.vault.script(.consentGet, .lost)
        let model = await Self.allow(a)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline)
        #expect(a.store.localState(id: a.record.id) == .settling)
        let effect = try #require(await a.vault.settledLookups.first, "the transport's record wasn't asked")

        // The answer landed; the transport can't say, but the card can.
        await a.vault.settle(effect, .indeterminate)
        await a.vault.script(.consentGet, .body(try F.text(try Self.answeredCard(a.result, envelope: a.expected))))
        await model.resolveUnconfirmed(a.record, store: a.store)
        #expect(model.stage == .finished)
        #expect(model.results[a.requestID] == .granted)
        #expect(a.store.localState(id: a.record.id) == .answeredHere)
        #expect(await a.vault.calls(.consentAnswer).count == 1, "the signed answer was sent again")
        #expect(await a.vault.calls(.consentGet).count == 2)
        #expect(await a.vault.calls(.secretApprove).isEmpty)
        #expect(a.consent.maker.signatures == 1)
    }

    /// A card whose recorded signed answer carries another envelope, such as
    /// another phone's, was not answered by this phone, even though the
    /// choice is the same.
    @Test func anotherEnvelopeIsNotThisPhonesAnswer() async throws {
        let name = "v4-flat-host"
        let a = try await Self.answering(name)
        #expect(a.recorded != a.expected)
        await a.vault.script(.consentAnswer, .body(try Self.answerReply(a.result, envelope: a.recorded)))
        await a.vault.script(.consentGet, .body(try F.text(try Self.answeredCard(a.result, envelope: a.recorded))))
        let model = await Self.allow(a)
        #expect(a.store.localState(id: a.record.id) == .alreadySettled)
        #expect(model.stage == .finished)
        #expect(model.results.isEmpty)
        #expect(await a.vault.calls(.consentAnswer).count == 1)
        #expect(await a.vault.calls(.secretApprove).isEmpty)
    }
}

/// The card the issuing vault files for a worker's request, from
/// `reserved:claustrum` with the request id as `dedup_key`, read through the
/// production record decoder and card.
@MainActor
struct SecretVaultFiledWorkerCardTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples

    /// The card names the agent from the subject (`Cedar`) as asking through
    /// a worker, and offers what its fleet statement allows.
    @Test func theCardNamesTheFonsoThroughAWorker() async throws {
        let record = try S.record("vault-worker-get.json")
        #expect(record.subject.label == "Cedar")
        #expect(record.subject.viaWorker)
        #expect(record.subject.agentID == "agent-A" && record.subject.headAgentID == "agent-A")
        #expect(record.requesterName == "Credential Vault")
        let items = SecretUseCard.items(record, members: S.members)
        try #require(items.count == 1)
        let statement = try #require(items[0].statement, "the card isn't readable")
        #expect(statement.isFleet && statement.scope.kind == "worker" && statement.agentID == "agent-A")
        #expect(SecretUseCard.offeredDurations(items) == [.once, .session])

        // This phone knows agent-A as Cedar, the name the subject gives.
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-A", name: "Cedar", harness: "pi", session: "s-cedar", creature: nil)])
        let agent = SecretUseCard.agent(for: statement, subject: record.subject) { directory.entry(agentID: $0) }
        #expect(agent.title == "A worker of Cedar")
        #expect(agent.mismatchWarning == nil)
        #expect(SecretUseAgentRow(agent: agent, askedFrom: nil).accessibilityLabel == "A worker of Cedar")
        let summary = ElicitationScreen.attentionSummary(record, directory: directory, members: S.members, computerNames: [])
        #expect(summary.asker == "A worker of Cedar asks")
        #expect(summary.title == "A Fonso wants to use a secret")
        // The subject's label is still checked: a phone that knows agent-A
        // by another name warns that the request calls itself Cedar.
        let other = SecretUseSamples.directory()
        let warned = SecretUseCard.agent(for: statement, subject: record.subject) { other.entry(agentID: $0) }
        #expect(warned.mismatchWarning == "The request calls itself Cedar.")

        // Drawn with this phone's consent key registered on the computer,
        // the card offers Allow, its durations and Decline.
        let issued = F.date(millis: try #require(record.createdAtMs))
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let (store, _) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let view = SecretUseCardView(store: store, record: record, directory: directory, clock: { issued })
        view.refreshContent()
        func controls(_ root: UIView) -> [UIControl] {
            ((root as? UIControl).map { [$0] } ?? []) + root.subviews.flatMap(controls)
        }
        let labels = controls(view).compactMap(\.accessibilityLabel)
        #expect(labels.contains("Verify it’s you to approve"), "\(labels)")
        #expect(labels.contains("Decline"), "\(labels)")
        #expect(labels.contains(SecretUseCard.durationLabel(.session)), "\(labels)")
    }

    /// Filing the same request again with the same `dedup_key` names the
    /// card already filed, so the phone keeps the one card.
    @Test func aResendKeepsTheSameCard() throws {
        let record = try S.record("vault-worker-get.json")
        let served = try S.servedStatement(record)
        let requestID = try SecretUseStatement(bytes: served).requestID
        for name in ["vault-worker-filing.json", "vault-worker-resend.json"] {
            let call = try S.file(name)
            #expect(call["method"] as? String == "consent.request", "\(name)")
            let params = try F.object(call["params"])
            #expect(params["kind"] as? String == "secret_use", "\(name)")
            #expect(params["dedup_key"] as? String == requestID, "\(name)")
            #expect(try S.filedStatement(params) == served, "\(name)")
            #expect(try S.result(name)["elicitation_id"] as? String == record.elicitationID, "\(name)")
        }
        // Served again after the resend, the card is still the one card.
        let issued = F.date(millis: try #require(record.createdAtMs))
        let (store, _) = S.store(S.vault(),
                                 consent: try SecretFleetConsent(), at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        store.apply(page: ElicitationListPage(records: [try S.record("vault-worker-get.json")], unreadable: []))
        #expect(store.pending.map(\.elicitationID) == [record.elicitationID])
    }

    /// Allowing the vault-filed worker card answers it through Cingulate as
    /// any fleet card is: one `consent.answer` carrying the envelope this
    /// phone signed with its consent key and the signature, and nothing sent
    /// to the vault.
    @Test func allowAnswersThroughCingulateOnly() async throws {
        let record = try S.record("vault-worker-get.json")
        let served = try S.servedStatement(record)
        let statement = try SecretUseStatement(bytes: served)
        let issuedAt = try #require(record.createdAtMs)
        let issued = F.date(millis: issuedAt)
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let expected = try SecretEnvelope(
            decision: .allow, duration: .once,
            grantExpiresAtMillis: SecretEnvelopeTimes.grantExpiry(
                for: .once, issuedAtMillis: issuedAt, requestExpiresAtMillis: statement.requestExpiresAtMillis),
            issuedAtMillis: issuedAt, deviceFingerprint: consent.fingerprint,
            items: [SecretEnvelope.Item(requestID: statement.requestID, statementSHA256: F.sha256(served))]
        ).canonicalBytes()
        let allowID = try #require(record.soleOrdinaryOption(effect: .grant)?.id)
        await vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: allowID, object: try S.result("vault-worker-get.json"), signedEnvelope: expected)))
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.chosenDuration = .once
        await model.allow(record, store: store, computer: "Study computer", now: issued)
        if model.isConfirmingPermanent { await model.allow(record, store: store, computer: "Study computer", now: issued) }

        #expect(await vault.calls(.secretApprove).isEmpty, "a fleet approval went to the vault")
        #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty)
        let answers = await vault.calls(.consentAnswer)
        try #require(answers.count == 1)
        #expect(answers[0].keys == ["choiceId", "clientFeatures", "elicitationId", "envelope_b64url", "signature_b64url"])
        #expect(answers[0].params["choiceId"] == allowID)
        #expect(answers[0].params["elicitationId"] == record.elicitationID)
        #expect(answers[0].clientFeatures == ConsentFixture.answerFeatures(CingulateClientFeatures.fleetSecretUseAnswer))
        let sentEnvelope = try #require(answers[0].params["envelope_b64url"].flatMap(Base64URL.decode))
        #expect(sentEnvelope == expected)
        let sentSignature = try #require(answers[0].params["signature_b64url"].flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: consent.publicKey))
        #expect(consent.maker.signatures == 1 && maker.signatures == 0)
        #expect(model.results[statement.requestID] == .granted)
        #expect(store.localState(id: record.id) == .answeredHere)
    }
}

@MainActor
struct SecretVaultFiledNullAgentCardTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples
    nonisolated private static let prefixes = ["null-agent-v4", "null-agent-local-v2-sudo", "null-agent-local-v2-ssh"]

    @Test(arguments: prefixes)
    func theVaultAsksAndThePhoneOnlyDeclines(_ prefix: String) async throws {
        let record = try S.record("\(prefix)-get.json")
        #expect(record.subject.label == "Credential Vault")
        #expect(record.subject.agentID == nil && record.subject.headAgentID == nil)
        #expect(record.requesterName == "Credential Vault")
        let items = SecretUseCard.items(record, members: S.members)
        try #require(items.count == 1)
        let statement = try #require(items[0].statement)
        #expect(statement.agentID == nil && statement.isFleet)
        #expect(statement.durations == (prefix == "null-agent-v4" ? [.once, .session] : [.once]))
        let filed = try S.filedStatement(try F.object(try S.file("\(prefix)-filing.json")["params"]))
        #expect(try S.servedStatement(record) == filed)

        let issued = F.date(millis: try #require(record.createdAtMs))
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        try #require(store.offersSecretApproval(items), "A missing key would hide the actions for a different reason")
        let model = store.secretUseModel(for: record)
        #expect(model.offersDecline && !model.offersAllow(items))
        #expect(model.offeredDurations(items).isEmpty)
        #expect(model.duration(items) == nil)

        let directory = AgentCreatureDirectory()
        let summary = ElicitationScreen.attentionSummary(record, directory: directory, members: S.members, computerNames: [])
        #expect(summary.asker == "Credential Vault asks")
        #expect(summary.title == "Review the vault's requested access.")
        let screen = ElicitationScreen(elicitationID: record.id, store: store, directory: directory, clock: { issued })
        screen.loadViewIfNeeded()
        let card = try #require(screen.view.subviews.compactMap { $0 as? SecretUseCardView }.first)
        screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            card.traitOverrides.preferredContentSizeCategory = category
            card.refreshContent()
            let labels = SecretUseSamples.accessibilityLabels(in: screen.view)
            #expect(labels.filter { $0.contains("Credential Vault") } == ["Credential Vault asks"], "\(labels)")
            #expect(labels.contains(record.prompt))
            #expect(labels.allSatisfy { !$0.localizedCaseInsensitiveContains("Fonso") }, "\(labels)")
            #expect(controls(in: card).compactMap(\.accessibilityLabel) == ["Decline"])
        }

        model.chosenDuration = .once
        await model.allow(record, store: store, computer: "Study computer", now: issued)
        #expect(model.stage == .choosing)
        #expect(consent.maker.signatures == 0 && maker.signatures == 0)
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(await vault.calls(.consentAnswer).isEmpty)
    }

    private func controls(in view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap { controls(in: $0) }
    }

    @Test(arguments: prefixes)
    func aMissingAgentIDIsUnreadable(_ prefix: String) throws {
        let file = "\(prefix)-get.json"
        let served = try S.servedStatement(S.record(file))
        var object = try F.object(JSONSerialization.jsonObject(with: served))
        try #require(object.removeValue(forKey: "agent_id") is NSNull)
        let bytes = try #require(SecretCanonicalJSON.encode(object))
        #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: bytes) }
        let record = try S.record(file, carrying: bytes)
        let items = SecretUseCard.items(record, members: S.members)
        try #require(items.count == 1)
        #expect(items[0].readable == nil)
        #expect(!SecretUseCard.hasOnlyUnattributedRequests(items))
    }

    @Test(arguments: prefixes)
    func recordedAllowsStillDecode(_ prefix: String) throws {
        let answer = try S.file("\(prefix)-allow.json")
        let params = try F.object(answer["params"])
        let reply = try JSONSerialization.data(withJSONObject: try F.object(answer["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentAnswer.rawValue)
        guard case let .settled(receipt) = try ElicitationReplyParser.answerOutcome(data: body) else {
            Issue.record("The recorded allow did not settle the card")
            return
        }
        let pending = try S.record("\(prefix)-get.json")
        #expect(receipt.elicitationID == pending.elicitationID)
        #expect(receipt.answeredChoiceID == "allow" && !receipt.isPending)
        #expect(try S.servedStatement(receipt) == S.servedStatement(pending))
        if prefix == "null-agent-local-v2-sudo" {
            #expect(receipt.secretUseAnswerEnvelope == nil, "This Desktop recording didn't carry a signature")
            #expect(params["signature_b64url"] == nil)
        } else {
            let recorded = try F.bytes(params["envelope_b64url"])
            #expect(receipt.secretUseAnswerEnvelope == recorded)
            let fields = try F.object(JSONSerialization.jsonObject(with: recorded))
            #expect(fields["duration"] as? String == "once")
            let answerWire = try F.object(try F.object(try S.result(of: answer)["elicitation"])["secretUseAnswer"])
            #expect(try F.bytes(answerWire["signature_b64url"]) == F.bytes(params["signature_b64url"]))
        }
    }

    @Test func aMixedFilingIsRecordedAsARefusal() throws {
        let call = try S.file("null-agent-mixed-filing-refusal.json")
        try checkFilingRefusal(call)
        let params = try F.object(call["params"])
        let use = try F.object(params["secret_use"])
        let items = try #require(use["items"] as? [[String: Any]])
        let statements = try items.map { item in
            try SecretUseStatement(bytes: F.bytes(item["statement_b64url"]))
        }
        #expect(statements.map(\.agentID) == [nil, "agent-A"])
    }

    @Test
    func aFleetSSHStatementMustOfferOnlyOnce() throws {
        let file = try S.file("local-v2-ssh-fleet-durations-refusal.json")
        let cases = try #require(file["cases"] as? [[String: Any]])
        let expected = ["once-and-session": ["once", "session"], "session-only": ["session"]]
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for refusal in cases {
            let call = try F.object(refusal["request"])
            try checkFilingRefusal(call)
            let name = try #require(refusal["case"] as? String)
            let statement = try F.object(refusal["statement"])
            #expect(statement["durations"] as? [String] == expected[name])
            let bytes = try S.filedStatement(F.object(call["params"]))
            #expect(SecretCanonicalJSON.encode(statement) == bytes)
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: bytes) }
        }
    }

    private func checkFilingRefusal(_ call: [String: Any]) throws {
        #expect(call["method"] as? String == "consent.request")
        #expect(try F.object(call["params"])["kind"] as? String == "secret_use")
        let reply = try F.object(call["reply"])
        #expect(Set(reply.keys) == ["error"])
        #expect(try S.refusalCode(reply) == "elicitation_invalid_request")
        #expect(try (F.object(reply["error"])["message"] as? String)?.isEmpty == false)
    }

    @Test func declineMatchesTheRecordingWithoutAnApprovalKey() async throws {
        let answer = try S.file("null-agent-v4-decline.json")
        let params = try F.object(answer["params"])
        let result = try S.result(of: answer)
        // The decline was recorded on a separate card. Start from that card's terms, before it was answered.
        var wire = try F.object(result["elicitation"])
        wire["state"] = "pending"
        for key in ["answeredAtMs", "answeredChoiceId", "answeredSurface"] { wire.removeValue(forKey: key) }
        let record = try ElicitationRecord(wire: wire)
        let items = SecretUseCard.items(record, members: S.members)
        #expect(SecretUseCard.hasOnlyUnattributedRequests(items))
        let issued = F.date(millis: try #require(record.createdAtMs))
        let vault = S.vault()
        let consent = try SecretFleetConsent()
        let (store, maker) = S.store(vault, consent: consent, at: issued)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        try #require(!store.offersSecretApproval(items))
        let card = SecretUseCardView(store: store, record: record, clock: { issued })
        card.refreshContent()
        #expect(controls(in: card).compactMap(\.accessibilityLabel) == ["Decline"])
        await vault.script(.consentAnswer, .body(try F.text(result)))

        await store.declineSecretUse(record)

        let answers = await vault.calls(.consentAnswer)
        try #require(answers.count == 1)
        let sent = answers[0]
        #expect(sent.keys == Set(params.keys) && sent.keys == ["choiceId", "elicitationId", "clientFeatures"])
        #expect(sent.params["choiceId"] == params["choiceId"] as? String && sent.params["choiceId"] == "decline")
        #expect(sent.params["elicitationId"] == params["elicitationId"] as? String)
        let recordedFeatures = try #require(params["clientFeatures"] as? [String])
        #expect(sent.clientFeatures == ConsentFixture.answerFeatures(recordedFeatures + ElicitationWireKeys.savedSecretFeatures))
        #expect(consent.maker.signatures == 0 && maker.signatures == 0)
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(store.localState(id: record.id) == .answeredHere)
    }
}
