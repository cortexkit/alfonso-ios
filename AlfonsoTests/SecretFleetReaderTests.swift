import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The vault's fleet reader recordings. The v1.1 folder separates the vault
/// member (`…0a`) from the daemon machine (`…0b`) in approvals and removals.
enum SecretFleetReaderSamples {
    static let taggedFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-fleet-readers-v1")
    static let folder = taggedFolder.deletingLastPathComponent()
        .appendingPathComponent("secret-fleet-readers-v1.1")
    /// The vault every recording was made on.
    static let vaultMemberID = "fed-computer:0000000000000000000000000000000a"
    /// Each tagged file's digest. The vault published these with the tag.
    static let inventory: [String: String] = [
        "README.md": "afb6a2b028d1a37146b0d2ad2d16f6e4034da8b23f716d7116bcea442799cea2",
        "approve-envelopes.json": "3d0976c45747a2eb545aaf6fd8ad068ba323005de101bb7edd98b54f95835042",
        "card-answers.json": "8143724d8f9f9b0f629f6db2e27bd33820ba97519ca881eba24fdffd5b3b7b06",
        "check.rs": "64e52443753ae7c484de8324e86b78c9880e9fb9007ee867e4e776453c0829ec",
        "flow-requests.json": "4bcdd8d407e6af22ff794a6623079c5e5fc697c2239a6961cd6e902750e25179",
        "removals.json": "22d19cd146e3f33d1d950da1ca60fea2685cb8e24eb5eb6d7bfe92de6913e3dc",
        "switch-cards.json": "3741bfff40612a38288bb3dcb7b37eb3ba0b057b09f93f0f4d75387fdf41f8f4",
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func array(_ name: String) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [[String: Any]])
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    /// A strict unpadded base64url member, decoded.
    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(Base64URL.decode))
    }

    /// A recorded reply as the JSON text a fake computer answers with.
    static func text(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    static func sha256(_ data: Data) -> String {
        Hex.lowercase(Data(SHA256.hash(data: data)))
    }

    /// The moment `millis` milliseconds after 1970, as a clock the phone reads
    /// back to exactly that millisecond. Half a millisecond is added because
    /// a `Date` keeps a floating-point count of seconds since 2001, and the
    /// exact millisecond can come back one lower once rounded down.
    static func date(millis: Int64) -> Date {
        Date(timeIntervalSince1970: (Double(millis) + 0.5) / 1_000)
    }

    /// One `approve-envelopes.json` case, by its name.
    static func approveCase(_ name: String) throws -> [String: Any] {
        let cases = try array("approve-envelopes.json").filter { $0["case"] as? String == name }
        try #require(cases.count == 1, "\(name): not exactly one case of that name")
        return cases[0]
    }

    /// One recorded statement of the pinned `secret-use-fleet-statements-v1`
    /// set: the single item a served card (`<version>-get.json`) carries.
    static func pinnedFleetStatement(_ file: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1/\(file)")
        let root = try object(try JSONSerialization.jsonObject(with: Data(contentsOf: url)))
        let use = try object(try object(try object(root["reply"])["result"])["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try bytes(items[0]["statement_b64url"])
    }

    /// A pending `secret_use` card's object carrying `statements` under
    /// `requestIDs`, filed `issuedAt` and open until `expiresAt`, both in
    /// milliseconds.
    static func recordObject(
        statements: [Data], requestIDs: [String], issuedAt: Int64, expiresAt: Int64
    ) throws -> [String: Any] {
        var object = try SecretUseSamples.recordObject(
            items: zip(requestIDs, statements).map { id, statement -> (String?, Data?) in (id, statement) },
            subject: ["agentId": "review-agent", "label": "review-agent"])
        object["createdAtMs"] = issuedAt - 1_000
        object["expiresAtMs"] = expiresAt
        return object
    }
}

/// This phone's Connected Devices consent key, held in software in place of
/// the Secure Enclave, through the production key store and registry. Its
/// maker counts every signature, so a test can tell which key signed.
@MainActor
struct SecretFleetConsent {
    let registry: ConfigConsentKeyRegistry
    let maker: SoftwareApprovalKeyMaker
    /// The key's 65-byte public key.
    let publicKey: Data

    /// The key's fingerprint, derived here from the key itself: SHA-256 of
    /// its public key, as Callosum reports a registered key's.
    var fingerprint: String { SecretFleetReaderSamples.sha256(publicKey) }

    /// `enabled` false stands for a build that can't hold the key
    /// (`ConfigConsentBuild`, a simulator).
    init(enabled: Bool = true) throws {
        let made = try ConfigConsentKeyTests.registry(enabled: enabled)
        registry = made.0
        maker = made.1
        publicKey = try SecretSoftwareSigner(seed: maker.seed).publicKeyX963()
    }

    /// The status reply of a computer, naming `vault`: `name` is a
    /// `key-operations.json` case, by default one whose computer holds this
    /// key.
    func status(on vault: SecretFakeVault, _ name: String = "status_registered") throws -> String {
        var reply = try #require(ConfigConsentSamples.keyCases()[name]?["reply"] as? [String: Any])
        reply["computer"] = vault.computerID
        if name == "status_registered" {
            #expect(reply["fingerprint"] as? String == fingerprint, "the sample status names another key")
        }
        return try SecretFleetReaderSamples.text(reply)
    }

    /// Reads the consent key status over `vault`'s session, as the app does
    /// after each new session, and finds this key registered there.
    func register(on vault: SecretFakeVault) async throws {
        await vault.always(.consentKeyStatus, .body(try status(on: vault)))
        let computerID = try #require(vault.computerID)
        await registry.sessionReady(computerID: computerID, client: vault)
        try #require(registry.registration(computerID: computerID)?.keyFingerprint == fingerprint)
    }
}

/// The fake vault keeps one session for its whole life, so a consent key
/// registration read over it stays the live session's.
extension SecretFakeVault: ConfigConsentSessions {
    func liveSessionSerial() async -> UInt64? { 1 }
}

/// The fleet statements (`ck-secret-use-statement/v4` and
/// `ck-secret-local-use-statement/v2`) through the production statement
/// reader, as strictly as the versions before them.
struct SecretFleetStatementTests {
    private typealias F = SecretFleetReaderSamples

    @Test func samplesAreTheTaggedFiles() throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: F.taggedFolder.path)
        #expect(Set(held) == Set(F.inventory.keys))
        for (name, digest) in F.inventory {
            let bytes = try Data(contentsOf: F.taggedFolder.appendingPathComponent(name))
            #expect(F.sha256(bytes) == digest, "\(name) is not the tagged file")
        }
    }

    @Test func correctedReaderSamplesMatchTheirManifest() throws {
        let files = ["approve-envelopes.json", "card-answers.json", "flow-requests.json", "removals.json", "switch-cards.json"]
        let held = try FileManager.default.contentsOfDirectory(atPath: F.folder.path)
        #expect(Set(held) == Set(files + ["SHA256SUMS", "README.md", "check.rs"]))
        let sums = try F.data("SHA256SUMS")
        #expect(F.sha256(sums) == "19b1aad4fad52d68b7bf6a01c917a25c3be7bc6a1bbb25f5a16588f88991729a")
        let expected = try files.map { "\(F.sha256(try F.data($0)))  \($0)\n" }.joined()
        #expect(String(decoding: sums, as: UTF8.self) == expected)
        #expect(F.sha256(try F.data("README.md")) == "8a2a7beb62a6955d55f32c0d9336ce37fc75c0bb2abd51a9249da009fff53903")
        #expect(F.sha256(try F.data("check.rs")) == "ace83be0f3cc97ff5416ccc8ccdccbfa855d228c20236d501c65f8b10dfd4dc6")
    }

    /// Every statement the fleet vault filed reads, with the fields the
    /// recording shows; the one forwarded-mode statement reads as a v1 statement with no `mode`.
    @Test func recordedStatementsRead() throws {
        for sample in try F.array("approve-envelopes.json") {
            let name = try #require(sample["case"] as? String)
            for value in try #require(sample["statements_b64url"] as? [String]) {
                let bytes = try F.bytes(value)
                let object = try F.object(try JSONSerialization.jsonObject(with: bytes))
                let statement: SecretUseStatement
                do { statement = try SecretUseStatement(bytes: bytes) } catch {
                    Issue.record("\(name): \(object["v"] ?? "no version") was refused: \(error)")
                    continue
                }
                #expect(statement.memberID == F.vaultMemberID, "\(name)")
                #expect(statement.askingMemberID == nil, "\(name)")
                #expect(statement.agentID == "review-agent", "\(name)")
                #expect(statement.coverage == "scope", "\(name)")
                switch object["v"] as? String {
                case "ck-secret-use-statement/v4":
                    #expect(statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once, .session], "\(name)")
                    #expect(statement.use == .apiKey(host: "x.test", pathPrefix: "/repos", location: "authorization_bearer"),
                            "\(name)")
                case "ck-secret-local-use-statement/v2":
                    #expect(statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once], "\(name)")
                    #expect(statement.localUse?.target == .sudo(user: "root"), "\(name)")
                    #expect(statement.localUse?.purpose == "fixture", "\(name)")
                case "ck-secret-use-statement/v1":
                    #expect(!statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once, .hour, .session, .permanent], "\(name)")
                default:
                    Issue.record("\(name): a version this test doesn't expect")
                }
            }
        }
    }

    /// The pinned fleet set's v4 and local v2 sudo statements offer only what each version allows.
    @Test func pinnedFleetStatementsRead() throws {
        let v4 = try SecretUseStatement(bytes: F.pinnedFleetStatement("v4-get.json"))
        #expect(v4.isFleet && v4.askingMemberID == nil)
        guard case .extended = v4.use else { Issue.record("v4-get: not read as an extended scope"); return }
        #expect(v4.durations.allSatisfy(SecretUseStatement.fleetDurations.contains))
        let sudo = try SecretUseStatement(bytes: F.pinnedFleetStatement("local-v2-get.json"))
        #expect(sudo.isFleet && sudo.durations == [.once] && sudo.localUse?.program == "sudo")
    }

    @Test
    func pinnedFleetSSHStatementReads() throws {
        let ssh = try SecretUseStatement(bytes: F.pinnedFleetStatement("local-v2-ssh-get.json"))
        #expect(ssh.isFleet && ssh.durations == [.once] && ssh.localUse?.program == "ssh")
        #expect(ssh.agentID == "agent-A")
    }

    /// Each statement the vault refuses to file (no `mode`, an asker, a
    /// malformed member id, `permanent` or `hour`) is refused here too.
    @Test(arguments: ["v4-filing-refusals.json", "local-v2-filing-refusals.json"])
    func statementsTheVaultRefusesToFileAreRefused(_ file: String) throws {
        try checkFilingRefusals(file)
    }

    @Test
    func sshStatementsTheVaultRefusesToFileAreRefused() throws {
        try checkFilingRefusals("local-v2-ssh-filing-refusals.json")
    }

    private func checkFilingRefusals(_ file: String) throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1")
        let root = try F.object(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(file))))
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)
        for refusal in cases {
            let name = "\(file) \(refusal["case"] as? String ?? "?")"
            let statement = try #require(SecretCanonicalJSON.encode(try F.object(refusal["statement"])))
            #expect(throws: SecretReplyFault.self, "\(name) was read") { try SecretUseStatement(bytes: statement) }
        }
    }

    /// A fleet statement's fields are closed and exactly typed: a missing or
    /// wrong `mode`, an asker, an extra member, a longer duration or a version
    /// this build doesn't know is refused, never read leniently.
    @Test func fleetStatementsAreReadStrictly() throws {
        let v4 = try statementObject("once-granted")
        let sudo = try statementObject("session-refused-local-program")
        let asker = "fed-computer:11111111111111111111111111111111"
        let cases: [(String, [String: Any], (inout [String: Any]) -> Void, SecretReplyFault)] = [
            ("v4 without mode", v4, { $0["mode"] = nil }, .missing("mode")),
            ("v4 forwarded mode", v4, { $0["mode"] = "forwarded" }, .malformed("mode")),
            ("v4 mode not a string", v4, { $0["mode"] = 1 }, .malformed("mode")),
            ("v4 with an asker", v4, { $0["asking_member_id"] = asker }, .malformed("statement")),
            ("v4 with an extra member", v4, { $0["extra"] = "hidden" }, .malformed("statement")),
            ("v4 offering an unknown length", v4, { $0["durations"] = ["once", "week"] }, .malformed("durations")),
            ("v4 offering permanent", v4, { $0["durations"] = ["once", "session", "permanent"] }, .malformed("durations")),
            ("v4 durations out of order", v4, { $0["durations"] = ["session", "once"] }, .malformed("durations")),
            ("v4 covering workers", v4, { $0["coverage"] = "agent_and_workers" }, .malformed("durations")),
            ("v4 mixing both use shapes", v4, { object in
                var use = object["use"] as? [String: Any] ?? [:]
                use["rules"] = [["host": "x.test", "path_prefix": "/repos"]]
                object["use"] = use
            }, .malformed("use")),
            ("v4 expiry not a number", v4, { $0["request_expires_at_ms"] = "1797639917526" }, .malformed("request_expires_at_ms")),
            ("v3 with mode", v4, { $0["v"] = SecretUseStatement.extendedTag }, .malformed("statement")),
            ("unknown use version", v4, { $0["v"] = "ck-secret-use-statement/v5" }, .malformed("v")),
            ("local v2 without mode", sudo, { $0["mode"] = nil }, .missing("mode")),
            ("local v2 forwarded mode", sudo, { $0["mode"] = "forwarded" }, .malformed("mode")),
            ("local v2 with an asker", sudo, { $0["asking_member_id"] = asker }, .malformed("statement")),
            ("local v2 with an extra member", sudo, { $0["extra"] = "hidden" }, .malformed("statement")),
            ("local v2 sudo offering session", sudo, { $0["durations"] = ["once", "session"] }, .malformed("durations")),
            ("local v1 with mode", sudo, { $0["v"] = SecretLocalStatement.tag }, .malformed("statement")),
            ("unknown local version", sudo, { $0["v"] = "ck-secret-local-use-statement/v3" }, .malformed("v")),
        ]
        try checkStatementRefusals(cases)
        // The originals read, so each refusal above is the edit's.
        for original in [v4, sudo] {
            _ = try SecretUseStatement(bytes: try #require(SecretCanonicalJSON.encode(original)))
        }
        // Only `once` or only `session` is still within the fleet rules.
        for durations in [["once"], ["session"]] {
            var object = v4
            object["durations"] = durations
            #expect(try SecretUseStatement(bytes: try #require(SecretCanonicalJSON.encode(object))).durations.map(\.rawValue)
                    == durations)
        }
    }

    @Test
    func fleetSSHStatementDurationsAreReadStrictly() throws {
        let bytes = try F.pinnedFleetStatement("local-v2-ssh-get.json")
        _ = try SecretUseStatement(bytes: bytes)
        let ssh = try F.object(try JSONSerialization.jsonObject(with: bytes))
        try checkStatementRefusals([
            ("local v2 ssh offering session", ssh, { $0["durations"] = ["once", "session"] }, .malformed("durations")),
            ("local v2 ssh offering v1's durations", ssh, { $0["durations"] = ["once", "hour", "session"] },
             .malformed("durations")),
        ])
    }

    private func checkStatementRefusals(
        _ cases: [(String, [String: Any], (inout [String: Any]) -> Void, SecretReplyFault)]
    ) throws {
        for (name, original, edit, fault) in cases {
            var object = original
            edit(&object)
            let bytes = try #require(SecretCanonicalJSON.encode(object), "\(name)")
            #expect(throws: fault, "\(name) was read") { try SecretUseStatement(bytes: bytes) }
        }
    }

    private func statementObject(_ name: String) throws -> [String: Any] {
        let values = try #require(try F.approveCase(name)["statements_b64url"] as? [String])
        return try F.object(try JSONSerialization.jsonObject(with: F.bytes(values.first)))
    }
}

/// Each `secret.approve` the fleet vault answered, replayed through the
/// production card, card model and vault session: the phone must build the
/// recorded envelope (every signed byte; the signature itself can't be
/// reproduced) and offer only the durations the statements allow. A fleet
/// card's envelope answers the card through Cingulate and never goes to the
/// vault; a card with no mode still goes to the vault, whose recorded reply
/// is read to the right outcome and never sent again after a refusal.
@MainActor
struct SecretFleetApproveTests {
    private typealias F = SecretFleetReaderSamples

    /// What the vault answered.
    enum Answer: Equatable {
        case granted
        /// Every item refused with this code.
        case everyItemRefused(String)
        /// The whole reply refused with this code and class.
        case wholeReplyRefused(String, String)
    }

    /// Whether the phone itself would build the recorded envelope.
    enum Building: Equatable {
        /// From the card, with the duration the recording chose, signed with
        /// this phone's consent key: the recorded envelope naming that key's
        /// fingerprint.
        case sameEnvelope
        /// The statement carries no `mode` (the vault filed it before it
        /// switched to fleet mode), so the phone signs it as it always has:
        /// with its approval key, naming its transport fingerprint.
        case forwardedEnvelope
        /// The card mixes fleet and forwarded statements, so it can't be read
        /// here and nothing is signed or sent.
        case mixedModes
        /// The recording chose a duration no statement on the card offers,
        /// so the phone neither offers nor signs it.
        case durationNotOffered
        /// The recorded item names a request its statement doesn't, so the
        /// card can't be read and nothing can be signed.
        case requestNotOnCard
    }

    static let cases: [String: (Answer, Building)] = [
        "once-granted": (.granted, .sameEnvelope),
        "session-granted": (.granted, .sameEnvelope),
        "once-refused-signature": (.wholeReplyRefused("approval_invalid", "permanent"), .sameEnvelope),
        "session-refused-local-program": (.everyItemRefused("mode_unsupported"), .durationNotOffered),
        "hour-refused": (.everyItemRefused("mode_unsupported"), .durationNotOffered),
        "wrong_computer": (.everyItemRefused("wrong_computer"), .requestNotOnCard),
        "mode_changed": (.everyItemRefused("mode_changed"), .forwardedEnvelope),
        "mixed_mode": (.everyItemRefused("mixed_mode"), .mixedModes),
        "approval_key_unknown": (.everyItemRefused("approval_key_unknown"), .sameEnvelope),
        "pairing_revoked-no-generation": (.everyItemRefused("pairing_revoked"), .sameEnvelope),
        "pairing_revoked-re-paired": (.everyItemRefused("pairing_revoked"), .sameEnvelope),
        "pairing_revoked-removed": (.everyItemRefused("pairing_revoked"), .sameEnvelope),
    ]

    @Test func everyRecordedCaseIsReplayed() throws {
        let names = try F.array("approve-envelopes.json").compactMap { $0["case"] as? String }
        #expect(names.count == Self.cases.count)
        #expect(Set(names) == Set(Self.cases.keys))
    }

    @Test func grantedCases() async throws {
        for name in ["once-granted", "session-granted"] { try await replay(name) }
    }

    @Test func wholeReplyRefusal() async throws {
        try await replay("once-refused-signature")
    }

    /// `session` for a local program and `hour` in fleet mode: the vault
    /// refuses them `mode_unsupported`, and the phone never offers them.
    @Test func unsupportedDurations() async throws {
        for name in ["session-refused-local-program", "hour-refused"] { try await replay(name) }
    }

    /// The envelope-wide refusals, each refusing every item with one code.
    @Test func envelopeWideRefusals() async throws {
        for name in ["wrong_computer", "mode_changed", "mixed_mode", "approval_key_unknown",
                     "pairing_revoked-no-generation", "pairing_revoked-re-paired", "pairing_revoked-removed"] {
            try await replay(name)
        }
    }

    /// Every refusal code the fleet vault added reads as a code this build
    /// doesn't know: the generic refusal sentence naming only the code, and
    /// never asked again.
    @Test func newRefusalCodesUseTheGenericSentence() {
        for code in ["mode_unsupported", "wrong_computer", "mode_changed", "mixed_mode", "approval_key_unknown",
                     "pairing_revoked"] {
            let refusal = SecretRefusal(code: code)
            #expect(refusal.known == nil, "\(code)")
            #expect(!refusal.isRetryable, "\(code)")
            #expect(refusal.sentence == "The computer refused the request (\(code)).", "\(code)")
            #expect(SecretUseCard.resultLine(.refused(code: code, refusal: refusal), duration: .once)
                    == "Not allowed. The computer refused the request (\(code)).", "\(code)")
        }
    }

    private func replay(_ name: String) async throws {
        let (answer, building) = try #require(Self.cases[name], "\(name): no expectation")
        let sample = try F.approveCase(name)
        let statements = try #require(sample["statements_b64url"] as? [String], "\(name)").map { try F.bytes($0) }
        let parsed = try statements.map { try SecretUseStatement(bytes: $0) }
        let call = try F.object(sample["call"])
        #expect(call["method"] as? String == "secret.approve", "\(name)")
        let params = try F.object(call["params"])
        let reply = try F.object(call["reply"])
        let recordedEnvelope = try F.bytes(params["envelope_b64url"])
        let signature = try F.bytes(params["signature_b64url"])
        let fields = try F.object(try JSONSerialization.jsonObject(with: recordedEnvelope))
        let recordedFingerprint = try #require(fields["device_fingerprint"] as? String, "\(name)")
        let issuedAt = try #require(fields["issued_at_ms"] as? Int64, "\(name)")
        let duration = try #require((fields["duration"] as? String).flatMap(SecretModule.Duration.init(rawValue:)), "\(name)")
        let itemIDs = try #require(fields["items"] as? [[String: Any]], "\(name)").map { $0["request_id"] as? String }
        let issued = F.date(millis: issuedAt)
        let expiry = try #require(parsed.map(\.requestExpiresAtMillis).min(), "\(name)")

        /// The recorded envelope's fields, naming `fingerprint`.
        func envelope(naming fingerprint: String) throws -> Data {
            try SecretEnvelope(
                decision: .allow, duration: duration,
                grantExpiresAtMillis: SecretEnvelopeTimes.grantExpiry(
                    for: duration, issuedAtMillis: issuedAt, requestExpiresAtMillis: expiry),
                issuedAtMillis: issuedAt, deviceFingerprint: fingerprint,
                items: zip(itemIDs, statements).map { SecretEnvelope.Item(requestID: $0 ?? "", statementSHA256: F.sha256($1)) }
            ).canonicalBytes()
        }
        // The phone's envelope writer gives the recorded bytes for the
        // recorded fields, whether or not the phone would choose them.
        #expect(try envelope(naming: recordedFingerprint) == recordedEnvelope, "\(name): the envelope writer differs")

        // The card, as the vault filed it, on the vault's own computer, which
        // holds this phone's consent key. Both fingerprints the phone may sign
        // with come from its own keys, never from the recording: the consent
        // key's, and a transport fingerprint the recording doesn't use.
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        await vault.script(.secretApprove, .body(try F.text(reply)))
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        // Another key than the recording's, so only a fingerprint the phone
        // derives from its own consent key can match the expected envelope.
        #expect(consent.fingerprint != recordedFingerprint, "\(name): the test key is the recorded one")
        let maker = SoftwareApprovalKeyMaker()
        let approvalKey = try SecretSoftwareSigner(seed: maker.seed).publicKeyX963()
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker)
        let store = ElicitationStore(clients: [vault], now: { issued }, makeSecretSession: { client in
            SecretVaultSession(client: client, keyStore: keyStore,
                               deviceFingerprint: { SecretSessionFixture.phoneFingerprint },
                               clock: { issued }, pairedComputers: { [] })
        }, configConsent: consent.registry)
        let object = try F.recordObject(statements: statements, requestIDs: parsed.map(\.requestID),
                                        issuedAt: issuedAt, expiresAt: expiry)
        let record = try ElicitationRecord(wire: object)
        // Cingulate records a fleet allow with the envelope it carried.
        await vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(
            choice: "allow", object: object,
            signedEnvelope: building == .sameEnvelope ? try envelope(naming: consent.fingerprint) : nil)))
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        let model = store.secretUseModel(for: record)
        let offered = model.offeredDurations(items)
        if building == .mixedModes {
            #expect(Set(parsed.map(\.isFleet)) == [true, false], "\(name)")
            #expect(items.count == statements.count, "\(name)")
            #expect(items.allSatisfy { $0.readable == nil }, "\(name): a card mixing modes was read")
            #expect(offered.isEmpty, "\(name)")
        } else {
            #expect(items.allSatisfy { $0.readable?.vaultComputer == 0 }, "\(name): the card isn't readable")
            // Only what every statement offers, and nothing a fleet statement
            // can't: `once` and `session`, or only `once` for a local program.
            let expectedOffer = parsed[0].durations.filter { duration in parsed.allSatisfy { $0.durations.contains(duration) } }
            #expect(offered == expectedOffer, "\(name)")
        }
        for statement in parsed where statement.isFleet {
            let allowed: [SecretModule.Duration] = statement.localUse == nil ? [.once, .session] : [.once]
            #expect(statement.durations == allowed, "\(name): a fleet statement offers \(statement.durations)")
        }

        switch building {
        case .sameEnvelope:
            // A fleet card is answered through Cingulate alone, with the
            // envelope the vault was sent in the recording, naming this
            // phone's consent key. The vault's recorded reply never reaches
            // the phone: the vault reads the answer from the card instead.
            // Sending fleet approvals as `secret.approve` was the wrong path,
            // so the recorded call is now only the envelope's reference.
            #expect(parsed.allSatisfy { $0.isFleet }, "\(name)")
            #expect(offered.contains(duration), "\(name): \(duration) isn't offered")
            #expect(parsed.map(\.requestID) == itemIDs.compactMap { $0 }, "\(name)")
            model.chosenDuration = duration
            await model.allow(record, store: store, computer: "Study computer", now: issued)
            #expect(await vault.calls(.secretApprove).isEmpty, "\(name): a fleet approval went to the vault")
            #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty, "\(name)")
            let answers = await vault.calls(.consentAnswer)
            try #require(answers.count == 1, "\(name): \(answers.count) card answers sent")
            let sentEnvelope = try #require(answers[0].params["envelope_b64url"].flatMap(Base64URL.decode), "\(name)")
            #expect(sentEnvelope == (try envelope(naming: consent.fingerprint)), "\(name): the phone built a different envelope")
            let sentSignature = try #require(answers[0].params["signature_b64url"].flatMap(Base64URL.decode), "\(name)")
            #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: consent.publicKey),
                    "\(name): signed with the wrong key")
            #expect(answers[0].keys == ["choiceId", "clientFeatures", "elicitationId", "envelope_b64url", "signature_b64url"],
                    "\(name)")
            #expect(answers[0].clientFeatures == ConsentFixture.answerFeatures(CingulateClientFeatures.fleetSecretUseAnswer), "\(name)")
            #expect(consent.maker.signatures == 1 && maker.signatures == 0, "\(name): one device check, consent key")
            for id in parsed.map(\.requestID) { #expect(model.results[id] == .granted, "\(name)") }
            #expect(model.stage == .finished, "\(name)")
            #expect(store.localState(id: record.id) == .answeredHere, "\(name)")
        case .forwardedEnvelope:
            #expect(parsed.allSatisfy { !$0.isFleet }, "\(name)")
            #expect(offered.contains(duration), "\(name): \(duration) isn't offered")
            #expect(parsed.map(\.requestID) == itemIDs.compactMap { $0 }, "\(name)")
            model.chosenDuration = duration
            await model.allow(record, store: store, computer: "Study computer", now: issued)
            let sent = await vault.calls(.secretApprove)
            try #require(sent.count == 1, "\(name): \(sent.count) approvals sent")
            // A statement with no mode names the 32-hex transport fingerprint.
            let expected = try envelope(naming: SecretSessionFixture.phoneFingerprint)
            let sentEnvelope = try #require(sent[0].params["envelope_b64url"].flatMap(Base64URL.decode), "\(name)")
            #expect(sentEnvelope == expected, "\(name): the phone built a different envelope")
            let sentSignature = try #require(sent[0].params["signature_b64url"].flatMap(Base64URL.decode), "\(name)")
            #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: approvalKey),
                    "\(name): signed with the wrong key")
            // The phone also names the card it answers (`card_ref`), which
            // the recorded call left out.
            #expect(Set(sent[0].params.keys) == Set(params.keys).union(["card_ref"]), "\(name)")
            #expect(sent[0].params["card_ref"] == record.elicitationID, "\(name)")
            #expect(consent.maker.signatures == 0 && maker.signatures == 1, "\(name)")
            #expect(!(await vault.calls(.secretPhoneKeysRegister).isEmpty), "\(name)")
            switch answer {
            case .granted:
                for id in parsed.map(\.requestID) { #expect(model.results[id] == .granted, "\(name)") }
                #expect(model.stage == .finished, "\(name)")
            case let .everyItemRefused(code):
                for id in parsed.map(\.requestID) {
                    #expect(model.results[id] == .refused(code: code, refusal: SecretRefusal(code: code)), "\(name)")
                }
                #expect(model.stage == .noneGranted, "\(name)")
                #expect(model.notice == SecretUseCard.noneGrantedLine, "\(name)")
                // A card the vault refused offers no second Allow.
                await model.allow(record, store: store, computer: "Study computer", now: issued)
            case let .wholeReplyRefused(code, codeClass):
                #expect(model.results.isEmpty, "\(name)")
                #expect(model.stage == .choosing, "\(name)")
                #expect(model.notice == SecretUseCard.vaultRefusalLine(SecretRefusal(code: code, sentClass: codeClass)),
                        "\(name)")
            }
            // Nothing is sent again by itself after the vault answered.
            #expect(await vault.calls(.secretApprove).count == 1, "\(name): the approval was sent again")
            #expect(consent.maker.signatures + maker.signatures == 1, "\(name)")
        case .mixedModes:
            // Allow on the unreadable card asks for no device check and
            // sends nothing.
            model.chosenDuration = duration
            await model.allow(record, store: store, computer: "Study computer", now: issued)
            #expect(model.stage == .choosing && model.notice == nil, "\(name)")
            #expect(await vault.calls(.secretApprove).isEmpty, "\(name)")
            #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty, "\(name)")
            #expect(consent.maker.signatures == 0 && maker.signatures == 0, "\(name)")
        case .durationNotOffered:
            #expect(!offered.contains(duration), "\(name): \(duration) is offered")
            model.chosenDuration = duration
            #expect(model.duration(items) != duration, "\(name)")
            // Asked directly, the session refuses to sign it.
            let outcome = await store.secretSession(forComputer: 0).approveUse(
                items.compactMap(\.readable?.request), duration: duration, cardRef: record.elicitationID,
                cardComputerKey: nil)
            #expect(outcome == .notSent(.local(.envelopeNotUnderstood)), "\(name)")
            #expect(await vault.calls(.secretApprove).isEmpty, "\(name)")
            #expect(consent.maker.signatures == 0 && maker.signatures == 0, "\(name)")
        case .requestNotOnCard:
            #expect(parsed.map(\.requestID) != itemIDs.compactMap { $0 }, "\(name)")
            let recorded = try ElicitationRecord(wire: F.recordObject(
                statements: statements, requestIDs: itemIDs.compactMap { $0 }, issuedAt: issuedAt, expiresAt: expiry))
            #expect(SecretUseCard.items(recorded, members: store.secretVaultMembers).allSatisfy { $0.readable == nil },
                    "\(name): a card naming another request was read")
            #expect(await vault.calls(.secretApprove).isEmpty, "\(name)")
        }

        // The recorded reply, through the production `secret.approve` reader.
        let replayed = SecretFakeVault(computerID: "computer-a", memberID: F.vaultMemberID)
        await replayed.script(.secretApprove, .body(try F.text(reply)))
        do {
            let results = try await replayed.approveSecretUse(envelope: recordedEnvelope, signature: signature, cardRef: nil)
            #expect(results.map(\.requestID) == itemIDs.compactMap { $0 }, "\(name)")
            switch answer {
            case .granted:
                #expect(results.allSatisfy { $0.isGranted }, "\(name)")
            case let .everyItemRefused(code):
                #expect(results.allSatisfy { $0.outcome == .refused(code: code, refusal: SecretRefusal(code: code)) },
                        "\(name)")
            case .wholeReplyRefused:
                Issue.record("\(name): read as item results")
            }
        } catch {
            guard case let .wholeReplyRefused(code, codeClass) = answer else {
                Issue.record("\(name): \(error)")
                return
            }
            #expect(error.failure == .refused(SecretRefusal(code: code, sentClass: codeClass)), "\(name)")
            #expect(!error.failure.isRetryable, "\(name)")
        }
        #expect(await replayed.calls(.secretApprove).count == 1, "\(name)")
    }
}

/// A statement from a vault in forwarded mode carries no `mode` and still
/// builds the envelope it built before fleet mode existed, byte for byte,
/// signed with the approval key even while a consent key is registered.
@MainActor
struct SecretForwardedModeEnvelopeTests {
    @Test func forwardedModeStatementStillBuildsTodaysEnvelope() async throws {
        let fixture = SecretSessionFixture()
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer)
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        await vault.script(.secretApprove, .body(
            #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#))
        await vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
        let store = ElicitationStore(clients: [vault], now: { SecretSessionFixture.issuedAt },
                                     makeSecretSession: { _ in fixture.session(over: vault) },
                                     configConsent: consent.registry)
        let record = try SecretUseSamples.record("single-phone-get.json")
        let items = SecretUseCard.items(record, members: store.secretVaultMembers)
        let statement = try #require(items.first?.statement)
        #expect(!statement.isFleet)
        #expect(statement.askingMemberID == nil)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        #expect(model.offeredDurations(items) == statement.durations)
        model.chosenDuration = .hour
        await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        let sent = await vault.calls(.secretApprove)
        try #require(sent.count == 1)
        let golden = try SecretGolden.object(SecretGolden.approveRequest)
        #expect(sent[0].params["envelope_b64url"] == golden["envelope_b64url"])
        #expect(Set(sent[0].params.keys) == Set(golden.keys))
        let envelope = try #require(sent[0].params["envelope_b64url"].flatMap(Base64URL.decode))
        let signature = try #require(sent[0].params["signature_b64url"].flatMap(Base64URL.decode))
        let approvalKey = try SecretSoftwareSigner(seed: fixture.maker.seed).publicKeyX963()
        #expect(SecretSignature.isValid(signature, for: envelope, publicKey: approvalKey))
        #expect(fixture.maker.signatures == 1)
        #expect(consent.maker.signatures == 0)
        #expect(model.results[SecretUseSamples.firstID] == .granted)
        // The card is answered as it always was: the vault's envelope and the
        // usual answer features, with no signature of its own.
        let answers = await vault.calls(.consentAnswer)
        try #require(answers.count == 1)
        #expect(answers[0].keys == ["choiceId", "clientFeatures", "elicitationId", "envelope_b64url"])
        #expect(answers[0].params["envelope_b64url"] == golden["envelope_b64url"])
        #expect(answers[0].clientFeatures == CingulateClientFeatures.declared)
    }
}

/// What a fleet card does when this phone's consent key can't sign it, and
/// a card mixing modes, through the production card, card model and vault
/// session.
@MainActor
struct SecretFleetConsentKeyTests {
    fileprivate typealias F = SecretFleetReaderSamples

    /// Where this phone's consent key stands on the vault's computer.
    enum NoKey: CaseIterable {
        /// The computer holds no consent key for this phone, and registering
        /// one didn't land.
        case notRegistered
        /// A build that can't hold the key (`ConfigConsentBuild`), although
        /// the computer would report it.
        case simulatorBuild
        /// The computer's consent key status couldn't be read.
        case statusUnreadable
    }

    /// Without a consent key registered on the vault's computer, a fleet
    /// card shows as a card this phone can't answer: no duration, no Allow,
    /// no Decline. Allow signs nothing with either key and sends nothing,
    /// and the approval key is never registered with the vault in its place.
    @Test func aFleetCardWithNoConsentKeyOffersNoApproval() async throws {
        for setup in NoKey.allCases {
            let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
            let consent = try SecretFleetConsent(enabled: setup != .simulatorBuild)
            switch setup {
            case .notRegistered:
                await vault.always(.consentKeyStatus, .body(try consent.status(on: vault, "status_none")))
            case .simulatorBuild:
                await vault.always(.consentKeyStatus, .body(try consent.status(on: vault)))
            case .statusUnreadable:
                await vault.always(.consentKeyStatus, .errorFrame("consent_key_unavailable"))
            }
            await consent.registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: vault)
            try #require(consent.registry.registration(computerID: ConfigConsentKeyTests.computer) == nil, "\(setup)")
            let card = try FleetCard("once-granted", vault: vault, consent: consent)
            await vault.script(.secretApprove, .body(card.grantedReply))
            #expect(card.offeredControls().isEmpty, "\(setup): the card offers \(card.offeredControls())")
            let model = card.store.secretUseModel(for: card.record)
            await model.allow(card.record, store: card.store, computer: "Study computer", now: card.issued)
            #expect(model.stage == .choosing && model.notice == nil, "\(setup)")
            #expect(await vault.calls(.secretApprove).isEmpty, "\(setup): an approval was sent")
            #expect(await vault.calls(.consentAnswer).isEmpty, "\(setup): the card was answered")
            #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty, "\(setup): the approval key was registered")
            #expect(card.approvalMaker.signatures == 0 && card.approvalMaker.keysMade == 0, "\(setup)")
            #expect(consent.maker.signatures == 0, "\(setup)")
        }
    }

    /// The same card with the consent key registered offers Allow, its
    /// durations and Decline, so the empty offer above is the missing key's.
    @Test func aFleetCardWithTheConsentKeyOffersApproval() async throws {
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let card = try FleetCard("once-granted", vault: vault, consent: consent)
        let offered = card.offeredControls()
        #expect(offered.contains("Verify it’s you to approve"), "\(offered)")
        #expect(offered.contains("Decline"), "\(offered)")
        #expect(offered.contains(SecretUseCard.durationLabel(.session)), "\(offered)")
    }

    /// A statement set mixing fleet and forwarded modes is refused by the
    /// vault session itself, before any device check or call, so no caller
    /// can have it signed with either key.
    @Test func theSessionNeverSignsAMixOfModes() async throws {
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let card = try FleetCard("mixed_mode", vault: vault, consent: consent)
        #expect(Set(card.requests.map { try? SecretUseStatement(bytes: $0.statement).isFleet }) == [true, false])
        await vault.script(.secretApprove, .body(card.grantedReply))
        let outcome = await card.store.secretSession(forComputer: 0).approveUse(
            card.requests, duration: .once, cardRef: card.record.elicitationID, cardComputerKey: nil)
        #expect(outcome == .notSent(.local(.envelopeNotUnderstood)))
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty)
        #expect(card.approvalMaker.signatures == 0 && consent.maker.signatures == 0)
    }
}

/// One recorded `approve-envelopes.json` case's card, filed on `vault` and
/// loaded into a store whose consent registry is `consent`'s. The vault
/// session's approval key is a software key of its own, and its transport
/// fingerprint is one the recordings don't use.
@MainActor
struct FleetCard {
    let store: ElicitationStore
    let record: ElicitationRecord
    /// The card's requests, in card order.
    let requests: [SecretUseRequest]
    /// The approval key, which a forwarded-mode vault checks.
    let approvalMaker: SoftwareApprovalKeyMaker
    /// The recording's moment, which every clock here reads.
    let issued: Date
    /// A vault reply granting every request.
    let grantedReply: String

    init(_ name: String, vault: SecretFakeVault, consent: SecretFleetConsent) throws {
        typealias F = SecretFleetReaderSamples
        let sample = try F.approveCase(name)
        let statements = try #require(sample["statements_b64url"] as? [String]).map { try F.bytes($0) }
        let parsed = try statements.map { try SecretUseStatement(bytes: $0) }
        let params = try F.object(try F.object(sample["call"])["params"])
        let fields = try F.object(try JSONSerialization.jsonObject(with: F.bytes(params["envelope_b64url"])))
        let issuedAt = try #require(fields["issued_at_ms"] as? Int64)
        let expiry = try #require(parsed.map(\.requestExpiresAtMillis).min())
        let issued = F.date(millis: issuedAt)
        let approvalMaker = SoftwareApprovalKeyMaker()
        self.approvalMaker = approvalMaker
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: approvalMaker)
        store = ElicitationStore(clients: [vault], now: { issued }, makeSecretSession: { client in
            SecretVaultSession(client: client, keyStore: keyStore,
                               deviceFingerprint: { SecretSessionFixture.phoneFingerprint },
                               clock: { issued }, pairedComputers: { [] })
        }, configConsent: consent.registry)
        let object = try F.recordObject(statements: statements, requestIDs: parsed.map(\.requestID),
                                        issuedAt: issuedAt, expiresAt: expiry)
        record = try ElicitationRecord(wire: object)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        requests = zip(parsed, statements).map {
            SecretUseRequest(requestID: $0.requestID, statement: $1, expiresAtMillis: $0.requestExpiresAtMillis)
        }
        self.issued = issued
        grantedReply = try F.text(["results": parsed.map { ["request_id": $0.requestID, "outcome": "granted"] }])
    }

    /// The labels of the card's controls that answer it: Allow, Decline and
    /// each duration, as the card draws them now.
    func offeredControls() -> [String] {
        let view = SecretUseCardView(store: store, record: record, clock: { [issued] in issued })
        view.refreshContent()
        let durations = [SecretModule.Duration.once, .hour, .session, .permanent].map(SecretUseCard.durationLabel)
        func controls(_ root: UIView) -> [UIControl] {
            ((root as? UIControl).map { [$0] } ?? []) + root.subviews.flatMap(controls)
        }
        return controls(view).compactMap(\.accessibilityLabel).filter {
            $0 == "Verify it’s you to approve" || $0 == "Decline" || durations.contains($0)
        }
    }
}

/// Which key the vault session signs with, by the statements' mode: the
/// consent key only for fleet statements, only through
/// `signFleetApproval`, which sends nothing, and asked for only then. The
/// vault path (`approveUse`) never signs or sends fleet statements: a fleet
/// approval answers the card through Cingulate instead. Before, fleet
/// statements were signed and sent to the vault as `secret.approve`, which
/// was the wrong path.
@MainActor
struct SecretFleetSignerSessionTests {
    private typealias F = SecretFleetReaderSamples

    /// Counts how often the session asked for the consent key.
    actor Asks {
        private(set) var count = 0
        func add() { count += 1 }
    }

    private func fleetKey(_ consent: SecretFleetConsent, asks: Asks) -> @Sendable () async -> SecretFleetApprovalKey? {
        let key = SecretFleetApprovalKey(
            fingerprint: consent.fingerprint,
            signer: consent.maker.signer(keyData: consent.maker.seed, publicKey: consent.publicKey))
        return { await asks.add(); return key }
    }

    /// Fleet statements are signed with the key the session is handed,
    /// naming its fingerprint, once, and nothing is sent to the computer:
    /// no approval, no approval key registration.
    @Test func fleetStatementsAreSignedWithTheConsentKey() async throws {
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        let consent = try SecretFleetConsent()
        let card = try FleetCard("once-granted", vault: vault, consent: consent)
        let asks = Asks()
        let signing = await card.store.secretSession(forComputer: 0).signFleetApproval(
            card.requests, duration: .once, cardRef: card.record.elicitationID, key: fleetKey(consent, asks: asks))
        guard case let .signed(signed, _) = signing else { Issue.record("\(signing)"); return }
        let fields = try F.object(try JSONSerialization.jsonObject(with: signed.envelope))
        #expect(fields["device_fingerprint"] as? String == consent.fingerprint)
        #expect(consent.fingerprint.utf8.count == 64)
        #expect(SecretSignature.isValid(signed.signature, for: signed.envelope, publicKey: consent.publicKey))
        #expect(await asks.count == 1)
        #expect(consent.maker.signatures == 1 && card.approvalMaker.signatures == 0)
        #expect(await vault.calls.isEmpty, "the session called the computer")
    }

    /// With no consent key to be had, fleet statements are not signed at
    /// all, and never with the approval key.
    @Test func withNoConsentKeyFleetStatementsAreNotSigned() async throws {
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        let consent = try SecretFleetConsent()
        let card = try FleetCard("once-granted", vault: vault, consent: consent)
        let signing = await card.store.secretSession(forComputer: 0).signFleetApproval(
            card.requests, duration: .once, cardRef: card.record.elicitationID, key: { nil })
        guard case .notSigned(.cannotSign(.fingerprintUnavailable)) = signing else {
            Issue.record("\(signing)")
            return
        }
        #expect(await vault.calls.isEmpty)
        #expect(card.approvalMaker.signatures == 0 && consent.maker.signatures == 0)
    }

    /// The vault path refuses fleet statements before any device check or
    /// call, whatever keys the phone holds, so no caller can send a fleet
    /// approval to the vault as `secret.approve`.
    @Test func approveUseNeverSendsFleetStatementsToTheVault() async throws {
        let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
        let consent = try SecretFleetConsent()
        try await consent.register(on: vault)
        let card = try FleetCard("once-granted", vault: vault, consent: consent)
        await vault.script(.secretApprove, .body(card.grantedReply))
        let outcome = await card.store.secretSession(forComputer: 0).approveUse(
            card.requests, duration: .once, cardRef: card.record.elicitationID, cardComputerKey: nil)
        #expect(outcome == .notSent(.local(.envelopeNotUnderstood)))
        #expect(await vault.calls(.secretApprove).isEmpty)
        #expect(await vault.calls(.secretPhoneKeysRegister).isEmpty)
        #expect(card.approvalMaker.signatures == 0 && consent.maker.signatures == 0)
    }

    /// A statement with no mode is signed with the approval key under the
    /// transport fingerprint through the vault path, and the fleet path
    /// refuses it without asking for the consent key; a mix of modes is
    /// signed by neither.
    @Test func otherModesNeverAskForTheConsentKey() async throws {
        for name in ["mode_changed", "mixed_mode"] {
            let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
            let consent = try SecretFleetConsent()
            let card = try FleetCard(name, vault: vault, consent: consent)
            let session = card.store.secretSession(forComputer: 0)
            let asks = Asks()
            let signing = await session.signFleetApproval(
                card.requests, duration: .once, cardRef: card.record.elicitationID, key: fleetKey(consent, asks: asks))
            guard case .notSigned(.notSent(.local(.envelopeNotUnderstood))) = signing else {
                Issue.record("\(name): \(signing)")
                continue
            }
            #expect(await asks.count == 0, "\(name)")
            #expect(consent.maker.signatures == 0, "\(name)")
            await vault.script(.secretApprove, .body(card.grantedReply))
            let outcome = await session.approveUse(
                card.requests, duration: .once, cardRef: card.record.elicitationID, cardComputerKey: nil)
            #expect(consent.maker.signatures == 0, "\(name)")
            if name == "mixed_mode" {
                #expect(outcome == .notSent(.local(.envelopeNotUnderstood)), "\(name)")
                #expect(card.approvalMaker.signatures == 0, "\(name)")
                #expect(await vault.calls(.secretApprove).isEmpty, "\(name)")
            } else {
                guard case let .answered(envelope, _) = outcome else { Issue.record("\(name): \(outcome)"); continue }
                let fields = try F.object(try JSONSerialization.jsonObject(with: envelope))
                #expect(fields["device_fingerprint"] as? String == SecretSessionFixture.phoneFingerprint, "\(name)")
                #expect(card.approvalMaker.signatures == 1, "\(name)")
            }
        }
    }

    /// What the card offers follows the same rule: a fleet card only while
    /// the consent key is registered on the vault's computer, a card with no
    /// mode whatever the consent key's state.
    @Test func theStoreOffersApprovalByMode() async throws {
        for name in ["once-granted", "mode_changed"] {
            let vault = SecretFakeVault(computerID: ConfigConsentKeyTests.computer, memberID: F.vaultMemberID)
            let consent = try SecretFleetConsent()
            let card = try FleetCard(name, vault: vault, consent: consent)
            let items = SecretUseCard.items(card.record, members: card.store.secretVaultMembers)
            #expect(card.store.offersSecretApproval(items) == (name == "mode_changed"), "\(name)")
            #expect(await card.store.fleetApprovalKey(forComputer: 0) == nil, "\(name)")
            try await consent.register(on: vault)
            #expect(card.store.offersSecretApproval(items), "\(name)")
            let key = try #require(await card.store.fleetApprovalKey(forComputer: 0), "\(name)")
            #expect(key.fingerprint == consent.fingerprint, "\(name)")
            #expect(try key.signer.publicKeyX963() == consent.publicKey, "\(name)")
        }
    }
}

/// The removals that reach the phone, replayed through the production vault
/// session: `secret.revoke_grant`, with a fleet grant's 32-hex id once the
/// vault keeps its secrets in fleet mode, and the two-step `secret.delete`,
/// on each recorded vault.
struct SecretFleetRemovalTests {
    private typealias F = SecretFleetReaderSamples

    private static func steps(vault: String, call: String) throws -> [[String: Any]] {
        let vaults = try F.array("removals.json").filter { $0["vault"] as? String == vault }
        try #require(vaults.count == 1, "\(vault): not exactly one vault of that name")
        let calls = try #require(vaults[0]["calls"] as? [[String: Any]]).filter { $0["call"] as? String == call }
        try #require(calls.count == 1, "\(vault) \(call): not exactly one call of that name")
        return try #require(calls[0]["steps"] as? [[String: Any]])
    }

    static let vaults = ["forwarded-single-computer", "forwarded-not-home", "fleet-not-home"]

    @Test func everyRecordedVaultIsReplayed() throws {
        #expect(try F.array("removals.json").compactMap { $0["vault"] as? String } == Self.vaults)
    }

    @Test func phoneRevokes() async throws {
        for vaultName in Self.vaults {
            let steps = try Self.steps(vault: vaultName, call: "phone-revoke")
            try #require(steps.count == 1)
            let step = steps[0]
            #expect(step["method"] as? String == FedOperation.secretRevokeGrant.rawValue, "\(vaultName)")
            let params = try F.object(step["params"])
            let grantID = try #require(params["grant_id"] as? String, "\(vaultName)")
            let reply = try F.object(step["reply"])
            let fixture = SecretSessionFixture()
            await fixture.vault.script(.secretRevokeGrant, .body(try F.text(reply)))
            let session = fixture.session()
            do {
                let outcome = try await session.revoke(grantID: grantID)
                #expect(reply["outcome"] as? String == "revoked", "\(vaultName): read as \(outcome)")
                #expect(outcome == .revoked, "\(vaultName)")
            } catch {
                let refusal = try F.object(reply["error"])
                #expect(error == .refused(SecretRefusal(
                    code: try #require(refusal["code"] as? String), sentClass: refusal["class"] as? String,
                    remedyMemberID: refusal["remedy_member"] as? String)), "\(vaultName)")
                #expect(!error.isRetryable, "\(vaultName)")
            }
            let sent = await fixture.vault.calls(.secretRevokeGrant)
            #expect(sent.map(\.params) == [["grant_id": grantID]], "\(vaultName): the request differs")
            #expect(Set(params.keys) == ["grant_id"], "\(vaultName)")
        }
    }

    /// A fleet grant id is exactly 32 lowercase hex characters; anything
    /// near it is refused before it is sent. A fleet id naming grants on
    /// two computers is refused `invalid_params`, sent once like any other.
    @Test func fleetGrantIDShape() async throws {
        let step = try #require(try Self.steps(vault: "fleet-not-home", call: "phone-revoke").first)
        let fleetID = try #require(try F.object(step["params"])["grant_id"] as? String)
        #expect(fleetID.utf8.count == 32)
        #expect(SecretRules.isRevocableGrantID(fleetID))
        #expect(SecretRules.isRevocableGrantID("01HF7YAT000000000000000001"))
        for refused in [String(fleetID.dropLast()), fleetID + "0", fleetID.uppercased(), "g" + String(fleetID.dropFirst()), ""] {
            #expect(!SecretRules.isRevocableGrantID(refused), "\(refused) was accepted")
            let fixture = SecretSessionFixture()
            await #expect(throws: SecretCallFailure.local(.grantIDNotCanonicalULID)) {
                try await fixture.session().revoke(grantID: refused)
            }
            #expect(await fixture.vault.calls(.secretRevokeGrant).isEmpty)
        }
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretRevokeGrant, .errorFrame("invalid_params"))
        await #expect(throws: SecretCallFailure.refused(SecretRefusal(code: "invalid_params"))) {
            try await fixture.session().revoke(grantID: fleetID)
        }
        #expect(await fixture.vault.calls(.secretRevokeGrant).count == 1)
    }

    /// The phone's delete: the computer's statement, then the envelope signed
    /// with the phone's key, on each vault. A vault whose secrets live
    /// elsewhere refuses the first step, and nothing is signed.
    @Test func phoneDeletes() async throws {
        for vaultName in Self.vaults {
            let steps = try Self.steps(vault: vaultName, call: "phone-delete")
            let request = try F.object(steps[0]["params"])
            let name = try #require(request["name"] as? String)
            let first = try F.object(steps[0]["reply"])
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretDepositKeys, .body(
                #"{"member_id":"\#(F.vaultMemberID)","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#))
            await fixture.vault.script(.secretDelete, .body(try F.text(first)))
            if let refusal = first["error"] as? [String: Any] {
                #expect(steps.count == 1, "\(vaultName)")
                await #expect(throws: SecretCallFailure.refused(SecretRefusal(
                    code: try #require(refusal["code"] as? String), sentClass: refusal["class"] as? String,
                    remedyMemberID: refusal["remedy_member"] as? String)), "\(vaultName)") {
                    _ = try await fixture.session().proposeDelete(of: Self.entry(name: name, incarnation: "0"))
                }
                #expect(await fixture.vault.calls(.secretDelete).map(\.params) == [["name": name]], "\(vaultName)")
                #expect(fixture.maker.signatures == 0, "\(vaultName)")
                continue
            }
            try #require(steps.count == 2, "\(vaultName)")
            let statement = try SecretDeleteStatement(bytes: F.bytes(first["statement_b64url"]))
            let commit = try F.object(steps[1]["params"])
            let envelope = try F.bytes(commit["envelope_b64url"])
            let fields = try F.object(try JSONSerialization.jsonObject(with: envelope))
            let fingerprint = try #require(fields["device_fingerprint"] as? String)
            let issuedAt = try #require(fields["issued_at_ms"] as? Int64)
            await fixture.vault.script(.secretDelete, .body(try F.text(F.object(steps[1]["reply"]))))
            let session = SecretVaultSession(
                client: fixture.vault, keyStore: fixture.keyStore, deviceFingerprint: { fingerprint },
                clock: { F.date(millis: issuedAt) }, pairedComputers: { [] })
            let proposal = try await session.proposeDelete(
                of: Self.entry(name: name, incarnation: statement.secret.incarnation))
            #expect(await session.confirmDelete(proposal) == .deleted, "\(vaultName)")
            let sent = await fixture.vault.calls(.secretDelete)
            try #require(sent.count == 2, "\(vaultName)")
            #expect(sent[0].params == ["name": name], "\(vaultName)")
            #expect(Set(sent[1].params.keys) == Set(commit.keys), "\(vaultName)")
            #expect(sent[1].params["envelope_b64url"].flatMap(Base64URL.decode) == envelope,
                    "\(vaultName): the phone built a different delete envelope")
            #expect(fixture.maker.signatures == 1, "\(vaultName)")
        }
    }

    private static func entry(name: String, incarnation: String) -> SecretListEntry {
        SecretListEntry(name: name, kind: "agent_api_key", incarnation: incarnation, state: "active",
                        scope: .apiKey(host: "x.test", pathPrefix: nil, location: "authorization_bearer"), grants: [])
    }
}
