import AuthenticationServices
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum RecoveryPhoneSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/recovery-passkey-phone-v2", isDirectory: true)
    static let operation = FedOperation.recoveryPasskeySealPhone.rawValue
    static let fingerprint = String(repeating: "1", count: 32)

    static func bytes(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name + ".json")) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }
    static func body(_ name: String) throws -> Data { try FedManagementClient.decodeReply(body: bytes(name), method: operation) }
    static func statement() throws -> RecoveryPasskeyPhoneStatement { try .init(bytes: bytes("statement")) }
    static func vector(_ name: String) throws -> Data {
        let object = try object("transport-vector")
        return try recoveryHex(#require(object[name + "_hex"] as? String))
    }
    static func params() throws -> [String: String] {
        let request = try object("seal.request")
        #expect(request["method"] as? String == operation)
        return try #require(request["params"] as? [String: String])
    }
    static func request() throws -> RecoveryPasskeyPhoneSeal.Request {
        let params = try params()
        func field(_ key: String) throws -> Data { try #require(params[key].flatMap(Base64URL.decode)) }
        let payload = try RecoveryPasskeyPhoneSeal.Payload(credentialID: field("credential_id_b64url"),
            kemCiphertext: field("kem_ciphertext_b64url"), sealedPRF: field("sealed_prf_b64url"))
        return try .init(envelope: field("envelope_b64url"), signature: field("signature_b64url"), payload: payload)
    }
    static var cingulateDirectory: URL { directory.deletingLastPathComponent().appendingPathComponent("vault-recovery-passkey-served-v1") }

    static func servedBytes(_ name: String) throws -> Data {
        try Data(contentsOf: cingulateDirectory.appendingPathComponent(name + ".json"))
    }

    static func servedBody(_ name: String, method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: servedBytes(name), method: method.rawValue)
    }

    static func servedCard(_ name: String = "phone-get-reply") throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: servedBody(name, method: .consentGet)) as? [String: Any])
    }

    static func record(_ name: String = "phone-get-reply") throws -> ElicitationRecord { try ElicitationRecord(wire: servedCard(name)) }
}

@Suite
struct RecoveryPasskeyPhoneWireTests {
    private typealias F = RecoveryPhoneSamples

    @Test func statementReencodesCanonicalFilingAndBindsHash() throws {
        let filing = try F.object("card.filing")
        let body = try #require(filing["vault_recovery_passkey"] as? [String: String])
        let encoded = try #require(body["statement_b64url"])
        let statement = try RecoveryPasskeyPhoneStatement(base64URL: encoded)
        #expect(statement.bytes == (try F.bytes("statement")))
        #expect(statement.canonicalBytes() == (try F.bytes("statement")))
        #expect(statement.hash == (try F.vector("hkdf_salt")))
    }

    @Test func rejectsNonCanonicalAndMalformedStatements() throws {
        let sample = try F.bytes("statement")
        let object = try F.object("statement")
        let reordered = Data(("{\"v\":\"ck-vault-recovery-passkey-statement/v1\"," + String(decoding: sample.dropFirst(), as: UTF8.self)).utf8)
        for bytes in [Data([32]) + sample, sample + Data([10]), reordered, Data(repeating: 32, count: 4_097)] {
            #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement) { try RecoveryPasskeyPhoneStatement(bytes: bytes) }
        }
        for key in object.keys {
            var missing = object
            missing[key] = nil
            let bytes = try #require(SecretCanonicalJSON.encode(missing))
            #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement, "missing \(key)") {
                try RecoveryPasskeyPhoneStatement(bytes: bytes)
            }
        }
        let bad: [String: Any] = ["v": "future", "request_id": "00112233445566778899AABBCCDDEEFF",
            "computer": "fed-phone:9a2db2e23f1504cd056606553ac049c5", "recovery_key_id": "", "kem": "ML-KEM-1024",
            "rp_id": "wrong.example", "prf_input_b64url": String(repeating: "A", count: 42) + "B",
            "kem_public_b64url": "AA", "issued_at_ms": false, "expires_at_ms": 1_800_000_599_999, "unknown": true]
        for (key, value) in bad {
            var changed = object
            changed[key] = value
            let bytes = try #require(SecretCanonicalJSON.encode(changed))
            #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement, "bad \(key)") {
                try RecoveryPasskeyPhoneStatement(bytes: bytes)
            }
        }
        let float = String(decoding: sample, as: UTF8.self).replacingOccurrences(of: "1800000000000", with: "1800000000000.0")
        #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement) { try RecoveryPasskeyPhoneStatement(bytes: Data(float.utf8)) }
        #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement) {
            try RecoveryPasskeyPhoneStatement(base64URL: Base64URL.encode(sample) + "=")
        }
    }

    @Test func canonicalJSONWithAVisuallyEquivalentButDifferentLiteralIsRejected() throws {
        var object = try F.object("statement")
        let substituted = "ML-\u{212A}EM-768"
        #expect(substituted == "ML-KEM-768", "Swift compares canonically equivalent strings as equal")
        object["kem"] = substituted
        let bytes = try #require(SecretCanonicalJSON.encode(object))
        #expect(throws: RecoveryPasskeyPhoneStatement.Invalid.statement) {
            try RecoveryPasskeyPhoneStatement(bytes: bytes)
        }
    }

    @Test func passkeySaltBindsTheExactDomainSeparatorsAndComputer() throws {
        let statement = try F.statement()
        let expected = try F.vector("evaluated_prf_input")
        #expect(expected == (try recoveryHex("1f43d119092a58ad87db32e6106425471cfd6f14384313abeee09b706a5eda5d")))
        #expect(statement.passkeySalt == expected)
        var object = try F.object("statement")
        object["computer"] = "fed-computer:" + String(repeating: "0", count: 32)
        let other = try RecoveryPasskeyPhoneStatement(bytes: #require(SecretCanonicalJSON.encode(object)))
        #expect(other.passkeySalt != expected)
    }

    @Test func recordedTransportKeyAADAndSeal() throws {
        let statement = try F.statement()
        let shared = try SymmetricKey(data: F.vector("shared_secret"))
        let prf = try SymmetricKey(data: F.vector("prf_output"))
        let credentialID = try F.vector("credential_id")
        let nonce = try F.vector("nonce")
        #expect(RecoveryPasskeyPhoneSeal.transportKey(sharedSecret: shared, statementHash: statement.hash)
                == (try SymmetricKey(data: F.vector("transport_key"))))
        #expect(RecoveryPasskeyPhoneSeal.associatedData(statementHash: statement.hash, credentialID: credentialID)
                == (try F.vector("aad")))
        let sealed = try RecoveryPasskeyPhoneSeal.seal(prf, sharedSecret: shared, statementHash: statement.hash,
                                                      credentialID: credentialID, nonce: nonce)
        #expect(sealed == (try nonce + F.vector("sealed_prf")))
        #expect(sealed == (try F.request().payload.sealedPRF))
    }

    @Test func kemImportsProducerSeedAndDecapsulatesBothCiphertexts() throws {
        let statement = try F.statement()
        let imported = try MLKEM768.PublicKey(rawRepresentation: statement.kemPublicKey)
        let key = try MLKEM768.PrivateKey(seedRepresentation: F.vector("seed"), publicKey: imported)
        #expect(key.publicKey.rawRepresentation == (try F.vector("encapsulation_key")))
        #expect(try key.decapsulate(F.vector("ciphertext")) == SymmetricKey(data: F.vector("shared_secret")))
        let id = try F.vector("credential_id")
        let payload = try RecoveryPasskeyPhoneSeal.payload(statement: statement, credentialID: id,
            prfOutput: SymmetricKey(data: F.vector("prf_output")))
        let shared = try key.decapsulate(payload.kemCiphertext)
        let transport = RecoveryPasskeyPhoneSeal.transportKey(sharedSecret: shared, statementHash: statement.hash)
        #expect(try XChaCha20Poly1305.open(Data(payload.sealedPRF.dropFirst(24)), key: transport,
            nonce: payload.sealedPRF.prefix(24), authenticating: F.vector("aad")) == F.vector("prf_output"))
    }

    @Test func envelopePayloadHashSignatureAndRequestMatchProducer() async throws {
        let statement = try F.statement()
        let recorded = try F.request()
        let expected = try F.object("envelope")
        let bytes = try F.bytes("envelope")
        let signer = try SecretSoftwareSigner(seed: Data(repeating: 7, count: 32))
        let time = try #require(expected["issued_at_ms"] as? Int64)
        let signed = try await RecoveryPasskeyPhoneSeal.sign(statement: statement, payload: recorded.payload,
            fingerprint: F.fingerprint, issuedAtMillis: time, signer: signer, reason: "Test signature")
        let publicKey = try signer.publicKeyX963()
        #expect(signed.envelope == bytes)
        #expect(recorded.envelope == bytes)
        #expect(Hex.lowercase(recorded.payload.hash) == expected["payload_sha256"] as? String)
        #expect(SecretSignature.isValid(signed.signature, for: bytes, publicKey: publicKey))
        #expect(SecretSignature.isValid(recorded.signature, for: bytes, publicKey: publicKey))
        #expect(recorded.params == (try F.params()))
        #expect(FedOperation.recoveryPasskeySealPhone.isMutation)
        #expect(FedManagementClient.moduleSource(for: F.operation).moduleID == "claustrum")
    }

    @Test func classifiesEveryProducerRefusalAndRouteErrorByCode() throws {
        let statement = try F.statement()
        let credentialID = try F.vector("credential_id")
        let codes: [String: RecoveryPasskeySealCode] = [
            "not_found": .notFound, "phone_not_attested": .phoneNotAttested, "invalid_params": .invalidParams,
            "pairing_unavailable": .pairingUnavailable, "phone_not_registered": .phoneNotRegistered,
            "secret_home_elsewhere": .secretHomeElsewhere, "remote_setup_incomplete": .remoteSetupIncomplete,
            "remote_setup_incomplete.with_remedy": .remoteSetupIncomplete, "approval_invalid": .approvalInvalid,
            "request_unknown": .requestUnknown, "request_in_progress": .requestInProgress,
            "transport_invalid": .transportInvalid, "recovery_change_unfinished": .recoveryChangeUnfinished,
            "no_recovery_key": .noRecoveryKey, "recovery_key_changed": .recoveryKeyChanged,
            "recovery_key_unreadable": .recoveryKeyUnreadable, "store_error": .storeError,
        ]
        let files = try FileManager.default.contentsOfDirectory(atPath: F.directory.path)
        let excluded: Set<String> = ["seal.request.json", "seal.success.json", "seal.audit.json"]
        #expect(Set(files.filter { $0.hasPrefix("seal.") && !excluded.contains($0) }) == Set(codes.keys.map { "seal.\($0).json" }))
        for (name, code) in codes {
            let reply: RecoveryPasskeySealReply
            do {
                reply = try .init(body: F.body("seal.\(name)"), statement: statement, credentialID: credentialID)
                #expect(code != .invalidParams)
            } catch {
                reply = .init(error: error)
                #expect(code == .invalidParams)
            }
            guard case .refused(let refusal) = reply else { Issue.record("Didn't classify \(name)"); continue }
            #expect(refusal.known == code)
        }
        #expect(RecoveryPasskeySealRefusal(code: "Unexpected prose in the code").known == nil)
    }

    @Test func savedReplyValidatesFileAndRejectsTraversalInName() throws {
        let statement = try F.statement()
        let id = try F.vector("credential_id")
        let body = try F.body("seal.success")
        guard case .file(let saved) = RecoveryPasskeySealReply(body: body, statement: statement, credentialID: id) else {
            Issue.record("Didn't decode the recorded file"); return
        }
        #expect(saved.name == "cortexkit-recovery-98eb7541-a03e290b.ckrec")
        let file = try RecoveryPasskeyFile(saved.bytes)
        #expect(file.credentialID == id)
        #expect(file.prfInput == (try F.vector("evaluated_prf_input")))
        try saved.verify(prfOutput: SymmetricKey(data: F.vector("prf_output")))
        var object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        object["file_name"] = "../../private.ckrec"
        let renamed = try #require(RecoveryPasskeyExport(reply: object, statement: statement, credentialID: id))
        #expect(renamed.bytes == saved.bytes)
        #expect(renamed.name.range(of: #"\Acortexkit-recovery-[0-9a-f]{8}-[0-9a-f]{8}\.ckrec\z"#, options: .regularExpression) != nil)
        #expect(RecoveryPasskeyExport(reply: object, statement: statement, credentialID: id + Data([1])) == nil)
    }

    @Test func lostReplyAndInProgressResendTheSameFiveParams() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let client = try SealClient([.lost, .body(F.body("seal.request_in_progress")), .body(F.body("seal.success"))])
        let reply = try await RecoveryPasskeySealReply.send(request, statement: statement, to: client, sleep: { await client.sleep($0) })
        guard case .file = reply else { Issue.record("Expected the saved file"); return }
        let expected = try F.params()
        #expect(await client.params == Array(repeating: expected, count: 3))
        #expect(await client.delays == [.seconds(1), .seconds(2)])
    }

    @Test func recoveredTrackedReplyNeedsNoResend() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let client = try SealClient([.lostTracked(F.body("seal.success"))])
        let reply = try await RecoveryPasskeySealReply.send(request, statement: statement, to: client, sleep: { await client.sleep($0) })
        guard case .file = reply else { Issue.record("Expected the recorded reply"); return }
        #expect(await client.params.count == 1)
        #expect(await client.reconciliations == 1)
        #expect(await client.delays.isEmpty)
    }

    @Test func malformedSuccessesAreNeverResent() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let original = try F.body("seal.success")
        let object = try #require(JSONSerialization.jsonObject(with: original) as? [String: String])
        let file = try #require(object["file_b64url"].flatMap(Base64URL.decode))
        let parsed = try RecoveryPasskeyFile(file)
        let prfOffset = parsed.associatedData.count - parsed.recoveryKeyID.count - parsed.prfInput.count
        let offsets = [prfOffset - parsed.credentialID.count, prfOffset, prfOffset + parsed.prfInput.count]
        var replies: [SealClient.Reply] = [.body(Data("not JSON".utf8)), .outer(Data("not a route result".utf8)),
                                           .lostTracked(Data(#"{"file_name":"no file"}"#.utf8))]
        for offset in offsets {
            var changed = file
            changed[offset] ^= 1
            var result = object
            result["file_b64url"] = Base64URL.encode(changed)
            replies.append(.body(try JSONSerialization.data(withJSONObject: result)))
        }
        for first in replies {
            let client = SealClient([first, .body(original)])
            let reply = try await RecoveryPasskeySealReply.send(request, statement: statement, to: client,
                                                               sleep: { await client.sleep($0) })
            #expect(reply == .malformedReply)
            #expect(await client.params.count == 1)
            #expect(await client.delays.isEmpty)
        }
    }

    @Test func onlyTheFirstAttemptCanProveTheSealWasNotSent() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let neverSent = SealClient([.notSent, .lost])
        let first = try await RecoveryPasskeySealReply.send(request, statement: statement, to: neverSent,
                                                           sleep: { await neverSent.sleep($0) })
        #expect(first == .notSent)
        #expect(await neverSent.params.count == 1)
        let fenced = SealClient([.lost] + Array(repeating: .notSent, count: 4))
        let ambiguous = try await RecoveryPasskeySealReply.send(request, statement: statement, to: fenced,
                                                               sleep: { await fenced.sleep($0) })
        #expect(ambiguous == .ambiguous)
        #expect(await fenced.params.count == 5)
    }

    @Test func freshnessFenceAppliesToEveryUnclaimedRetryButNotToAClaimedReplay() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let issued = UInt64(statement.issuedAtMillis)
        let interrupted = RecoveryPasskeyReplayFence(statement: statement, now: issued)
        let lost = try SealClient([.lost, .body(F.body("seal.success"))])
        let withheld = try await RecoveryPasskeySealReply.send(request, statement: statement, to: lost,
            replayDispatchAllowed: { interrupted.allowsReplay(claimSeen: $0) }, sleep: { _ in interrupted.invalidateCurrent() })
        #expect(withheld == .ambiguous)
        #expect(await lost.params.count == 1)

        let changed = RecoveryPasskeyReplayFence(statement: statement, now: issued)
        let claimed = try SealClient([.body(F.body("seal.request_in_progress")), .body(F.body("seal.success"))])
        let saved = try await RecoveryPasskeySealReply.send(request, statement: statement, to: claimed,
            replayDispatchAllowed: { changed.allowsReplay(claimSeen: $0) }, sleep: { _ in changed.invalidateCurrent() })
        guard case .file = saved else { Issue.record("Expected the previously claimed file"); return }
        #expect(await claimed.params.count == 2)
    }

    @Test func identicalRecoveryIsAllowedAfterExpiryButNotAfterRetention() throws {
        let statement = try F.statement()
        let expiry = UInt64(statement.expiresAtMillis)
        let afterExpiry = RecoveryPasskeyReplayFence(statement: statement, now: expiry)
        afterExpiry.invalidateCurrent()
        #expect(afterExpiry.allowsReplay(claimSeen: false))
        let ended = RecoveryPasskeyReplayFence(statement: statement, now: expiry + 600_000)
        #expect(!ended.allowsReplay(claimSeen: true))
    }

    @Test func aLaterAdmissionRefusalDoesNotSettleAPreviouslyLostReply() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let admission = try F.body("seal.phone_not_registered")
        let first = SealClient([.body(admission)])
        let definitive = try await RecoveryPasskeySealReply.send(request, statement: statement, to: first, sleep: { _ in })
        #expect(definitive == .refused(.init(code: "phone_not_registered")))
        let lost = SealClient([.lost, .body(admission)])
        let uncertain = try await RecoveryPasskeySealReply.send(request, statement: statement, to: lost, sleep: { _ in })
        #expect(uncertain == .ambiguous)
        #expect(await lost.params.count == 2)
    }

    @Test func ambiguousResendsAreBoundedAndDefiniteRefusalIsNotRetried() async throws {
        let statement = try F.statement()
        let request = try F.request()
        let lost = SealClient(Array(repeating: .lost, count: 7))
        let exhausted = try await RecoveryPasskeySealReply.send(request, statement: statement, to: lost, sleep: { await lost.sleep($0) })
        #expect(exhausted == .ambiguous)
        #expect(await lost.params.count == 5)
        #expect(await lost.delays == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        let refused = try SealClient([.body(F.body("seal.store_error")), .body(F.body("seal.success"))])
        let failure = try await RecoveryPasskeySealReply.send(request, statement: statement, to: refused, sleep: { await refused.sleep($0) })
        #expect(failure == .refused(.init(code: "store_error")))
        #expect(await refused.params.count == 1)
        #expect(await refused.delays.isEmpty)
    }

    @MainActor @Test func systemRequestsRequireVerificationAndUseFreshRegistrationIDs() throws {
        let auth = SystemRecoveryPasskeyPhoneAuthorizer()
        let statement = try F.statement()
        let credentialID = try F.vector("credential_id")
        let existing = try auth.assertion(input: statement.passkeySalt, credentialID: nil)
        let created = try auth.assertion(input: statement.passkeySalt, credentialID: credentialID)
        let registration = try auth.registration(input: statement.passkeySalt, recoveryKeyID: statement.recoveryKeyID)
        let next = try auth.registration(input: statement.passkeySalt, recoveryKeyID: statement.recoveryKeyID)
        #expect(existing.allowedCredentials.isEmpty)
        #expect(created.allowedCredentials.map(\.credentialID) == [credentialID])
        #expect(existing.userVerificationPreference == .required)
        #expect(registration.userVerificationPreference == .required)
        #expect(registration.prf?.inputValues?.saltInput1 == statement.passkeySalt)
        #expect(created.prf?.inputValues?.saltInput1 == statement.passkeySalt)
        #expect(registration.name == "CortexKit recovery \(statement.recoveryKeyID.prefix(8))")
        #expect(registration.name == "CortexKit recovery 98eb7541")
        #expect(registration.userID.count == 32)
        #expect(registration.userID != next.userID)
        #expect(registration.challenge != next.challenge)
    }

    @MainActor @Test func aChangedCardCannotOpenRegistrationAfterTheInitialAssertion() async throws {
        enum Changed: Error { case card }
        let statement = try F.statement()
        var assertions = 0
        var registrations = 0
        let authorizer = SystemRecoveryPasskeyPhoneAuthorizer { request, _, options in
            if request is ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest { registrations += 1 }
            if let assertion = request as? ASAuthorizationPlatformPublicKeyCredentialAssertionRequest {
                assertions += 1
                #expect(options == .preferImmediatelyAvailableCredentials)
                #expect(assertion.prf?.inputValues?.saltInput1 == statement.passkeySalt)
            }
            throw CancellationError()
        }
        let window = UIWindow()
        await #expect(throws: Changed.card) {
            try await authorizer.authorize(statement, anchor: window, beforeRegistration: { throw Changed.card })
        }
        #expect(assertions == 1)
        #expect(registrations == 0)
    }
}

private actor SealClient: ManagementClient {
    enum Reply { case lost, lostTracked(Data), body(Data), outer(Data), notSent }
    private var replies: [Reply]
    private var recorded: Data?
    private(set) var params: [[String: String]] = []
    private(set) var reconciliations = 0
    private(set) var delays: [Duration] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        Issue.record("Vault seals require a tracked mutation")
        throw FedFailure.indeterminateMutation
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.recoveryPasskeySealPhone.rawValue)
        self.params.append(try #require(params as? [String: String]))
        guard !replies.isEmpty else { throw FedFailure.indeterminateMutation }
        switch replies.removeFirst() {
        case .body(let body): return ManagementTrackedReply(body: body, effect: nil)
        case .outer(let body):
            do { return try ManagementTrackedReply(body: FedManagementClient.decodeReply(body: body, method: method), effect: "received") }
            catch { throw ManagementTrackedCallError(effect: "received", underlying: error) }
        case .notSent:
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        case .lostTracked(let body):
            recorded = body
            throw ManagementTrackedCallError(effect: "recorded", underlying: FedFailure.indeterminateMutation)
        case .lost: throw FedFailure.indeterminateMutation
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(effect == "recorded")
        #expect(method == FedOperation.recoveryPasskeySealPhone.rawValue)
        reconciliations += 1
        return try #require(recorded)
    }

    func sleep(_ delay: Duration) { delays.append(delay) }
}
