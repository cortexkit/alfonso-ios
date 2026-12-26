import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ManifestCardSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/manifest-binding-v1")
    static let now = Date(timeIntervalSince1970: Double(ManifestBindingSamples.now) / 1_000)
    static func sample(_ file: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(file + ".json"))) as? [String: Any])
    }
    static func rawCard(_ file: String = "phone-get") throws -> [String: Any] {
        let reply = try #require(try sample(file)["reply"] as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }
    static func record(_ file: String = "phone-get") throws -> ElicitationRecord {
        try ElicitationRecord(wire: rawCard(file))
    }
    static func body(_ file: String) throws -> Data {
        let sample = try sample(file)
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: #require(sample["reply"])),
                                                   method: #require(sample["method"] as? String))
    }
    static func params(_ file: String) throws -> Data {
        let params = try #require(try sample(file)["params"] as? [String: Any])
        return try #require(SecretCanonicalJSON.encode(params))
    }

    static func answerParams(_ file: String) throws -> Data {
        let params = try #require(try sample(file)["params"] as? [String: Any])
        return try #require(SecretCanonicalJSON.encode(try ConsentFixture.answerParams(params)))
    }
}

/// Records the full production parameter object, including feature arrays, while
/// delegating scripted transport behavior and effect settlement to the shared fake.
actor ManifestCardTestClient: ManagementClient {
    let vault: SecretFakeVault
    nonisolated let computerID: String?
    nonisolated let vaultMemberID: String?
    private(set) var requests: [(String, Data)] = []
    private var vaultAdmission: SecretTestGate?

    func holdVaultAdmission(on gate: SecretTestGate) { vaultAdmission = gate }

    init(_ vault: SecretFakeVault = SecretFakeVault()) {
        self.vault = vault
        computerID = vault.computerID
        vaultMemberID = vault.vaultMemberID
    }
    func isOperationAvailable(_ method: String) async -> Bool { await vault.isOperationAvailable(method) }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append((method, try #require(SecretCanonicalJSON.encode(params))))
        return try await vault.call(method: method, params: params)
    }
    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, dispatchAllowed: nil)
    }
    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if method == FedOperation.manifestApprove.rawValue {
            await vaultAdmission?.wait()
        }
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        if method == FedOperation.consentAnswer.rawValue {
            let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "/unused", method: method)
            #expect(try wire == FedJSONObject.snapshot(params))
        }
        requests.append((method, try #require(SecretCanonicalJSON.encode(params))))
        return try await vault.callTracked(method: method, params: params)
    }
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await vault.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }
    func bodies(_ operation: FedOperation) -> [Data] { requests.filter { $0.0 == operation.rawValue }.map(\.1) }
}

@MainActor @Suite struct ManifestBindingCardTests {
    typealias F = ManifestCardSamples

    func setup(clients: [ManifestCardTestClient], maker: SoftwareApprovalKeyMaker = SoftwareApprovalKeyMaker(),
               now: Date = F.now, journal: ManifestBindingJournal? = nil) -> ElicitationStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker)
        return ElicitationStore(clients: clients, now: { now }, makeSecretSession: { client in
            SecretVaultSession(client: client, keyStore: keyStore,
                deviceFingerprint: { ManifestBindingSamples.fingerprint }, clock: { now })
        }, manifestBindingJournal: journal ?? ManifestBindingJournal(folder: folder))
    }

    func scriptHome(_ client: ManifestCardTestClient, home: Bool = true, member: String? = nil) async {
        let member = member.map { "\"\($0)\"" } ?? "null"
        await client.vault.always(.secretHome, .body("{\"home\":\(home),\"home_member_id\":\(member)}"))
    }

    @Test func theWholeTaggedFolderIsHeldByteForByte() throws {
        let inventory = try Data(contentsOf: F.folder.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: inventory))) == "be66298539e3a61a2f853bbc808f5182f0b5738f69be0b99de8aa8a1472a9539")
        let lines = String(decoding: inventory, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 19)
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 1)
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            let data = try Data(contentsOf: F.folder.appendingPathComponent(name))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == String(parts[0]))
        }
    }

    @Test func everyPhoneSampleRunsThroughTheProductionDecoders() throws {
        let card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: F.body("phone-get")))
        #expect(card.isManifestBinding)
        #expect(card.manifestBinding == (try ManifestBindingSamples.statement()))
        for name in ["phone-answer-allow", "phone-answer-decline"] {
            let body = try F.body(name)
            _ = try ElicitationReplyParser.answerOutcome(data: body)
            let root = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let answered = try ElicitationRecord(wire: #require(root["elicitation"]))
            let statement = try #require(answered.manifestBinding)
            #expect(answered.state == "answered")
            #expect(answered.manifestBindingAnswer?.statementSHA256 == statement.statementSHA256)
            #expect(answered.manifestBindingAnswer?.decision == (name == "phone-answer-allow" ? "allow" : "decline"))
            #expect((answered.manifestBindingAnswer?.envelopeSHA256 != nil) == (name == "phone-answer-allow"))
        }
        #expect(throws: ManagementCallError.self) { try F.body("phone-answer-expired") }
        let refused = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: F.body("phone-refuse-mismatch")))
        #expect(refused.isManifestBinding && refused.manifestBinding == nil)
    }

    @Test func everyServedFactMustMatchAndExpiryCannotBeRounded() throws {
        for field in ["agent_id", "app_slug", "repo", "installation_permissions", "statement_sha256", "statement_b64url"] {
            var card = try F.rawCard()
            var body = try #require(card["manifestBinding"] as? [String: Any])
            body[field] = NSNull()
            card["manifestBinding"] = body
            #expect(try ElicitationRecord(wire: card).manifestBinding == nil)
        }
        for value: Any in [true, "1794441700123", 1_794_441_700_123.5, NSNull(), 1_794_441_700_124 as Int64] {
            var card = try F.rawCard()
            card["expiresAtMs"] = value
            #expect(try ElicitationRecord(wire: card).manifestBinding == nil)
        }
    }

    @Test func mismatchAndGenericOptionsCannotSignOrReachTheVault() async throws {
        let client = ManifestCardTestClient()
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker)
        let bad = try F.record("phone-refuse-mismatch")
        let model = store.manifestBindingModel(for: bad)
        await model.allow(bad, store: store)
        let good = try F.record()
        for option in good.options { await store.tap(option, on: good); await store.tap(option, on: good) }
        #expect(maker.keysMade == 0 && maker.signatures == 0)
        #expect(await client.requests.isEmpty)
    }

    @Test func allowSignsOnceThenAnswersWithThePublishedEnvelopeAndFeatures() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker)
        let card = try F.record()
        await store.manifestBindingModel(for: card).allow(card, store: store)
        #expect(maker.keysMade == 1 && maker.signatures == 1)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow")])
        let calls = await client.requests.map(\.0)
        #expect(calls == ["secret.home", "secret.phone_keys_register", "manifest.approve", "consent.answer"])
        #expect(store.record(id: card.id)?.answeredChoiceID == "allow")
        await store.manifestBindingModel(for: card).allow(card, store: store)
        #expect(await client.bodies(.manifestApprove).count == 1)
    }

    @Test func declineHasExactlyThePublishedParamsAndNeverTouchesTheVaultOrKey() async throws {
        let client = ManifestCardTestClient()
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-decline"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker)
        let card = try F.record()
        await store.declineManifestBinding(card)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-decline")])
        #expect(await client.requests.count == 1)
        #expect(maker.keysMade == 0 && maker.signatures == 0)
    }

    @Test func expiryDisablesBothChoicesWithoutSigningAndLateAnswerMatchesTheSample() async throws {
        let client = ManifestCardTestClient()
        let maker = SoftwareApprovalKeyMaker()
        let card = try F.record()
        let expiry = try #require(card.manifestBinding?.expiresAtMillis)
        let store = setup(clients: [client], maker: maker, now: Date(timeIntervalSince1970: Double(expiry) / 1_000))
        await store.manifestBindingModel(for: card).allow(card, store: store)
        await store.declineManifestBinding(card)
        #expect(store.manifestBindingExpired(card))
        #expect(await client.requests.isEmpty)
        #expect(maker.signatures == 0)
        // An already-approved answer that races the deadline has allow's exact
        // bytes, but Cingulate refuses it. Never infer a recorded answer.
        await client.vault.script(.consentAnswer, .errorFrame("elicitation_expired"))
        let params = try #require(try F.sample("phone-answer-expired")["params"] as? [String: Any])
        let encoded = try #require(params["envelope_b64url"] as? String)
        let envelope = try #require(Base64URL.decode(encoded))
        await #expect(throws: (any Error).self) {
            try await client.answerElicitation(id: card.elicitationID, choiceID: "allow", envelope: envelope,
                                               features: [ElicitationWireKeys.featureManifestBindingApproval])
        }
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-expired")])
    }

    @Test func labelsAndTitlesComeFromTheStatementAndAgentDirectory() throws {
        let card = try F.record()
        #expect(ManifestBindingCard.heading(statement: card.manifestBinding, agentName: "Alfonso") == "Let Alfonso's bot work on Octo-Owner/New-Repo?")
        #expect(ManifestBindingCard.permissionLabel("pull_requests") == "Pull requests")
        #expect(ManifestBindingCard.permissionLabel("contents") == "Contents")
        #expect(ManifestBindingCard.heading(statement: nil, agentName: "Filer supplied") == "Repository approval")
    }

    @Test func sealedPushShowsOnlyTheVouchedAgentName() throws {
        let fields: [String: Any] = ["kind": "elicitation", "elicitationId": "el_1", "cardKind": "manifest_binding",
                                    "agentName": "Alfonso", "subject": "private-owner/private-repo contents: admin",
                                    "repo": "private-owner/private-repo", "installation_permissions": ["contents": "admin"]]
        let body = try #require(PushPayloadReader.cardDeliveryBody(inPlaintext: JSONSerialization.data(withJSONObject: fields)))
        #expect(body == "Approve a repository for Alfonso")
        #expect(!body.contains("private") && !body.contains("admin") && !body.contains("contents"))
    }
}

extension ManifestBindingCardTests {
    @Test func supersededApprovalOffersOnlyDeclineAfterRebuildingFromTheStore() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .refusal("superseded", "permanent"))
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-decline"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker)
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.offersDecline && !model.offersAllow)
        #expect(model.notice == "A newer request has replaced this one.")
        store.discardManifestBindingModel(for: card)
        let rebuilt = store.manifestBindingModel(for: card)
        #expect(rebuilt !== model)
        #expect(rebuilt.offersDecline && !rebuilt.offersAllow)
        #expect(rebuilt.notice == "A newer request has replaced this one.")
        await rebuilt.allow(card, store: store)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).isEmpty)
        await store.declineManifestBinding(card)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-decline")])
        #expect(store.record(id: card.id)?.answeredChoiceID == "decline")
    }

    @Test func supersededLostReplyOffersOnlyDeclineAfterRebuildingFromTheStore() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.setTracksEffects(true)
        await client.vault.script(.manifestApprove, .lost)
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker)
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.stage == .unconfirmed)
        let effect = try #require(model.pending?.effect)
        await client.vault.settle(effect, .moduleError("superseded"))
        await model.resolve(card, store: store)
        #expect(model.offersDecline && !model.offersAllow)
        #expect(model.notice == "A newer request has replaced this one.")
        #expect(model.pending == nil)
        store.discardManifestBindingModel(for: card)
        let rebuilt = store.manifestBindingModel(for: card)
        #expect(rebuilt !== model)
        #expect(rebuilt.offersDecline && !rebuilt.offersAllow)
        #expect(rebuilt.notice == "A newer request has replaced this one.")
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).isEmpty)
        #expect(maker.signatures == 1)
    }

    @Test func homeUnavailableRefusalKeepsAllow() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .refusal("home_unavailable", "retry"))
        let store = setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.offersAllow && model.offersDecline)
        #expect(model.notice == "Couldn't reach the computer.")
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test(arguments: ["superseded", "expired", "already_bound", "bound_to_other_agent", "unknown_version", "stale_base"])
    func finalRefusalsAreRememberedOnlyForTheirCardAndOnlyInMemory(_ code: String) async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .refusal(code, "permanent"))
        let store = setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.offersDecline && !model.offersAllow)
        #expect(model.notice == ManifestBindingRefusal(code: code).sentence(computerName: "the computer"))
        #expect(store.manifestBindingJournal.entries().isEmpty)
        var otherRaw = try F.rawCard()
        otherRaw["elicitationId"] = "el_other"
        let otherCard = try ElicitationRecord(wire: otherRaw)
        #expect(store.manifestBindingModel(for: otherCard).offersAllow)
        let relaunched = setup(clients: [client], journal: ManifestBindingJournal(folder: store.manifestBindingJournal.folder))
        #expect(relaunched.manifestBindingModel(for: card).offersAllow)
        #expect(relaunched.manifestBindingModel(for: card).notice == nil)
    }

    @Test(arguments: ["github_unavailable", "identity_unavailable", "store_error", "pairing_unavailable", "approval_invalid", "future_code"])
    func retryableRefusalsKeepAllow(_ code: String) async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .refusal(code, "retry"))
        let store = setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.offersAllow && model.offersDecline)
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test(arguments: ["answered", "expired", "withdrawn"])
    func aFreshClosedReadTakesPrecedenceOverTheFinalRefusal(_ state: String) async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.script(.manifestApprove, .refusal("superseded", "permanent"))
        let store = setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.displayedNotice(card, store: store) == "A newer request has replaced this one.")
        var raw = try F.rawCard()
        if state == "answered" {
            let answer = try #require(JSONSerialization.jsonObject(with: F.body("phone-answer-decline")) as? [String: Any])
            raw = try #require(answer["elicitation"] as? [String: Any])
        } else { raw["state"] = state }
        await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)))
        let current = try #require(await store.loadRecord(id: card.id))
        #expect(current.state == state)
        #expect(model.status(current, store: store) != nil)
        #expect(model.displayedNotice(current, store: store) == nil)
        #expect(!store.canAnswer(current))
    }

    @Test func aClosedPhoneRouteOnTheOtherComputerDoesNotBlockTheRepositoryCard() async throws {
        let home = ManifestCardTestClient()
        let other = ManifestCardTestClient(SecretFakeVault(computerID: "other", memberID: SecretHomes.member("1")))
        await scriptHome(home, member: home.vaultMemberID)
        await other.vault.always(.secretHome, .refusal("not_found", "permanent"))
        await home.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        await home.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [home, other], maker: maker)
        let card = try F.record()
        await store.manifestBindingModel(for: card).allow(card, store: store)
        #expect(maker.signatures == 1)
        #expect(await home.requests.map(\.0) == ["secret.home", "secret.phone_keys_register", "manifest.approve", "consent.answer"])
        #expect(await other.requests.map(\.0) == ["secret.home"])
        #expect(store.record(id: card.id)?.answeredChoiceID == "allow")
    }

    @Test func aPointerToAComputerThatRefusedDiscoveryCannotStartAnApproval() async throws {
        let filer = ManifestCardTestClient()
        let other = ManifestCardTestClient(SecretFakeVault(computerID: "other", memberID: SecretHomes.member("1")))
        await scriptHome(filer, home: false, member: other.vaultMemberID)
        await other.vault.always(.secretHome, .refusal("not_found", "permanent"))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [filer, other], maker: maker)
        let card = try F.record()
        await store.manifestBindingModel(for: card).allow(card, store: store)
        #expect(maker.keysMade == 0 && maker.signatures == 0)
        #expect(await filer.requests.map(\.0) == ["secret.home"])
        #expect(await other.requests.map(\.0) == ["secret.home"])
    }

    @Test(arguments: [false, true])
    func homeResolutionRoutesApprovalAwayFromTheFilingComputer(filerDeclinesLookup: Bool) async throws {
        let filer = ManifestCardTestClient(SecretFakeVault(computerID: "filer", memberID: SecretHomes.member("1")))
        let home = ManifestCardTestClient(SecretFakeVault(computerID: "home", memberID: SecretHomes.member("3")))
        if filerDeclinesLookup {
            await filer.vault.always(.secretHome, .refusal("not_found", "permanent"))
        } else {
            await scriptHome(filer, home: false, member: home.vaultMemberID)
        }
        await scriptHome(home, member: home.vaultMemberID)
        await home.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        await filer.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        let store = setup(clients: [filer, home])
        let card = try F.record()
        await store.manifestBindingModel(for: card).allow(card, store: store)
        #expect(await filer.bodies(.manifestApprove).isEmpty)
        #expect(await filer.bodies(.secretPhoneKeysRegister).isEmpty)
        #expect(await home.bodies(.manifestApprove).count == 1)
        #expect(await home.bodies(.consentAnswer).isEmpty)
        #expect(await filer.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow")])
    }

    @Test func aLostVaultReplyIsJournaledAndSettledWithoutResigningOrResending() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.setTracksEffects(true)
        await client.vault.script(.manifestApprove, .lost)
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let journal = ManifestBindingJournal(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let store = setup(clients: [client], maker: maker, journal: journal)
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        #expect(model.stage == .unconfirmed)
        #expect(!model.offersDecline)
        let saved = try #require(journal.entry(cardComputerKey: "computer-a", cardID: "el_1"))
        let effect = try #require(saved.effect)
        await store.declineManifestBinding(card)
        await model.allow(card, store: store)
        await model.resolve(card, store: store)
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).isEmpty)
        // A fresh store simulates relaunch; its model restores before any tap.
        let relaunched = setup(clients: [client], maker: maker, journal: ManifestBindingJournal(folder: journal.folder))
        let restored = relaunched.manifestBindingModel(for: card)
        #expect(restored.stage == .unconfirmed)
        await client.vault.settle(effect, .body(String(decoding: try ManifestBindingSamples.body("approve.resend"), as: UTF8.self)))
        await restored.resolve(card, store: relaunched)
        #expect(restored.stage == .finished)
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow")])
        #expect(maker.signatures == 1)
        // A card settlement does not erase the independently approved vault fact.
        #expect(journal.entry(cardComputerKey: "computer-a", cardID: "el_1")?.approved == true)
    }

    @Test func vaultRefusalAndFaceIDCancellationNeverAnswerAllow() async throws {
        for cancel in [false, true] {
            let client = ManifestCardTestClient()
            await scriptHome(client)
            await client.vault.script(.manifestApprove, .refusal("superseded", "permanent"))
            let maker = SoftwareApprovalKeyMaker()
            if cancel { maker.signingRefusal = .authenticationRefused }
            let store = setup(clients: [client], maker: maker)
            let card = try F.record()
            let model = store.manifestBindingModel(for: card)
            await model.allow(card, store: store)
            #expect(await client.bodies(.consentAnswer).isEmpty)
            #expect(await client.bodies(.manifestApprove).count == (cancel ? 0 : 1))
            #expect(model.stage == .choosing && model.offersDecline)
            #expect(model.offersAllow == cancel)
        }
    }

    @Test func lostCardAnswerUsesTheStoreEffectReadAndNeverRepeatsTheApproval() async throws {
        let client = ManifestCardTestClient()
        await scriptHome(client)
        await client.vault.setTracksEffects(true)
        await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        await client.vault.script(.consentAnswer, .lost)
        // Registration is not effect-tracked; approval and card answer are.
        await client.vault.settle("fedeffect1:2:test", .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        let store = setup(clients: [client])
        let card = try F.record()
        let model = store.manifestBindingModel(for: card)
        await model.allow(card, store: store)
        await model.allow(card, store: store)
        await model.resolve(card, store: store)
        #expect(await client.bodies(.manifestApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).count == 1)
        #expect(await client.vault.settledLookups == ["fedeffect1:2:test"])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    @Test func theFeatureIsAvailableOnlyOnBuildsThatCanSignAndAdvertisedOnReads() async throws {
        #expect(ElicitationWireKeys.featureManifestBindingApproval == "manifest-binding-approval")
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("manifest-binding-approval"))
        #else
        #expect(CingulateClientFeatures.declared.contains("manifest-binding-approval"))
        #endif
        let client = ManifestCardTestClient()
        await client.vault.script(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
        await client.vault.script(.consentListPending, .body("{\"revision\":\"r\",\"records\":[]}"))
        _ = try await client.pendingConsents()
        _ = try await client.elicitation(id: "el_1")
        for (_, body) in await client.requests {
            let params = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(params["clientFeatures"] as? [String] == CingulateClientFeatures.declared)
        }
    }
}

extension ManifestBindingCardTests {
    @Test func startupReadsJournaledEffectsAndDoesNotCallTheVaultAgain() async throws {
        let client = ManifestCardTestClient()
        let card = try F.record()
        let journal = ManifestBindingJournal(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let envelope = try ManifestBindingSamples.bytes(ManifestBindingSamples.sample("envelope"), "envelope_b64url")
        try journal.save(.init(cardComputerKey: "computer-a", cardID: "el_1", vaultComputerKey: "computer-a",
                               envelope: envelope, effect: "fedeffect1:old:test", approved: false))
        await client.vault.script(.consentGet, .body(String(decoding: try F.body("phone-get"), as: UTF8.self)))
        await client.vault.script(.consentAnswer, .body(String(decoding: try F.body("phone-answer-allow"), as: UTF8.self)))
        await client.vault.settle("fedeffect1:old:test", .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        let maker = SoftwareApprovalKeyMaker()
        let store = setup(clients: [client], maker: maker, journal: journal)
        await store.resolveJournaledSecretApprovals()
        #expect(await client.vault.settledLookups == ["fedeffect1:old:test"])
        #expect(await client.bodies(.manifestApprove).isEmpty)
        #expect(await client.bodies(.consentAnswer) == [try F.answerParams("phone-answer-allow")])
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(maker.signatures == 0)
    }

    @Test func relaunchReadsAnAttemptedAnswerWithoutReapprovingOrUsingAnUnboundEnvelope() async throws {
        for attempted in [false, true] {
            let client = ManifestCardTestClient()
            let journal = ManifestBindingJournal(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let envelope = attempted
                ? try ManifestBindingSamples.bytes(ManifestBindingSamples.sample("envelope"), "envelope_b64url")
                : Data("{}".utf8)
            try journal.save(.init(cardComputerKey: "computer-a", cardID: "el_1", vaultComputerKey: "computer-a",
                                   envelope: envelope, effect: "fedeffect1:old:test", approved: true, answerStarted: attempted))
            let maker = SoftwareApprovalKeyMaker()
            let store = setup(clients: [client], maker: maker, journal: journal)
            let card = try F.record()
            let model = store.manifestBindingModel(for: card)
            await model.resolve(card, store: store)
            await model.allow(card, store: store)
            await store.declineManifestBinding(card)
            #expect(await client.bodies(.consentGet).count == (attempted ? 1 : 0))
            #expect(await client.bodies(.consentAnswer).isEmpty)
            #expect(await client.bodies(.manifestApprove).isEmpty)
            #expect(maker.signatures == 0)
        }
    }
}

extension ManifestBindingCardTests {
    @Test func cardAnswersSendExactlyThePublishedFieldsEvenWithAnActiveChat() throws {
        for name in ["phone-answer-allow", "phone-answer-decline", "phone-answer-expired"] {
            let published = try #require(try F.sample(name)["params"] as? [String: Any])
            var typed: [String: any Sendable] = [
                "elicitationId": try #require(published["elicitationId"] as? String),
                "choiceId": try #require(published["choiceId"] as? String),
                "clientFeatures": try #require(published["clientFeatures"] as? [String]),
            ]
            if let envelope = published["envelope_b64url"] as? String { typed["envelope_b64url"] = envelope }
            #expect(SecretCanonicalJSON.encode(typed) == (try F.params(name)))
            let wire = try FedManagementClient.wireParams(typed, harness: "ck-app", sessionID: "phone-session",
                callerDirectory: "/ambient", method: FedOperation.consentAnswer.rawValue).jsonData()
            let sent = try #require(JSONSerialization.jsonObject(with: wire) as? NSDictionary)
            #expect(sent == published as NSDictionary)
        }
    }
}
