import CryptoKit
import Foundation
import os
import SignedKit
import SubcChatAskSupport
import SubcFed
import UIKit

/// Thin client for the CortexKit account login (account.cortexkit.io) and
/// device enrollment (rdv.cortexkit.io) HTTP APIs.
///
/// Request and response field names have to match the rendezvous service's wire
/// format exactly, so the types here are shaped by that contract rather than by
/// what is convenient to read. Building the enrollment proofs themselves lives
/// in EnrollmentCrypto, whose tests check it against known answers produced by
/// the server's own implementation.
struct AccountClient: Sendable {
    var accountBaseURL = URL(string: "https://account.cortexkit.io")!
    var rendezvousBaseURL = RendezvousService.baseURL
    var session: URLSession = .shared
    var deletionGate = AccountDeletionGate.live
    var installedDeviceBearer: @Sendable () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() }
    var pinnedAccountID: @Sendable () -> String = { [stores = AppStores.current] in
        FedSettings.load(preferences: stores.sharedPreferences).accountULID
    }
    var existingDeviceKey: @Sendable () async throws -> Data? = { [keychain = AppStores.current.keychain] in
        try await keychain.phoneKeys().existingNoisePublicKey()
    }
    var preferences: SharedPreferences = .current
    /// Where enrollment reads this phone's X25519 and Ed25519 keys. Nil, the
    /// default, reads the Keychain through `DeviceKeys`, which creates the
    /// Ed25519 key on first use. Tests set an in-memory store so a recorded
    /// reply can name the keys the request was made with.
    var deviceKeyStore: (any FedPrivateKeyStore)?
    /// Learns when a service says that this version of the app is too old.
    var appTooOld: AppTooOld = .shared
    /// The keychain of the stores this client was made with. A sign-in takes
    /// several requests and the person's time, and has to end where it began,
    /// so neither this nor the lookups above ask which stores are in use when
    /// they run.
    var keychain = AppStores.current.keychain
    /// Shows that the signing key of an account comes from CortexKit. Nil, the default, asks CortexKit's own list; tests bring theirs.
    var keyProof: AccountKeyProof?
    var accountKeys: AccountKeyProof { keyProof ?? .live(session, preferences: preferences) }
    var removalOfferStores = AppStores.current
    /// The verified account named by the saved enrollment this client is polling.
    var enrollmentStatusAccount: String?

    // MARK: Login (native email code)

    enum LoginIntent: String { case accountDelete = "account_delete" }

    struct LoginStart: Decodable {
        let loginHandle: String
        let status: String
        let expiresIn: Int?
    }

    struct LoginResult: Decodable {
        let status: String
        let accountJwt: String?
        /// Proof that this sign-in just happened, issued beside the account
        /// token. An account that requires approval for new devices refuses
        /// an enrollment challenge without it (`403 signin_context_required`).
        /// Short-lived and bound to this account token, so it is held in
        /// memory with the token and never stored.
        let signinContext: String?
        let attestation: String?
        let accountIDClaim: JSONValue?

        private enum CodingKeys: String, CodingKey {
            case status, accountJwt, signinContext, attestation, accountId
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            status = try values.decode(String.self, forKey: .status)
            accountJwt = try values.decodeIfPresent(String.self, forKey: .accountJwt)
            signinContext = try values.decodeIfPresent(String.self, forKey: .signinContext)
            attestation = try values.decodeIfPresent(String.self, forKey: .attestation)
            if values.contains(.accountId) {
                accountIDClaim = (try? values.decode(String.self, forKey: .accountId)).map(JSONValue.string) ?? .null
            } else {
                accountIDClaim = nil
            }
        }
    }

    /// A completed account-service sign-in. Deletion and device sign-in
    /// consume different proofs from this reply.
    struct VerifiedLogin: Sendable {
        let accountJWT: String
        let signinContext: String?
        let attestation: String?
        var generation: UUID? = nil
        var accountIDClaim: JSONValue? = nil
        var containsAttestation = false

        func ordinaryAccountID() throws -> String {
            guard let signinContext, !signinContext.isEmpty, attestation == nil, !containsAttestation else {
                throw EnrollmentError.accountUnverifiable
            }
            let account = try AccountClient.canonicalAccountID(fromJWT: accountJWT)
            if let accountIDClaim {
                guard case let .string(claim) = accountIDClaim, CrockfordULID.isCanonical(claim), claim == account else {
                    throw EnrollmentError.accountUnverifiable
                }
            }
            return account
        }
    }

    func startEmailLogin(email: String, intent: LoginIntent? = nil) async throws -> LoginStart {
        var body = ["email": email]
        if let intent { body["intent"] = intent.rawValue }
        return try await post(
            accountBaseURL.appendingPathComponent("v1/login/email/start"),
            body: body, blocksRedirects: true)
    }

    func verifyEmailLogin(loginHandle: String, code: String) async throws -> VerifiedLogin {
        let (reply, generation) = try await emailVerificationReply(loginHandle: loginHandle, code: code)
        return try reply.verified(generation: generation)
    }

    func emailVerificationReply(loginHandle: String, code: String,
                                secondAccount: Bool = false) async throws -> (PhoneLoginReply, UUID) {
        let generation = try deletionGate.activeGeneration()
        let data = try await send(
            accountBaseURL.appendingPathComponent("v1/login/verify"),
            encodableBody: LoginVerification(loginHandle: loginHandle, code: code, secondAccount: wish(secondAccount)),
            generation: generation, blocksRedirects: true)
        return (try Self.decodeSnakeCase(data), generation)
    }

    func requestAccountDeletion(authorization: VerifiedLogin) async throws -> AccountDeletionRequestReply {
        let generation = try authorization.generation ?? deletionGate.activeGeneration()
        try deletionGate.check(generation)
        let accountID = try Self.accountID(fromJWT: authorization.accountJWT)
        guard deletionGate.allowsCredential(accountID: accountID) else { throw FedFailure.accountDeleted }
        guard let proof = authorization.attestation, !proof.isEmpty else {
            throw AccountDeletionRequestReply.Refusal(status: 403, code: "step_up_required")
        }
        let data: Data
        do {
            data = try await send(accountBaseURL.appendingPathComponent("v1/account/deletion"), body: [:],
                                  bearer: authorization.accountJWT, stepUp: proof, generation: generation)
        } catch let EnrollmentError.refused(code, _, status?) {
            throw AccountDeletionRequestReply.Refusal(status: status, code: code)
        }
        try deletionGate.check(generation)
        let reply = try AccountDeletionRequestReply(data)
        guard reply.deletion.account == accountID else {
            throw AccountDeletionRequestReply.Refusal(status: 200, code: "account_mismatch")
        }
        if reply.status == .erasing, pinnedAccountID() == accountID {
            deletionGate.reportDeleted(accountID: accountID, generation: generation)
        }
        return reply
    }

    // MARK: Enrollment

    enum IdentityRequirement {
        case required(String)
        case anyCanonical
        #if DEBUG
        case legacyOpaque
        #endif
    }

    struct EnrollmentIdentityBaseline: Equatable {
        let deletionGeneration: UUID
        let rawPin: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.deletionGeneration == rhs.deletionGeneration && lhs.rawPin.utf8.elementsEqual(rhs.rawPin.utf8)
        }

        func requirement(expectedAccount: String?) throws -> IdentityRequirement {
            guard rawPin.isEmpty || CrockfordULID.isCanonical(rawPin) else {
                throw EnrollmentError.accountPinMalformed
            }
            if let expectedAccount {
                guard CrockfordULID.isCanonical(expectedAccount) else { throw EnrollmentError.accountUnverifiable }
                if !rawPin.isEmpty, rawPin != expectedAccount {
                    throw EnrollmentError.accountMismatch(recorded: rawPin, signingIn: expectedAccount)
                }
                return .required(expectedAccount)
            }
            return rawPin.isEmpty ? .anyCanonical : .required(rawPin)
        }
    }

    func enrollmentIdentityBaseline(protectedDataAvailable: Bool) throws -> EnrollmentIdentityBaseline {
        guard protectedDataAvailable else { throw EnrollmentError.accountSettingsUnreadable }
        return EnrollmentIdentityBaseline(deletionGeneration: try deletionGate.activeGeneration(),
            rawPin: try FedSettings.loadForEnrollment(preferences: preferences).accountULID)
    }

    func checkEnrollmentIdentity(_ baseline: EnrollmentIdentityBaseline, protectedDataAvailable: Bool) throws {
        guard try enrollmentIdentityBaseline(protectedDataAvailable: protectedDataAvailable) == baseline else {
            throw EnrollmentError.accountChanged
        }
    }

    struct EnrollChallenge: Decodable {
        let challengeId: String
        let nonce: String
        let serverEphX25519Pubkey: String
        /// Decimal string on the wire (not a JSON number).
        let expiresAtMs: String?
    }

    /// Recovery-envelope decode of the enroll reply: every field is optional
    /// and the registry snapshot is a raw JSON value, so this decode can only
    /// fail on non-JSON — an auxiliary shape drift can never take the
    /// committed device_token down with it. The token was the durable outcome
    /// the moment the server returned success; treat everything else as
    /// separately validated material.
    struct EnrollmentOutcome: Decodable {
        let deviceToken: String?
        /// Decimal string on the wire (not a JSON number).
        let tokenExpiresAtMs: String?
        let accountSigningKey: JSONValue?
        let registrySnapshot: JSONValue?
    }

    /// How enrollment finished: fully clean, or with the credential secured
    /// but the registry snapshot failing validation (no registry-derived
    /// action is allowed until /v1/device/record recovers a valid one).
    enum EnrollmentCompletion {
        case enrolled(EnrollmentOutcome)
        case enrolledNeedsSnapshotSync(EnrollmentOutcome, reason: String)
    }

    /// What an enroll call came back with.
    enum EnrollResult {
        /// The account enrolled this phone at once and sent its device token:
        /// today's reply, and the reply for an account's first device when
        /// the account requires approval.
        case completed(EnrollmentCompletion)
        /// The account requires another of its devices to approve this one.
        /// The request and its enrollment token are already saved
        /// (`PendingEnrollmentStorage`) when this is returned.
        case pending(PendingEnrollment)
    }

    /// The public keys an enrollment request was made with.
    struct EnrollingKeys: Sendable {
        let x25519PublicHex: String
        let ed25519PublicHex: String
        let pushSealPublicHex: String
    }

    /// Everything an independent verifier needs to recompute this device's
    /// enrollment proofs, and nothing more: public values only, no private keys
    /// and no bearer token.
    ///
    /// Produced by the dry-run path below so the proof construction can be
    /// checked against a real server challenge before an enrollment is actually
    /// attempted.
    struct PreflightPackage {
        let canonicalContextJSON: String
        let contextHashHex: String
        let ed25519SignatureHex: String
        let x25519ProofHex: String
        let challengeID: String

        var clipboardText: String {
            """
            context: \(canonicalContextJSON)
            context_hash: \(contextHashHex)
            ed25519_sig_hex: \(ed25519SignatureHex)
            x25519_proof_hex: \(x25519ProofHex)
            challenge_id: \(challengeID)
            """
        }
    }

    /// Fetches a challenge and builds the proofs, but does NOT enroll.
    ///
    /// The challenge expires after a minute and this one is spent deliberately:
    /// proof construction can only be trusted against real challenge material,
    /// and finding a fault during an actual enrollment is far more expensive
    /// than burning a challenge to find it first.
    @MainActor
    func enrollPreflight(
        accountJWT: String, signinContext: String? = nil, deviceName: String,
        protectedDataAvailable: () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        checkAttempt: () throws -> Void = {}
    ) async throws -> PreflightPackage {
        let baseline = try enrollmentIdentityBaseline(protectedDataAvailable: protectedDataAvailable())
        let account = try Self.canonicalAccountID(fromJWT: accountJWT)
        _ = try baseline.requirement(expectedAccount: account)
        func recheck() throws {
            try checkAttempt()
            try checkEnrollmentIdentity(baseline, protectedDataAvailable: protectedDataAvailable())
        }
        let (challenge, proofs, _) = try await challengeAndProofs(
            accountJWT: accountJWT, signinContext: signinContext, deviceName: deviceName,
            generation: baseline.deletionGeneration, recheck: recheck)
        try recheck()
        return PreflightPackage(
            canonicalContextJSON: String(data: proofs.canonicalContext, encoding: .utf8) ?? "",
            contextHashHex: proofs.contextHashHex,
            ed25519SignatureHex: proofs.ed25519SignatureHex,
            x25519ProofHex: proofs.x25519ProofHex,
            challengeID: challenge.challengeId)
    }

    /// Runs the full challenge → dual-PoP → enroll sequence. The device keys
    /// are the Keychain-held identity keys (one X25519 per install).
    ///
    /// rotation_sig_hex is always included: for a persistent keypair the wire
    /// treats it as ignored on first-ever row creation and REQUIRED on
    /// same-key live re-enrollment (the crash-recovery path when a token was
    /// lost post-commit). Our Ed25519 companion never changes, so the enroll
    /// signature bytes are themselves the valid rotation proof.
    /// Token persistence is injected so tests can capture it; the default is
    /// the Keychain store. Persistence happens BEFORE any snapshot
    /// interpretation — the ordering is the point, not an optimization — and
    /// it is fallible: an unproven write throws and no enrolled state is ever
    /// reported on top of it.
    ///
    /// An account that requires approval for new devices may answer
    /// `pending` instead. That request is saved through `persistPending`
    /// (the enrollment token to the Keychain, the rest to a file) before
    /// this returns, so a relaunch can resume the wait; a failed save
    /// throws. `signinContext` is the proof of a fresh sign-in that such an
    /// account requires on the challenge.
    @MainActor
    func enroll(
        accountJWT: String,
        signinContext: String? = nil,
        deviceName: String,
        pushSealPublicKeyHex: String? = nil,
        persistToken: @Sendable (String) throws -> Void = { [tokens = DeviceTokenStore()] in try tokens.store($0) },
        persistPending: @Sendable (PendingEnrollment, String) throws -> Void = { [storage = PendingEnrollmentStorage.live] in
            try storage.save($0, token: $1)
        },
        now: @Sendable () -> Date = { Date() },
        protectedDataAvailable: () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        checkAttempt: () throws -> Void = {}
    ) async throws -> EnrollResult {
        let baseline = try enrollmentIdentityBaseline(protectedDataAvailable: protectedDataAvailable())
        let generation = baseline.deletionGeneration
        let account = try Self.canonicalAccountID(fromJWT: accountJWT)
        let identity = try baseline.requirement(expectedAccount: account)
        func recheck() throws {
            try checkAttempt()
            try checkEnrollmentIdentity(baseline, protectedDataAvailable: protectedDataAvailable())
        }
        let (challenge, proofs, keys) = try await challengeAndProofs(
            accountJWT: accountJWT,
            signinContext: signinContext,
            deviceName: deviceName,
            pushSealPublicKeyHex: pushSealPublicKeyHex, generation: generation, recheck: recheck)
        try recheck()
        let reply = try await send(
            rendezvousBaseURL.appendingPathComponent("v1/device/enroll"),
            body: [
                "challenge_id": challenge.challengeId,
                "ed25519_sig_hex": proofs.ed25519SignatureHex,
                "x25519_proof_hex": proofs.x25519ProofHex,
                "rotation_sig_hex": proofs.ed25519SignatureHex,
            ],
            bearer: accountJWT, generation: generation, provesAccountKey: true)
        // The check and the synchronous storage writes share the actor that
        // retires the sign-in attempt. Cancellation cannot occur between them.
        try recheck()
        // A pending request is saved before anything else is done with it.
        if try EnrollReplyKind(reply) == .pending {
            let pending = try PendingEnrollmentReply.decode(reply)
            let record = try PendingEnrollment(reply: pending, keys: keys, now: now(), expectedAccountID: account)
            try persistPending(record, pending.enrollmentToken)
            return .pending(record)
        }
        // Nothing of the reply is kept before its key is proven. Asking for the newest list can take a moment, so the checks above run again.
        let accountKey = try await provenKey(in: reply, of: account)
        try recheck()
        let outcome: EnrollmentOutcome = try Self.decodeSnakeCase(reply)
        // The proven key also checks this reply's snapshot. Without its
        // certificate, a key that arrives beside the snapshot couldn't vouch for it.
        let pin = DeviceRecordVerifier.SigningKeyPin(accountKey)
        let completion = try Self.complete(outcome, identity: identity, preferences: preferences,
                                           protectedDataAvailable: protectedDataAvailable(), persistToken: persistToken, pin: pin)
        Self.persistSigningKeyPin(from: outcome, preferences: preferences)
        return .completed(completion)
    }

    /// The account's signing key in a reply that joins this phone to `account`. Throws if nothing shows that it comes from CortexKit, and if
    /// this phone has recorded another key for the same account: then only the person can know whether the key was changed.
    @MainActor
    private func provenKey(in reply: Data, of account: String) async throws -> RdvAccountSigningKeyPin {
        let key: RdvAccountSigningKeyPin
        do {
            key = try await accountKeys.judged(for: account) { try $0.provenKey(inReply: reply) }
        } catch let error as DeviceApprovalError {
            PendingEnrollmentStorage.log.error("the account's signing key isn't proven: \(error.code.rawValue, privacy: .public)")
            throw EnrollmentError.accountKeyUnproven
        }
        let recorded = try? FedSettings.loadForEnrollment(preferences: preferences)
        if recorded?.accountULID == account, let pin = independentSigningPin(), pin != DeviceRecordVerifier.SigningKeyPin(key) {
            throw EnrollmentError.accountKeyChanged
        }
        return key
    }

    /// Finishes an enrollment whose device token arrived in a collect reply
    /// after another device approved it, through the same steps as `enroll`:
    /// a token for another account than the pinned one is refused, then the
    /// token is persisted before the registry snapshot is validated and the
    /// account signing key pinned.
    ///
    /// `body` is a reply SubcFed's closed collect decoder has already
    /// accepted, so it is the same shape as today's enroll reply plus
    /// `status` and `enrollment_id`, which this decode ignores.
    static func completeCollected(
        _ body: Data,
        identity: IdentityRequirement,
        preferences: SharedPreferences,
        protectedDataAvailable: Bool,
        persistToken: (String) throws -> Void
    ) throws -> EnrollmentCompletion {
        let outcome: EnrollmentOutcome = try decodeSnakeCase(body)
        // Read before this reply's key replaces it, as in `enroll`.
        let pin = independentSigningPin(preferences: preferences)
        let completion = try complete(outcome, identity: identity, preferences: preferences,
                                      protectedDataAvailable: protectedDataAvailable, persistToken: persistToken, pin: pin)
        persistSigningKeyPin(from: outcome, preferences: preferences)
        return completion
    }

    private static func decodeSnakeCase<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    /// Persists the account signing-key pin (public material) so the WAN path
    /// can verify rendezvous assertions without a manual recovery step. Runs
    /// AFTER token custody: pin persistence is best-effort and must never
    /// affect the enrollment completion.
    /// The account a device token was issued for, read from its own claims.
    ///
    /// The token is the authority on which account this device now belongs to —
    /// configuration can disagree with it, and only the token routes.
    static func accountULID(fromDeviceToken token: String) -> String? {
        let segments = token.split(separator: ".")
        guard let first = segments.first else { return nil }
        var text = String(first)
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let account = object["account_id"] as? String, !account.isEmpty
        else { return nil }
        return account
    }

    /// Forgets the recorded account, so the next enrollment may land anywhere.
    ///
    /// The pin records whichever account the FIRST enrollment reached, which is not
    /// necessarily the right one — a device that enrolled into the wrong account
    /// records the wrong account as authoritative, and the refusal then blocks the
    /// very enrollment that would repair it.
    ///
    /// A guard that can lock in the state it exists to prevent needs a way out, and
    /// the way out belongs to the operator: clearing this asserts nothing about which
    /// account is correct, it only allows the next enrollment to decide again.
    @discardableResult
    static func forgetAccountPin(preferences: SharedPreferences = .current) -> Bool {
        guard var settings = try? FedSettings.loadForEnrollment(preferences: preferences) else { return false }
        settings.accountULID = ""
        settings.save(preferences: preferences)
        return (try? FedSettings.loadForEnrollment(preferences: preferences).accountULID.isEmpty) == true
    }

    /// Forgets the account signing key a previous enrollment recorded, so the
    /// next collected enrollment takes the key its reply carries.
    ///
    /// A phone waiting to join keeps the key it recorded when it last
    /// enrolled, and an approved request whose reply is signed by another
    /// key is refused rather than trusted. If the account changed its key on
    /// purpose, only the person can say so; this is how they do. Like
    /// `forgetAccountPin`, it asserts nothing about which key is right.
    static func forgetSigningKeyPin(preferences: SharedPreferences = .current) {
        guard var settings = try? FedSettings.loadForEnrollment(preferences: preferences) else { return }
        settings.accountKeyId = ""
        settings.accountSigningPubkeyHex = ""
        settings.save(preferences: preferences)
    }

    /// Whose word counts for the account signing key in a collect reply: this
    /// phone's own record from an earlier enrollment, or, with none recorded,
    /// CortexKit's certificate. The record of an account that the person has
    /// told this phone to forget says nothing about the next one.
    func collectTrust() -> AccountKeyTrust {
        guard let settings = try? FedSettings.loadForEnrollment(preferences: preferences), !settings.accountULID.isEmpty,
              let pin = independentSigningPin(),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pin.ed25519PublicKey)
        else { return .proof(accountKeys) }
        return .recorded(RdvAccountSigningKeyPin(keyId: pin.keyID, ed25519PublicKey: key))
    }

    /// Records the account this device enrolled into, so a later enrollment into a
    /// different one can be refused rather than silently relocating the device.
    static func persistAccountPin(fromDeviceToken token: String, preferences: SharedPreferences = .current) {
        guard let account = accountULID(fromDeviceToken: token), CrockfordULID.isCanonical(account),
              var settings = try? FedSettings.loadForEnrollment(preferences: preferences) else { return }
        guard settings.accountULID.isEmpty else { return }
        settings.accountULID = account
        settings.save(preferences: preferences)
    }

    static func persistSigningKeyPin(from outcome: EnrollmentOutcome, preferences: SharedPreferences = .current) {
        guard case let .object(key) = outcome.accountSigningKey ?? .null,
              case let .string(keyId) = key["keyId"] ?? key["key_id"] ?? .null, !keyId.isEmpty,
              case let .string(pubkeyHex) = key["ed25519PubkeyHex"] ?? key["ed25519_pubkey_hex"] ?? .null,
              HexEncoding.decode(pubkeyHex)?.count == 32,
              var settings = try? FedSettings.loadForEnrollment(preferences: preferences)
        else { return }
        settings.accountKeyId = keyId
        settings.accountSigningPubkeyHex = pubkeyHex
        settings.save(preferences: preferences)
    }

    /// The account signing-key pin persisted by a PREVIOUS enrollment, if any —
    /// the only key independent of the current reply that its registry snapshot
    /// can be verified against. Nil on a first enrollment (or when no valid pin
    /// is stored), when the snapshot's authenticity rests on the transport and
    /// the dual-PoP challenge rather than a signature this code can check.
    private func independentSigningPin() -> DeviceRecordVerifier.SigningKeyPin? {
        Self.independentSigningPin(preferences: preferences)
    }

    static func independentSigningPin(preferences: SharedPreferences = .current) -> DeviceRecordVerifier.SigningKeyPin? {
        guard let settings = try? FedSettings.loadForEnrollment(preferences: preferences), settings.hasSigningKeyPin,
              let publicKey = HexEncoding.decode(settings.accountSigningPubkeyHex)
        else { return nil }
        return DeviceRecordVerifier.SigningKeyPin(
            keyID: settings.accountKeyId.trimmingCharacters(in: .whitespaces),
            ed25519PublicKey: publicKey)
    }

    /// Splits credential custody from registry validation. A persistence
    /// failure THROWS — it is never converted into an enrolled-ish completion,
    /// and snapshot validation cannot mask it (custody runs first).
    ///
    /// `pin` is the account signing key pinned by a PREVIOUS enrollment, if one
    /// exists. It is the only key independent of this reply that the snapshot
    /// can be verified against, so it is passed straight through to
    /// `validateRegistrySnapshot`; when nil (a first enrollment) the snapshot
    /// is shape-checked only. Any validation failure degrades to
    /// needs-snapshot-sync rather than failing the enrollment.
    static func complete(
        _ outcome: EnrollmentOutcome,
        identity: IdentityRequirement,
        preferences: SharedPreferences,
        protectedDataAvailable: Bool,
        persistToken: (String) throws -> Void,
        pin: DeviceRecordVerifier.SigningKeyPin? = nil
    ) throws -> EnrollmentCompletion {
        // A successful enroll ALWAYS carries a nonempty token; absence is
        // protocol failure, not an optional field — fail closed before any
        // completion can be minted.
        guard let token = outcome.deviceToken, !token.isEmpty else {
            throw EnrollmentError.accountUnverifiable
        }
        try checkFinalAccount(token, identity: identity, preferences: preferences, protectedDataAvailable: protectedDataAvailable)
        // The credential first, unconditionally. A later validation failure
        // must never orphan it again.
        try persistToken(token)
        persistAccountPin(fromDeviceToken: token, preferences: preferences)
        do {
            try validateRegistrySnapshot(outcome.registrySnapshot, pin: pin)
            return .enrolled(outcome)
        } catch {
            return .enrolledNeedsSnapshotSync(outcome, reason: shortError(error))
        }
    }

    private static func checkFinalAccount(_ token: String, identity: IdentityRequirement, preferences: SharedPreferences,
                                          protectedDataAvailable: Bool) throws {
        let arriving = token.first == "." ? nil : accountULID(fromDeviceToken: token)
        #if DEBUG
        if case .legacyOpaque = identity, arriving == nil { return }
        #endif
        guard protectedDataAvailable else { throw EnrollmentError.accountSettingsUnreadable }
        let pinned = try FedSettings.loadForEnrollment(preferences: preferences).accountULID
        guard pinned.isEmpty || CrockfordULID.isCanonical(pinned) else { throw EnrollmentError.accountPinMalformed }
        guard let arriving, CrockfordULID.isCanonical(arriving) else { throw EnrollmentError.accountUnverifiable }
        if !pinned.isEmpty, pinned != arriving {
            throw EnrollmentError.accountMismatch(recorded: pinned, signingIn: arriving)
        }
        if case let .required(expected) = identity {
            guard CrockfordULID.isCanonical(expected), expected == arriving else { throw EnrollmentError.accountUnverifiable }
        }
    }

    #if DEBUG
    static func complete(
        _ outcome: EnrollmentOutcome,
        persistToken: (String) throws -> Void,
        pin: DeviceRecordVerifier.SigningKeyPin? = nil
    ) throws -> EnrollmentCompletion {
        try complete(outcome, identity: .legacyOpaque, preferences: .current, protectedDataAvailable: true,
                     persistToken: persistToken, pin: pin)
    }
    #endif

    /// Validates the signed registry snapshot envelope from an enroll reply.
    ///
    /// The shape checks always run: a snapshot that is not the documented shape
    /// is protocol drift, never forward compatibility, and degrades the
    /// enrollment to needs-snapshot-sync.
    ///
    /// The SIGNATURE is checked only when `pin` is non-nil — a key pinned by a
    /// previous enrollment, which existed before this reply and can therefore
    /// vouch for it. On a first enrollment there is no such key: the verifying
    /// key arrives in this same response (`persistSigningKeyPin` stores it from
    /// this very reply), so checking the snapshot against it would prove
    /// nothing while reading as a guarantee the code cannot provide. In that
    /// case the snapshot's authenticity rests on the transport (TLS) and the
    /// dual-PoP challenge that authenticated the enroll call — not on this
    /// signature, and this function makes no claim about it.
    ///
    /// Verification reuses DeviceRecordVerifier's construction exactly —
    /// canonical JSON (UTF-8 key order) → SHA-256 → Ed25519 over the digest —
    /// so there is one canonicaliser, not two. A failure (a keyId mismatch,
    /// i.e. a key ROTATION, or an invalid signature) throws, and `complete`
    /// turns that into needs-snapshot-sync; it never fails the enrollment.
    static func validateRegistrySnapshot(
        _ snapshot: JSONValue?,
        pin: DeviceRecordVerifier.SigningKeyPin? = nil
    ) throws {
        guard case let .object(envelope) = snapshot ?? .null else {
            throw EnrollmentError.server("enrollment reply carried no signed registry snapshot")
        }
        guard case .string("signed") = envelope["type"] ?? .null,
              case let .string(keyId) = envelope["keyId"] ?? envelope["key_id"] ?? .null, !keyId.isEmpty,
              case let .string(sig) = envelope["sigHex"] ?? envelope["sig_hex"] ?? .null, !sig.isEmpty
        else {
            throw EnrollmentError.server("registry snapshot envelope is not signed as documented")
        }
        // Exhaustive on purpose, mirroring DeviceRecordVerifier: an `alg` that
        // is present but not the string "EdDSA" — including null, a number, or
        // an object — is drift. Matching only the string case would silently
        // admit those.
        switch envelope["alg"] {
        case .none:
            break
        case .some(.string("EdDSA")):
            break
        case .some(let other):
            throw EnrollmentError.server("registry snapshot uses an unexpected algorithm (\(other))")
        }
        guard case let .object(payload) = envelope["payload"] ?? .null,
              case .string("registry_snapshot") = payload["type"] ?? .null,
              case .array = payload["devices"] ?? .null
        else {
            throw EnrollmentError.server("registry snapshot payload is not the documented shape")
        }
        // The payload once carried a cursor-inert `server_seq`; the account plane
        // retired it from this envelope and nothing here ever read it. Unknown
        // keys pass unexamined, so a leftover on an older emitter is harmless.
        // Cursors are established only by a barrier snapshot on the control socket.
        // No independently-pinned key -> nothing to verify against (see the doc
        // comment). Shape alone is the whole check on a first enrollment.
        guard let pin else { return }
        try verifySnapshotSignature(payload: payload, signatureHex: sig, keyId: keyId, pin: pin)
    }

    /// Verifies the snapshot's Ed25519 signature against an independently
    /// pinned account key, reproducing the signer's construction via
    /// DeviceRecordVerifier's canonical JSON. A keyId mismatch is a key
    /// ROTATION (the pinned key is stale), not a forgery; either way the
    /// snapshot is not vouched for by the pinned key, so this throws and
    /// `complete` degrades to needs-snapshot-sync.
    private static func verifySnapshotSignature(
        payload: [String: JSONValue],
        signatureHex: String,
        keyId: String,
        pin: DeviceRecordVerifier.SigningKeyPin
    ) throws {
        guard keyId == pin.keyID else {
            throw EnrollmentError.server(
                "registry snapshot key id does not match the pinned account key (rotation)")
        }
        guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pin.ed25519PublicKey) else {
            throw EnrollmentError.server("pinned account signing key is not a valid Ed25519 key")
        }
        guard let signature = HexEncoding.decode(signatureHex) else {
            throw EnrollmentError.server("registry snapshot signature is not valid hex")
        }
        let digest = Data(SHA256.hash(data: Data(DeviceRecordVerifier.canonicalJSON(payload).utf8)))
        guard publicKey.isValidSignature(signature, for: digest) else {
            throw EnrollmentError.server("registry snapshot signature does not verify against the pinned account key")
        }
    }

    @MainActor
    private func challengeAndProofs(
        accountJWT: String,
        signinContext: String?,
        deviceName: String,
        pushSealPublicKeyHex suppliedPushSealPublicKeyHex: String? = nil,
        generation: UUID,
        recheck: () throws -> Void
    ) async throws -> (EnrollChallenge, EnrollmentCrypto.Proofs, EnrollingKeys) {
        // The account service takes a name only in Unicode's composed form, and
        // the proof signs the name that is sent.
        let deviceName = deviceName.precomposedStringWithCanonicalMapping
        try recheck()
        let (x25519, ed25519) = try await enrollmentKeys(recheck: recheck)
        try recheck()
        let x25519PublicHex = HexEncoding.encode(x25519.publicKey.rawRepresentation)
        let ed25519PublicHex = HexEncoding.encode(ed25519.publicKey.rawRepresentation)

        // Normal enrollment creates or reads the committed slot here. Rotation
        // supplies the candidate explicitly so enrollment and route registration
        // publish the same key before the committed slot is deleted.
        let pushSealPublicHex: String
        if let suppliedPushSealPublicKeyHex {
            pushSealPublicHex = suppliedPushSealPublicKeyHex
        } else {
            pushSealPublicHex = try keychain.pushSealingKey.publicKeyHex()
        }

        let challengeBody: [String: String] = [
            "x25519_pubkey_hex": x25519PublicHex,
            "ed25519_pubkey_hex": ed25519PublicHex,
            "push_seal_pubkey_hex": pushSealPublicHex,
            "device_name": deviceName,
            "platform": "ios",
        ]
            // Sent only when the sign-in produced one. It is not part of the
            // signed context below, so the proofs are the same either way.
            .merging(signinContext.map { ["signin_context": $0] } ?? [:]) { current, _ in current }
        let challenge: EnrollChallenge = try await post(
            rendezvousBaseURL.appendingPathComponent("v1/device/enroll/challenge"),
            body: challengeBody,
            bearer: accountJWT, generation: generation)
        try recheck()

        // account_id is deliberately NOT in the challenge reply; the JWT is the
        // sole source. The server independently verifies the JWT, so a tampered
        // claim fails server-side auth — this read just has to match it.
        let accountID = try Self.accountID(fromJWT: accountJWT)
        let context = EnrollmentCrypto.EnrollContext(
            accountID: accountID,
            challengeID: challenge.challengeId,
            deviceName: deviceName,
            ed25519PublicKeyHex: ed25519PublicHex,
            nonceHex: challenge.nonce,
            platform: "ios",
            pushSealPublicKeyHex: pushSealPublicHex,
            serverEphemeralX25519PublicKeyHex: challenge.serverEphX25519Pubkey,
            x25519PublicKeyHex: x25519PublicHex)

        let proofs = try EnrollmentCrypto.proofs(
            context: context, x25519PrivateKey: x25519, ed25519PrivateKey: ed25519)
        return (challenge, proofs, EnrollingKeys(
            x25519PublicHex: x25519PublicHex, ed25519PublicHex: ed25519PublicHex,
            pushSealPublicHex: pushSealPublicHex))
    }

    /// This phone's two enrollment keys, from `deviceKeyStore` when one is set
    /// and from the Keychain otherwise.
    @MainActor
    private func enrollmentKeys(recheck: () throws -> Void) async throws
        -> (Curve25519.KeyAgreement.PrivateKey, Curve25519.Signing.PrivateKey)
    {
        guard let deviceKeyStore else {
            let x25519 = try await DeviceKeys.x25519PrivateKey(in: keychain)
            try recheck()
            let ed25519 = try await DeviceKeys.ed25519PrivateKey(in: keychain)
            try recheck()
            return (x25519, ed25519)
        }
        let companion = try await deviceKeyStore.companionSigningPrivateKey()
        try recheck()
        guard let companion else {
            throw EnrollmentError.server("no Ed25519 key to enroll with")
        }
        let x25519 = try await deviceKeyStore.staticPrivateKey()
        try recheck()
        return (
            try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: x25519),
            try Curve25519.Signing.PrivateKey(rawRepresentation: companion))
    }

    // MARK: Device record (bearer-authenticated)

    struct DeviceRecordResult {
        let status: Int
        /// Pretty-printed signed envelope (non-secret server-signed record);
        /// empty when the body is not JSON.
        let envelopeJSON: String
        /// The parsed envelope, for signature verification. Nil when the body
        /// was not JSON.
        let envelope: JSONValue?
    }

    /// Fetches this device's signed registry record using the stored bearer.
    /// Proves live custody end-to-end: a 200 means the Keychain token is the
    /// server-current bearer for this enrollment. The token itself never
    /// appears in the result.
    func deviceRecord(bearer: String) async throws -> DeviceRecordResult {
        let generation = try deletionGate.activeGeneration()
        try checkBearer(bearer)
        var request = URLRequest(url: rendezvousBaseURL.appendingPathComponent("v1/device/record"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await CortexKitServiceCall.data(for: request, over: session, appTooOld: appTooOld,
                                                                 returnVersionRefusal: true)
        guard let http = response as? HTTPURLResponse else {
            throw EnrollmentError.server("no HTTP response")
        }
        await observeRemovalOffer(in: http, for: request, account: Self.accountULID(fromDeviceToken: bearer), generation: generation)
        if http.statusCode == CortexKitServiceCall.tooOldStatus { throw AppTooOldError() }
        if observeAccountDeletion(status: http.statusCode, data: data, bearer: bearer, generation: generation) {
            throw FedPushServiceRefusal.accountDeleted
        }
        try deletionGate.check(generation)
        await RendezvousService.observeRefusal(data: data, response: response)
        var pretty = ""
        if let object = try? JSONSerialization.jsonObject(with: data),
           let formatted = try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            pretty = String(data: formatted, encoding: .utf8) ?? ""
        }
        let envelope = try? JSONDecoder().decode(JSONValue.self, from: data)
        return DeviceRecordResult(
            status: http.statusCode, envelopeJSON: pretty, envelope: envelope)
    }

    // MARK: Account email (bearer-authenticated)

    /// What the account service said about the email of the account this
    /// device token belongs to.
    enum DeviceAccountReply: Equatable {
        /// The account's email, or nil when the account has none on record.
        case email(String?)
        /// No answer about the email: a refusal, a failure, or a service that
        /// doesn't serve the route yet. The phone keeps what it shows.
        case unknown
    }

    /// Reads the email of the account this device is enrolled on, for the
    /// menu to show. Never throws: every failure is `.unknown`.
    func deviceAccount(bearer: String) async -> DeviceAccountReply {
        guard let generation = try? deletionGate.activeGeneration(),
              let (data, http) = await readDeviceAccount(bearer, generation: generation) else { return .unknown }
        await RendezvousService.observeRefusal(data: data, response: http)
        return Self.deviceAccountReply(status: http.statusCode, body: data)
    }

    private func readDeviceAccount(_ bearer: String, generation: UUID) async -> (Data, HTTPURLResponse)? {
        guard !Task.isCancelled, (try? deletionGate.check(generation)) != nil,
              (try? checkBearer(bearer)) != nil else { return nil }
        var request = URLRequest(url: rendezvousBaseURL.appendingPathComponent("v1/device/account"),
                                 cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await CortexKitServiceCall.data(for: request, over: session, appTooOld: appTooOld),
              let http = response as? HTTPURLResponse, http.url == request.url,
              !observeAccountDeletion(status: http.statusCode, data: data, bearer: bearer, generation: generation),
              (try? deletionGate.check(generation)) != nil else { return nil }
        return (data, http)
    }

    enum DeviceMembership: Equatable, Sendable {
        case confirmed, signInRequired, expired, inactive, unconfirmed
    }

    /// Setup and Diagnostics both need a fresh answer about this phone. The
    /// local claims identify what to compare, not whether the token is valid.
    /// Unlike sign-in or renewal, this check must not make a key, replace the
    /// device token or register the phone again.
    func checkDeviceMembership() async -> DeviceMembership {
        let account = pinnedAccountID()
        guard !Task.isCancelled, let generation = try? deletionGate.activeGeneration(),
              CrockfordULID.isCanonical(account), let bearer = installedDeviceBearer(),
              let claims = try? RenewalTokenClaims.decode(bearer), claims.accountID.utf8.elementsEqual(account.utf8),
              let key = try? await existingDeviceKey(), key.count == 32,
              Hex.lowercase(key) == claims.x25519PublicKeyHex,
              pinnedAccountID().utf8.elementsEqual(account.utf8), installedDeviceBearer() == bearer,
              let (data, response) = await readDeviceAccount(bearer, generation: generation),
              !Task.isCancelled, let current = try? await existingDeviceKey(), current == key,
              !Task.isCancelled, (try? deletionGate.check(generation)) != nil,
              pinnedAccountID().utf8.elementsEqual(account.utf8), installedDeviceBearer() == bearer,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unconfirmed }

        switch (response.statusCode, body["error"] as? String) {
        case (200, nil):
            guard body["error"] == nil, let returned = body["account_id"] as? String,
                  returned.utf8.elementsEqual(account.utf8), case .email = Self.deviceAccountEmail(body)
            else { return .unconfirmed }
            return .confirmed
        // Revocation also covers a superseded token, not just device removal.
        case (401, "revoked"), (401, "auth_failed"): return .signInRequired
        case (401, "device_token_expired"): return .expired
        case (403, "account_not_active"): return .inactive
        default: return .unconfirmed
        }
    }

    /// Only a 200 that carries the account and its email, or says the email
    /// is null, answers the question. Anything else, a body that can't be
    /// read included, leaves the shown email as it was: clearing it on a
    /// reply that didn't say so would hide the account over a passing fault.
    static func deviceAccountReply(status: Int, body: Data) -> DeviceAccountReply {
        guard status == 200, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return .unknown }
        return deviceAccountEmail(object)
    }

    private static func deviceAccountEmail(_ object: [String: Any]) -> DeviceAccountReply {
        guard object["account_id"] is String, let email = object["email"] else { return .unknown }
        if email is NSNull { return .email(nil) }
        guard let text = email as? String else { return .unknown }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .email(trimmed.isEmpty ? nil : trimmed)
    }

    // MARK: WAN preflight (network-layer reachability)

    enum WANLegOutcome: Equatable, Sendable {
        case succeeded, refused, failed, cancelled, notChecked
    }

    struct WANPreflightResult: Equatable, Sendable {
        let https: WANLegOutcome
        let webSocket: WANLegOutcome
    }

    /// Reads health and waits for the first socket frame without signing a challenge or changing credentials.
    func wanPreflightResult(
        upgrade: @Sendable (URLRequest) async -> WebSocketProbe.Outcome = { await WebSocketProbe().run(request: $0) }
    ) async -> WANPreflightResult {
        let bearer = Task.isCancelled ? nil : installedDeviceBearer()
        let https: WANLegOutcome
        do {
            try Task.checkCancellation()
            let status = try await preflightHTTPS()
            try Task.checkCancellation()
            switch status {
            case (200...299)?: https = .succeeded
            case 401?, 403?: https = .refused
            default: https = .failed
            }
        } catch is AppTooOldError {
            https = .refused
        } catch {
            https = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                ? .cancelled : .failed
        }

        guard https != .cancelled, !Task.isCancelled, let bearer, !bearer.isEmpty else {
            return .init(https: https, webSocket: .notChecked)
        }
        guard installedDeviceBearer() == bearer else {
            return .init(https: https, webSocket: .cancelled)
        }
        guard let request = preflightWebSocketRequest(bearer: bearer) else {
            return .init(https: https, webSocket: .failed)
        }
        // The probe opens its socket itself, so what the helper does for the
        // HTTPS calls is done here.
        guard await !appTooOld.refuses(request) else { return .init(https: https, webSocket: .refused) }
        let result = await upgrade(request)
        if result == .appTooOld { await appTooOld.noteRefusal(of: request) }
        let webSocket: WANLegOutcome = if Task.isCancelled || installedDeviceBearer() != bearer { .cancelled } else {
            switch result {
            case .succeeded: .succeeded
            case .refused, .appTooOld: .refused
            case .failed, .timedOut: .failed
            case .cancelled: .cancelled
            }
        }
        return .init(https: https, webSocket: webSocket)
    }

    private func preflightHTTPS() async throws -> Int? {
        var request = URLRequest(url: rendezvousBaseURL.appendingPathComponent("healthz"))
        request.timeoutInterval = 15
        let (_, response) = try await CortexKitServiceCall.data(for: request, over: session, appTooOld: appTooOld)
        return (response as? HTTPURLResponse)?.statusCode
    }

    private func preflightWebSocketRequest(bearer: String) -> URLRequest? {
        var components = URLComponents(url: rendezvousBaseURL.appendingPathComponent("v1/ws"),
                                       resolvingAgainstBaseURL: false)
        components?.scheme = "wss"
        guard let wsURL = components?.url else { return nil }
        var request = URLRequest(url: wsURL)
        request.timeoutInterval = 15
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("rdv-v1", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        return request
    }

    // MARK: JWT claims

    /// The ordinary enrollment boundary checks the raw claims before the
    /// shared reader compares them. Deletion still uses the shared reader alone.
    static func canonicalAccountID(fromJWT jwt: String) throws -> String {
        let segments = jwt.split(separator: ".")
        guard segments.count == 3 else { throw EnrollmentError.accountUnverifiable }
        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let payload = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let sub = claims["sub"] as? String, CrockfordULID.isCanonical(sub) else {
            throw EnrollmentError.accountUnverifiable
        }
        if let supplied = claims["account_id"] {
            guard let claim = supplied as? String, CrockfordULID.isCanonical(claim), claim == sub else {
                throw EnrollmentError.accountUnverifiable
            }
        }
        return try accountID(fromJWT: jwt)
    }

    /// Extracts the account ULID from the Account JWT. Both `sub` and
    /// `account_id` carry the same value by issuance; requiring equality here
    /// catches a malformed token before it contaminates the signed context.
    static func accountID(fromJWT jwt: String) throws -> String {
        let segments = jwt.split(separator: ".")
        guard segments.count == 3 else {
            throw EnrollmentError.server("account token is not a JWT")
        }
        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let payload = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let sub = claims["sub"] as? String,
              !sub.isEmpty
        else {
            throw EnrollmentError.server("account token payload is unreadable")
        }
        if let accountID = claims["account_id"] as? String, accountID != sub {
            throw EnrollmentError.server("account token claims disagree (sub vs account_id)")
        }
        return sub
    }

    // MARK: HTTP plumbing

    // MARK: Push route

    /// Tells the account plane where to deliver this device's notifications.
    ///
    /// Sealing a push needs two facts that only this device knows: the token
    /// Apple issues it, and which key to seal to. The sealing key is submitted at
    /// enrollment, but the APNs token is not — Apple issues it asynchronously
    /// AFTER registration and reissues it on restore, reinstall and some
    /// upgrades, so it can never travel with a one-time ceremony.
    ///
    /// Registered every time the token arrives rather than once. Last write wins
    /// on the device's own record, so repeating it is free, and the alternative —
    /// remembering whether it was ever sent — is a cache that goes stale exactly
    /// when Apple changes the token underneath it.
    func registerPushRoute(
        deviceTokenHex: String,
        sealPublicKeyHex: String,
        bearer: String,
        environment: String = Self.apnsEnvironment
    ) async throws {
        struct Ack: Decodable { let ok: Bool? }
        let ack: Ack = try await post(
            rendezvousBaseURL.appendingPathComponent("v1/push/route"),
            body: [
                "environment": environment,
                "platform_token": deviceTokenHex,
                "seal_key_fingerprint": Self.sealKeyFingerprint(sealPublicKeyHex),
            ],
            bearer: bearer)
        // A success status that says it did not register is not an acceptance.
        // Acceptance is what licenses deleting a superseded sealing key, so
        // counting this reply as one could delete the key the account still holds.
        if ack.ok == false {
            throw EnrollmentError.server("the push route was not registered (ok: false)")
        }
    }

    /// Tells CortexKit about words that a Fonso wrote. The same report can be
    /// sent again: the service knows it by its name.
    func report(_ report: WordsReport) async throws {
        guard let bearer = installedDeviceBearer() else { throw WordsReportProblem.notSent }
        _ = try await send(rendezvousBaseURL.appendingPathComponent(Self.reportPath), encodableBody: report, bearer: bearer)
    }

    private static let reportPath = "v1/device/report"

    /// How the account plane names this device's sealing key.
    ///
    /// A fingerprint rather than the key itself: the record is read by more
    /// parties than need key material, and a fingerprint is enough to notice that
    /// what a sender holds and what this device holds have diverged.
    ///
    /// SHA-256 truncated to sixteen bytes, which is the length the endpoint
    /// validates. Truncation is safe here because this identifies a key already
    /// bound to a signed device record rather than authenticating anything.
    /// Taken over the key's BYTES, not over the hex text of it.
    ///
    /// Hashing the text would produce a stable, valid-looking fingerprint that no
    /// other implementation agrees with — the failure would surface only as a
    /// sender refusing to deliver, with both sides believing they are correct.
    static func sealKeyFingerprint(_ publicKeyHex: String) -> String {
        let bytes = HexEncoding.decode(publicKeyHex) ?? Data()
        return HexEncoding.encode(Data(SHA256.hash(data: bytes)).prefix(16))
    }

    /// Which APNs gateway issued this build's device tokens.
    ///
    /// A token is only valid at the gateway that issued it, and the two are not
    /// interchangeable: registering a development token as production means every
    /// send is refused with BadDeviceToken, which reads as a broken device rather
    /// than a mismatched environment.
    ///
    /// Derived from the build rather than configured, because it follows from the
    /// aps-environment entitlement and nothing a user does can change it. Release
    /// builds carry production — the release script refuses to upload an archive
    /// whose entitlement says otherwise — and debug builds carry development.
    static var apnsEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    private struct APIError: Decodable {
        let error: String?
        let code: String?
        let message: String?
    }

    private func post<T: Decodable>(
        _ url: URL,
        body: [String: String],
        bearer: String? = nil,
        generation: UUID? = nil,
        blocksRedirects: Bool = false
    ) async throws -> T {
        let data = try await send(url, body: body, bearer: bearer, generation: generation, blocksRedirects: blocksRedirects)
        return try Self.decodeSnakeCase(data)
    }

    func postLogin<Reply: Decodable>(
        _ path: String, body: some Encodable, generation: UUID
    ) async throws -> Reply {
        try Task.checkCancellation()
        let data = try await send(accountBaseURL.appendingPathComponent(path), encodableBody: body,
                                  generation: generation, blocksRedirects: true)
        try Task.checkCancellation()
        do {
            return try Self.decodeSnakeCase(data)
        } catch is DecodingError {
            throw PhoneLogin.Failure.malformedReply
        }
    }

    /// Posts `body` and returns a success reply's bytes unread, or throws the
    /// refusal, classified by its status and code.
    private func send(
        _ url: URL,
        body: [String: String],
        bearer: String? = nil,
        stepUp: String? = nil,
        generation: UUID? = nil,
        blocksRedirects: Bool = false,
        provesAccountKey: Bool = false
    ) async throws -> Data {
        try await send(url, encodableBody: body, bearer: bearer, stepUp: stepUp,
                       generation: generation, blocksRedirects: blocksRedirects, provesAccountKey: provesAccountKey)
    }

    private func send(
        _ url: URL,
        encodableBody body: some Encodable,
        bearer: String? = nil,
        stepUp: String? = nil,
        generation suppliedGeneration: UUID? = nil,
        blocksRedirects: Bool = false,
        provesAccountKey: Bool = false
    ) async throws -> Data {
        let generation = try suppliedGeneration ?? deletionGate.activeGeneration()
        try deletionGate.check(generation)
        try checkBearer(bearer)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let stepUp { request.setValue(stepUp, forHTTPHeaderField: "CK-Step-Up") }
        if provesAccountKey { request.asksForAccountKeyCertificate() }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await CortexKitServiceCall.data(
            for: request, over: session, delegate: blocksRedirects ? NoLoginRedirects() : nil, appTooOld: appTooOld)
        guard let http = response as? HTTPURLResponse else {
            throw EnrollmentError.server("no HTTP response")
        }
        if observeAccountDeletion(status: http.statusCode, data: data, bearer: bearer, generation: generation) {
            throw FedPushServiceRefusal.accountDeleted
        }
        try deletionGate.check(generation)
        if url.host == rendezvousBaseURL.host {
            await RendezvousService.observeRefusal(data: data, response: response)
            if FedPushServiceRefusal.classify(statusCode: http.statusCode, body: data) == .accountDeletionPending {
                throw FedPushServiceRefusal.accountDeletionPending
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(APIError.self, from: data))
            let code = detail?.code ?? detail?.error
            // Being refused for the account's class is the one failure a person
            // can hit with an otherwise healthy account, so it earns wording
            // that says what happened instead of the server's raw code.
            if code == "account_class_not_allowed" || code == "class_not_allowed" {
                throw EnrollmentError.notPersonalAccount(httpStatus: http.statusCode)
            }
            // An account part way through switching device approval on refuses
            // enrollment for a while. Read from the status and code only; the
            // delay is the service's. A delay the phone cannot schedule uses
            // the same fallback as a missing one.
            if http.statusCode == 503, code == "approval_unavailable" {
                throw EnrollmentError.approvalUnavailable(
                     retryAfterSeconds: Self.retryAfterSeconds(in: data) ?? EnrollmentRetryDelay.fallback)
            }
            if http.statusCode == 429, let code, url.path.hasPrefix("/v1/device/enroll") {
                throw EnrollmentError.notYet(
                    code: code, until: Self.retryAfterSeconds(in: data).map { Date.now.addingTimeInterval(TimeInterval($0)) })
            }
            if http.statusCode == 429, url.path == "/" + Self.reportPath {
                let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 0
                throw WordsReportProblem.tooMany(untilTomorrow: wait >= 3600)
            }
            // Only the calls that finish a sign-in answer this. The page that
            // tells the person needs the ways from the body, not just the code.
            if http.statusCode == 409, code == PhoneLogin.AddressHasAccount.code {
                throw PhoneLogin.AddressHasAccount(reply: data)
            }
            let message = detail?.message ?? code ?? "HTTP \(http.statusCode)"
            if let code, code.isEmpty == false {
                throw EnrollmentError.refused(code: code, message: message, httpStatus: http.statusCode)
            }
            throw EnrollmentError.server(message, httpStatus: http.statusCode)
        }
        return data
    }

    @discardableResult
    func observeAccountDeletion(status: Int, data: Data, bearer: String?, generation: UUID) -> Bool {
        guard FedPushServiceRefusal.classify(statusCode: status, body: data) == .accountDeleted else { return false }
        if let bearer {
            let installed = installedDeviceBearer()
            if installed == bearer, let id = Self.accountULID(fromDeviceToken: bearer) {
                deletionGate.reportDeleted(accountID: id, generation: generation)
            } else if let id = try? Self.accountID(fromJWT: bearer), id == pinnedAccountID(),
                      installed.flatMap(Self.accountULID(fromDeviceToken:)).map({ $0 == id }) != false {
                deletionGate.reportDeleted(accountID: id, generation: generation)
            }
        }
        return true
    }

    private func checkBearer(_ bearer: String?) throws {
        guard let bearer else { return }
        let deviceAccount = Self.accountULID(fromDeviceToken: bearer)
        guard deletionGate.allowsCredential(accountID: deviceAccount ?? (try? Self.accountID(fromJWT: bearer))),
              deviceAccount == nil || bearer == installedDeviceBearer()
        else { throw FedFailure.accountDeleted }
    }

    /// A refusal's `retry_after_s`, when it is a whole number of seconds.
    private static func retryAfterSeconds(in data: Data) -> UInt64? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return PendingEnrollmentJSON.wholeSeconds(object["retry_after_s"])
    }
}

// MARK: - Device approvals

/// Carries one device-approval request to the rendezvous service and returns
/// the reply's bytes and HTTP status unread.
///
/// SubcFed builds every request body and reads every reply for these routes
/// (`DeviceApprovalRequests`); this is only the HTTPS leg. It sits behind a
/// protocol so tests can stand in for the service and see the exact bytes the
/// phone sends.
protocol DeviceApprovalTransport: Sendable {
    /// With `provesAccountKey` the reply to a joining also has CortexKit's certificate for the account's signing key.
    func exchange(method: String, path: String, body: Data?, bearer: String?, provesAccountKey: Bool) async throws -> (body: Data, status: Int)
    /// Whether the account answers the challenge for a removal of this phone with the note that nobody could approve a new device afterwards.
    func challengeNamesLastApprover(path: String, body: Data) async -> Bool
}

extension DeviceApprovalTransport {
    func challengeNamesLastApprover(path: String, body: Data) async -> Bool { false }

    func exchange(method: String, path: String, body: Data?, bearer: String?) async throws -> (body: Data, status: Int) {
        try await exchange(method: method, path: path, body: body, bearer: bearer, provesAccountKey: false)
    }
}

/// Why a device-approval request got no reply, split by whether the service
/// could have acted on it. The split decides what a caller may do next: a
/// request that never left can be sent again, but one that may have arrived
/// can't be, because the service may already have recorded the decision.
enum DeviceApprovalTransportError: Error, Equatable {
    /// The request never reached the service: no network, no DNS answer, no
    /// connection or no TLS session.
    case notSent
    /// The request may have reached the service and been acted on.
    case outcomeUnknown
}

extension AccountClient: DeviceApprovalTransport {
    func exchange(method: String, path: String, body: Data?, bearer: String?, provesAccountKey: Bool) async throws -> (body: Data, status: Int) {
        let (data, http) = try await deviceExchange(method: method, path: path, body: body, bearer: bearer,
                                                    provesAccountKey: provesAccountKey)
        return (data, http.statusCode)
    }

    func challengeNamesLastApprover(path: String, body: Data) async -> Bool {
        guard let (_, http) = try? await deviceExchange(method: "POST", path: path, body: body, bearer: nil), http.statusCode == 200 else { return false }
        return http.value(forHTTPHeaderField: "CK-Last-Approver") == "true"
    }

    private func deviceExchange(method: String, path: String, body: Data?, bearer: String?, provesAccountKey: Bool = false,
                                removal: AccountRemovalOffers.Scope? = nil) async throws -> (Data, HTTPURLResponse) {
        let generation: UUID
        let joining = path.hasPrefix("/v1/device/enrollment")
        do {
            generation = try deletionGate.activeGeneration()
            if !joining { try checkBearer(bearer) }
            if let removal {
                guard removal.generation == generation, bearer.flatMap(Self.accountULID(fromDeviceToken:)) == removal.account,
                      !Task.isCancelled else { throw DeviceApprovalTransportError.notSent }
            }
        } catch {
            if removal != nil { throw DeviceApprovalTransportError.notSent }
            throw error
        }
        var base = rendezvousBaseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        // The path can carry an opaque cursor that SubcFed has already
        // percent-encoded, so it is appended as text rather than as a path
        // component, which would encode it a second time.
        guard let url = URL(string: base + path) else { throw DeviceApprovalTransportError.notSent }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if provesAccountKey { request.asksForAccountKeyCertificate() }
        // The service offers adding a computer by code only to an app that says it. One that says it has to check that a computer in the
        // account can finish it: see `AccountRemovalOffers.canAddComputers`.
        request.setValue(AccountRemovalOffers.adding, forHTTPHeaderField: "CK-Device-Features")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await CortexKitServiceCall.data(
                for: request, over: session, delegate: removal == nil ? nil : NoLoginRedirects(), appTooOld: appTooOld,
                returnVersionRefusal: true)
        } catch let error as AppTooOldError {
            // Neither "not sent" nor "outcome unknown": the service answered
            // that it did nothing.
            throw error
        } catch {
            throw Self.deviceApprovalTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw DeviceApprovalTransportError.outcomeUnknown
        }
        let account = joining ? enrollmentStatusAccount : bearer.flatMap(Self.accountULID(fromDeviceToken:))
        await observeRemovalOffer(in: http, for: request, account: account, generation: generation)
        if http.statusCode == CortexKitServiceCall.tooOldStatus {
            if removal == nil { throw AppTooOldError() }
            return (data, http)
        }
        if observeAccountDeletion(status: http.statusCode, data: data, bearer: joining ? nil : bearer, generation: generation) {
            return (data, http)
        }
        try deletionGate.check(generation)
        // An expired bearer starts a renewal, as for every other call to
        // this service.
        await RendezvousService.observeRefusal(data: data, response: response)
        return (data, http)
    }

    @MainActor private func observeRemovalOffer(in response: HTTPURLResponse, for request: URLRequest,
                                                account: String?, generation: UUID) {
        guard let account, CrockfordULID.isCanonical(account), let path = request.url?.path(),
              response.url == request.url, let header = RemovalRules.routes?.featureHeader else { return }
        let kind: AccountRemovalOffers.Kind
        switch (request.httpMethod, path) {
        case ("GET", "/v1/device/record"): kind = .record
        case ("GET", "/v1/device/approvals"): kind = .approvals
        case ("GET", "/v1/device/removals"): kind = .removals
        case ("PUT", "/v1/device/capabilities"): kind = .capabilities
        case ("GET", _) where path.hasPrefix("/v1/device/enrollments/") && path.split(separator: "/").count == 4:
            kind = .enrollment
        default: return
        }
        // A reply from an old sign-in can finish while this app is already using another account.
        let installed = installedDeviceBearer().flatMap(Self.accountULID(fromDeviceToken:))
        guard installed == account || (kind == .enrollment && installed == nil) else { return }
        removalOfferStores.accountRemovalOffers.record(response.value(forHTTPHeaderField: header), kind: kind,
            scope: .init(account: account, generation: generation), gate: deletionGate)
    }

    /// Only failures that happen before any request byte is written count as
    /// not sent. A timeout or a dropped connection can come after the service
    /// received the request, so those are unknown.
    static func deviceApprovalTransportError(_ error: Error) -> DeviceApprovalTransportError {
        guard let urlError = error as? URLError else { return .outcomeUnknown }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .callIsActive, .badURL, .unsupportedURL,
             .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
             .clientCertificateRejected, .clientCertificateRequired:
            return .notSent
        default:
            return .outcomeUnknown
        }
    }
}

/// How a device-approval call failed, in the terms the phone acts on.
enum DeviceApprovalCallError: Error, Equatable {
    /// The service no longer understands this version of the app. It recorded
    /// nothing, and says nothing about the sign-in or the approval key.
    case appTooOld
    /// This phone holds no device token, so it can't call the service.
    case notSignedIn
    /// A read or a challenge request didn't get through. Nothing changed on
    /// the service, so it can be tried again.
    case unreachable
    /// The service refused, with a code from the route's closed list.
    case refused(DeviceApprovalRefusal)
    /// A reply broke the route's contract (an unknown member, a number where
    /// a decimal string belongs, a predecessor of the wrong shape, a changed
    /// context). Named by SubcFed's error code and field.
    case malformedReply(String)
    /// A decision may have reached the service and been recorded, but no
    /// readable answer came back. The caller may send the same bytes again or
    /// re-read the operation, but never signs a new decision for it.
    case outcomeUnknown
}

/// The phone's device-approval routes on the rendezvous service, as the
/// design's frozen route table (§14) lists them: the approvals list and its
/// action challenge, approve and cancel; the removals list, removal
/// challenges, authorize and cancel; the self-revoke challenge and proof; the
/// merge read, challenge and veto; and the action-key challenge and
/// registration. Plus the capability update that opts this phone in to
/// approval notices.
///
/// SubcFed builds every body and decodes every reply as a closed object: a
/// generation, version, sequence or time sent as a JSON number, a predecessor
/// of any shape but null or the three-member tuple, or an unknown member is
/// refused there. This type only adds the bearer, maps each refusal by its
/// status and code, and keeps "not sent" apart from "may have been recorded".
struct DeviceApprovalCalls: Sendable {
    let transport: any DeviceApprovalTransport
    let bearer: @Sendable () -> String?

    init(
        transport: any DeviceApprovalTransport = AccountClient(),
        bearer: @escaping @Sendable () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() }
    ) {
        self.transport = transport
        self.bearer = bearer
    }

    /// Removal lists are paged 50 at a time. A service that keeps handing out
    /// cursors can't hold the phone in a loop past this many pages.
    static let removalPageLimit = 40

    // MARK: Reads

    /// `GET /v1/device/approvals`: the account's pending enrollments.
    func pendingEnrollments() async throws -> [DeviceApprovalEnrollmentView] {
        switch try await read(DeviceApprovalRequests.approvals()) {
        case let .approvals(views, _): return views
        default: throw DeviceApprovalCallError.malformedReply("approvals")
        }
    }

    /// `GET /v1/device/removals`, every page: current removals and the
    /// retained finished ones.
    func removals() async throws -> [DeviceApprovalRemovalView] {
        var views: [DeviceApprovalRemovalView] = []
        var cursor: String?
        var usedCursors: Set<String> = []
        for _ in 0..<Self.removalPageLimit {
            switch try await read(DeviceApprovalRequests.removals(cursor: cursor)) {
            case let .removals(page, next):
                views += page
                // An empty page, no cursor or a cursor already used ends the list.
                guard let next, !page.isEmpty, usedCursors.insert(next).inserted else { return views }
                cursor = next
            default:
                throw DeviceApprovalCallError.malformedReply("removals")
            }
        }
        return views
    }

    /// `GET /v1/device/merges`: the account's held merges, decoded only by
    /// the library's strict decoder (unknown, missing or duplicate members
    /// and off-contract values all refuse). The reply's cursor is ignored
    /// until the service defines paging. A failed read throws, never an
    /// empty list, so the caller can't mistake a failure for "no pending
    /// merges".
    func mergeList() async throws -> [DeviceApprovalMergeView] {
        let request = DeviceApprovalRequests.mergeList()
        let reply: (body: Data, status: Int)
        do {
            reply = try await exchange(method: request.method, path: request.path, body: request.body)
        } catch let error as DeviceApprovalCallError {
            throw error
        } catch {
            throw DeviceApprovalCallError.unreachable
        }
        do {
            return try request.decodeReply(reply.body, statusCode: reply.status).merges
        } catch let error as DeviceApprovalMergeListError {
            if let refusal = error.refusal {
                throw DeviceApprovalCallError.refused(DeviceApprovalRefusal(refusal))
            }
            if let reason = error.reason { throw Self.malformed(reason) }
            throw DeviceApprovalCallError.malformedReply("merge_list")
        }
    }

    /// `GET /v1/device/merges/:id`.
    func merge(id: String) async throws -> DeviceApprovalMergeView {
        let request: DeviceApprovalReadRequest
        do {
            request = try DeviceApprovalRequests.mergeStatus(mergeID: id)
        } catch {
            throw Self.malformed(error)
        }
        switch try await read(request) {
        case let .merge(view): return view
        default: throw DeviceApprovalCallError.malformedReply("merge")
        }
    }

    private func read(_ request: DeviceApprovalReadRequest) async throws -> DeviceApprovalReadReply {
        let reply: (body: Data, status: Int)
        do {
            reply = try await exchange(method: request.method, path: request.path, body: request.body)
        } catch let error as DeviceApprovalCallError {
            throw error
        } catch {
            throw DeviceApprovalCallError.unreachable
        }
        let decoded: DeviceApprovalReadReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw Self.malformed(error)
        }
        if case let .refused(refusal) = decoded {
            throw DeviceApprovalCallError.refused(DeviceApprovalRefusal(refusal))
        }
        return decoded
    }

    // MARK: Challenges and decisions

    /// Posts a challenge request SubcFed built from the card the person saw,
    /// and returns the challenge after SubcFed checked it against that card.
    func challenge(_ request: DeviceApprovalChallengeRequest) async throws -> DeviceApprovalChallengeReply {
        let reply: (body: Data, status: Int)
        do {
            reply = try await exchange(method: request.method, path: request.path, body: request.body,
                                       authenticated: request.route != .selfRevoke)
        } catch let error as DeviceApprovalCallError {
            throw error
        } catch {
            // Issuing a challenge records no decision, so a lost reply only
            // costs another request.
            throw DeviceApprovalCallError.unreachable
        }
        let decoded: DeviceApprovalChallengeReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw Self.malformed(error)
        }
        if case let .refused(refusal) = decoded {
            throw DeviceApprovalCallError.refused(DeviceApprovalRefusal(refusal))
        }
        return decoded
    }

    /// Posts a signed decision exactly as SubcFed built it.
    ///
    /// Anything that leaves the decision's fate open becomes `outcomeUnknown`:
    /// a dropped connection after sending, a success reply that can't be read,
    /// or a failure reply that isn't one of the route's refusals (a proxy's
    /// error page, say).
    func decide(_ request: DeviceApprovalDecisionRequest) async throws -> DeviceApprovalSuccess {
        let reply: (body: Data, status: Int)
        do {
            reply = try await exchange(method: request.method, path: request.path, body: request.body,
                                       authenticated: request.route != .selfRevoke)
        } catch let error as DeviceApprovalCallError {
            throw error
        } catch DeviceApprovalTransportError.notSent {
            throw DeviceApprovalCallError.unreachable
        } catch {
            throw DeviceApprovalCallError.outcomeUnknown
        }
        let decoded: DeviceApprovalDecisionReply
        do {
            decoded = try request.decodeReply(reply.body, statusCode: reply.status)
        } catch {
            throw DeviceApprovalCallError.outcomeUnknown
        }
        switch decoded {
        case let .success(success): return success
        case let .refused(refusal):
            throw DeviceApprovalCallError.refused(DeviceApprovalRefusal(refusal, route: request.route))
        }
    }

    /// Sends one request with the device token. A refusal for an expired token
    /// records nothing, and the transport renews the token before it returns
    /// that refusal, so the request goes out once more with the new token.
    ///
    /// The self-revoke routes authenticate with the phone's own signature and
    /// take no token, so a phone whose token has expired can still remove itself.
    private func exchange(
        method: String, path: String, body: Data?, authenticated: Bool = true
    ) async throws -> (body: Data, status: Int) {
        func send(bearer: String?) async throws -> (body: Data, status: Int) {
            do {
                return try await transport.exchange(method: method, path: path, body: body, bearer: bearer)
            } catch is AppTooOldError {
                throw DeviceApprovalCallError.appTooOld
            }
        }
        guard authenticated else { return try await send(bearer: nil) }
        guard let held = bearer() else { throw DeviceApprovalCallError.notSignedIn }
        let reply = try await send(bearer: held)
        guard let renewed = renewedDeviceBearer(after: reply.status, body: reply.body, held: held, load: bearer) else { return reply }
        return try await send(bearer: renewed)
    }

    // MARK: Capabilities

    /// `PUT /v1/device/capabilities` with the body SubcFed built. Until the
    /// service holds `device-approval-v1` for this phone it sends no approval
    /// notices here.
    func updateCapabilities(_ update: DeviceCapabilitiesUpdate) async throws {
        let reply: (body: Data, status: Int)
        do {
            reply = try await exchange(method: DeviceCapabilitiesUpdate.method, path: DeviceCapabilitiesUpdate.path,
                                       body: update.body)
        } catch let error as DeviceApprovalCallError {
            throw error
        } catch {
            // Saying the same capabilities twice changes nothing, so a lost
            // reply is simply tried again later.
            throw DeviceApprovalCallError.unreachable
        }
        let decoded: DeviceCapabilitiesUpdateReply
        do {
            decoded = try update.decodeReply(reply.body, statusCode: reply.status)
        } catch is DeviceCapabilitiesUpdateTransportFault {
            // An unexpected status or malformed body confirms nothing. Retry
            // on the next refresh rather than recording an opt-in.
            throw DeviceApprovalCallError.unreachable
        }
        switch decoded {
        case .success: return
        case let .refused(refusal):
            throw DeviceApprovalCallError.refused(DeviceApprovalRefusal(
                status: refusal.statusCode, code: refusal.code.rawValue, retryAfterSeconds: nil))
        }
    }

    private static func malformed(_ error: Error) -> DeviceApprovalCallError {
        if let error = error as? DeviceApprovalError {
            return .malformedReply("\(error.code.rawValue):\(error.field)")
        }
        return .malformedReply(String(describing: error))
    }
}

private func renewedDeviceBearer(after status: Int, body: Data, held: String, load: () -> String?) -> String? {
    guard status == 401, let refusal = try? JSONDecoder().decode(DeviceTokenRenewalRefusal.self, from: body),
          refusal.error == "device_token_expired", let renewed = load(), renewed != held else { return nil }
    return renewed
}

extension AccountClient {
    enum OtherRemovalRequest { case ask, send }

    /// The removal crate writes the request and reads the reply. Except for token
    /// renewal, transport doesn't interpret its bytes or the removal headers.
    func removeOther(_ operation: OtherRemovalRequest, body: String, scope: AccountRemovalOffers.Scope) async -> RemovalRules.Came {
        guard let routes = RemovalRules.routes else { return .notSent }
        let path = operation == .ask ? routes.askPath : routes.sendPath
        do {
            let (data, reply) = try await deviceExchangeRenewing(method: "POST", path: path, body: Data(body.utf8), scope: scope)
            guard let status = UInt16(exactly: reply.statusCode) else { return .lost }
            let headers = routes.headers.compactMap { name in reply.value(forHTTPHeaderField: name).map { (name, $0) } }
            return .reply(status: status, body: data, headers: Dictionary(uniqueKeysWithValues: headers))
        } catch DeviceApprovalTransportError.notSent {
            return .notSent
        } catch is AppTooOldError {
            // The service already refused this app version on this route, so the transport didn't send another request.
            return .notSent
        } catch {
            return .lost
        }
    }

    /// For the account of `scope` only, and once more when the pass has expired: that refusal records nothing, and the transport has renewed
    /// the pass by then.
    func deviceExchangeRenewing(method: String, path: String, body: Data?,
                                scope: AccountRemovalOffers.Scope) async throws -> (Data, HTTPURLResponse) {
        guard let held = installedDeviceBearer() else { throw DeviceApprovalTransportError.notSent }
        func send(_ bearer: String) async throws -> (Data, HTTPURLResponse) {
            try await deviceExchange(method: method, path: path, body: body, bearer: bearer, removal: scope)
        }
        let (data, reply) = try await send(held)
        guard let renewed = renewedDeviceBearer(after: reply.statusCode, body: data, held: held, load: installedDeviceBearer) else { return (data, reply) }
        return try await send(renewed)
    }

    var removalScope: AccountRemovalOffers.Scope? {
        guard let token = installedDeviceBearer(), let account = Self.accountULID(fromDeviceToken: token),
              CrockfordULID.isCanonical(account), let generation = try? deletionGate.activeGeneration(),
              deletionGate.allowsCredential(accountID: account) else { return nil }
        return .init(account: account, generation: generation)
    }
}
