import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

extension StoredFedSettingsTests {
    // Cross-language known-answer vector for the rdv-v1 dual-PoP enrollment proof,
    // vendored from subc-federation crates/fed-core/tests/rdv_wire.rs
    // (dual_pop_known_answer_vectors_match_expected_bytes). This is the byte-exact
    // gate: if any of the five derived values drifts (public keys, canonical JSON,
    // context hash, Ed25519 signature, X25519 HMAC proof), live enrollment WILL
    // fail closed — run this before any change to EnrollmentCrypto.
    @Suite struct EnrollmentCryptoTests {
        private static let x25519PrivateHex =
            "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"
        private static let expectedX25519PublicHex =
            "07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c"
        private static let ed25519SeedHex =
            "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf"
        private static let expectedEd25519PublicHex =
            "4fd099ccd47d7893dfe9ec24414ecb0d9b5420232aad30d91c465be33cbe65c4"

        private static let expectedCanonical =
            #"{"account_id":"acct-demo","challenge_id":"01J4K9M3T2D0RZ1P1A9P7D6V5Q","device_name":"laptop","domain":"rdv-v1/enroll","ed25519_pubkey_hex":"4fd099ccd47d7893dfe9ec24414ecb0d9b5420232aad30d91c465be33cbe65c4","nonce":"5555555555555555555555555555555555555555555555555555555555555555","platform":"macos","server_eph_x25519_pubkey":"3333333333333333333333333333333333333333333333333333333333333333","x25519_pubkey_hex":"07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c"}"#
        private static let expectedContextHashHex =
            "743621931ba7054c76060412028cedb2f99397bbb03c7e1e1a47b88dfeb87321"
        private static let expectedEd25519SignatureHex =
            "cf04afa2fb90a10249f230bae2318a2fa0eeddb5f617b9dc354a93150f3d9285952f8a9bd291207ee6c69e4b90c3ed4a85d3144b7014ac06ac315caf2088b906"
        private static let expectedX25519ProofHex =
            "0c0288c76bff07223a8bf17cb41c4a6653dd3415bf08d1191870d579ac3f9270"

        @Test func dualPopKnownAnswerVectorMatchesExpectedBytes() throws {
            let x25519Private = try Curve25519.KeyAgreement.PrivateKey(
                rawRepresentation: #require(HexEncoding.decode(Self.x25519PrivateHex)))
            let ed25519Private = try Curve25519.Signing.PrivateKey(
                rawRepresentation: #require(HexEncoding.decode(Self.ed25519SeedHex)))

            // Derived public keys must match the vector before anything else: a
            // mismatch here means the key handling itself is wrong.
            #expect(HexEncoding.encode(x25519Private.publicKey.rawRepresentation)
                == Self.expectedX25519PublicHex)
            #expect(HexEncoding.encode(ed25519Private.publicKey.rawRepresentation)
                == Self.expectedEd25519PublicHex)

            let context = EnrollmentCrypto.EnrollContext(
                accountID: "acct-demo",
                challengeID: "01J4K9M3T2D0RZ1P1A9P7D6V5Q",
                deviceName: "laptop",
                ed25519PublicKeyHex: Self.expectedEd25519PublicHex,
                nonceHex: String(repeating: "55", count: 32),
                platform: "macos",
                // nil, and that is the assertion: the vendored vector was minted
                // before sealing keys existed, so a context without one must still
                // produce the same canonical bytes. Absent has to mean absent from
                // the bytes rather than present-and-empty.
                pushSealPublicKeyHex: nil,
                serverEphemeralX25519PublicKeyHex: String(repeating: "33", count: 32),
                x25519PublicKeyHex: Self.expectedX25519PublicHex)

            let proofs = try EnrollmentCrypto.proofs(
                context: context,
                x25519PrivateKey: x25519Private,
                ed25519PrivateKey: ed25519Private)

            #expect(String(data: proofs.canonicalContext, encoding: .utf8) == Self.expectedCanonical)
            #expect(proofs.contextHashHex == Self.expectedContextHashHex)
            #expect(proofs.x25519ProofHex == Self.expectedX25519ProofHex)

            // CryptoKit's Ed25519 signing is randomized (a fresh nonce per call),
            // so our signature bytes legitimately differ from the vector's
            // deterministic-RFC8032 bytes. The server VERIFIES rather than
            // byte-compares, so the interoperable assertions are: our signature
            // verifies over the hash, and the vector's signature does too (proving
            // both sides sign the same bytes with the same key).
            let publicKey = ed25519Private.publicKey
            let producedSignature = try #require(HexEncoding.decode(proofs.ed25519SignatureHex))
            let vectorSignature = try #require(HexEncoding.decode(Self.expectedEd25519SignatureHex))
            let hash = try #require(HexEncoding.decode(Self.expectedContextHashHex))
            #expect(producedSignature.count == 64)
            #expect(publicKey.isValidSignature(producedSignature, for: hash))
            #expect(publicKey.isValidSignature(vectorSignature, for: hash))

            // Negative controls: a single flipped bit in the hash or the signature
            // must reject. Without these, a stub verifier that returns true for
            // everything would pass the positive assertions above.
            var flippedHash = hash
            flippedHash[0] ^= 0x01
            #expect(!publicKey.isValidSignature(producedSignature, for: flippedHash))
            var flippedSignature = producedSignature
            flippedSignature[0] ^= 0x01
            #expect(!publicKey.isValidSignature(flippedSignature, for: hash))
        }

        private func outcome(_ json: String) throws -> AccountClient.EnrollmentOutcome {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(AccountClient.EnrollmentOutcome.self, from: Data(json.utf8))
        }

        @Test func registrySnapshotValidationFailsClosed() throws {
            func snapshot(_ json: String) throws -> JSONValue? {
                try outcome(#"{"device_token":"t","registry_snapshot":"# + json + "}").registrySnapshot
            }
            // The documented shape passes. No pin is supplied, so this is the
            // first-enrollment path: shape is the whole check and a garbage
            // signature is admitted on purpose — there is no independent key to
            // verify it against yet (the key arrives beside this very snapshot).
            try AccountClient.validateRegistrySnapshot(try snapshot(
                #"{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}"#))

            // A string payload is protocol drift, never forward compatibility.
            #expect(throws: (any Error).self) {
                try AccountClient.validateRegistrySnapshot(try snapshot(#"{"type":"signed","key_id":"k1","sig_hex":"ab","payload":"opaque"}"#))
            }

            // Unsigned envelope fails closed.
            #expect(throws: (any Error).self) {
                try AccountClient.validateRegistrySnapshot(try snapshot(#"{"type":"other","payload":{"type":"registry_snapshot","devices":[]}}"#))
            }

            // Absent snapshot fails closed.
            #expect(throws: (any Error).self) {
                try AccountClient.validateRegistrySnapshot(nil)
            }

            // With an independently-pinned key the signature IS checked: the same
            // garbage signature that passed shape-only above is now refused.
            #expect(throws: (any Error).self) {
                try AccountClient.validateRegistrySnapshot(
                    try snapshot(#"{"type":"signed","key_id":"fed-cloud-v1-test","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}"#),
                    pin: snapshotPin)
            }

            // And a snapshot genuinely signed by the pinned key verifies.
            try AccountClient.validateRegistrySnapshot(try signedSnapshot(), pin: snapshotPin)
        }

        /// The orphan-token regression: a committed device_token must be persisted
        /// even when the registry snapshot is unusable — a future/invalid snapshot
        /// shape degrades to needs-snapshot-sync, never a discarded credential.
        @Test func tokenPersistsEvenWhenSnapshotShapeIsInvalid() throws {
            let bad = try outcome(
                #"{"device_token":"tok-v2","token_expires_at_ms":"999","registry_snapshot":{"type":"signed","key_id":"k1","sig_hex":"ab","payload":"future-string-shape"}}"#)
            var persisted: [String] = []
            let completion = try AccountClient.complete(bad) { persisted.append($0) }
            #expect(persisted == ["tok-v2"])
            guard case .enrolledNeedsSnapshotSync = completion else {
                Issue.record("expected needs-snapshot-sync, got \(completion)")
                return
            }

            // And the clean shape persists AND completes fully. No pin is passed,
            // so this is the first-enrollment (shape-only) path: the garbage
            // signature is admitted on purpose here — see the pin-aware tests below
            // for the case where an independent key exists and the sig must verify.
            let good = try outcome(
                #"{"device_token":"tok-clean","registry_snapshot":{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}}"#)
            var persistedClean: [String] = []
            let cleanCompletion = try AccountClient.complete(good) { persistedClean.append($0) }
            #expect(persistedClean == ["tok-clean"])
            guard case .enrolled = cleanCompletion else {
                Issue.record("expected clean enrollment, got \(cleanCompletion)")
                return
            }
        }

        /// A 2xx reply without a nonempty device_token is protocol failure: no
        /// custody, no completion — even with a perfectly valid signed snapshot.
        @Test func missingOrEmptyTokenFailsClosedDespiteValidSnapshot() throws {
            let validSnapshot =
                #"{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}"#
            let replies = [
                #"{"registry_snapshot":"# + validSnapshot + "}",                          // absent
                #"{"device_token":null,"registry_snapshot":"# + validSnapshot + "}",     // null
                #"{"device_token":"","registry_snapshot":"# + validSnapshot + "}",       // empty
            ]
            for reply in replies {
                let decoded = try outcome(reply)
                var persistCalls = 0
                #expect(throws: (any Error).self) {
                    _ = try AccountClient.complete(decoded) { _ in persistCalls += 1 }
                }
                #expect(persistCalls == 0)
            }
        }

        /// Custody failure is a hard failure: a persistence throw propagates — even
        /// with a perfectly valid snapshot — so no enrolled-ish state can ever be
        /// claimed over an unproven Keychain write.
        @Test func persistenceFailureIsNeverMaskedByAValidSnapshot() throws {
            let good = try outcome(
                #"{"device_token":"tok-x","registry_snapshot":{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}}"#)
            #expect(throws: DeviceTokenStoreError.self) {
                _ = try AccountClient.complete(good) { _ in
                    throw DeviceTokenStoreError.writeFailed(-34018)
                }
            }
        }

        /// Drives the store through a scripted Keychain backing, covering every
        /// status path it can take.
        ///
        /// Updating before adding matters because the obvious spelling — delete,
        /// then add — leaves a window with no token stored at all, and a crash or
        /// a failed add inside it loses the device's only credential. Adding only
        /// on not-found, failing loudly on any other status, and reading the token
        /// back are what turn "the call returned" into evidence that the token is
        /// actually in the Keychain.
        @Test func tokenStoreProvesCustodyThroughEveryStatusPath() throws {
            final class ScriptedBacking: TokenKeychainBacking, @unchecked Sendable {
                var updateStatus: OSStatus = errSecSuccess
                var addStatus: OSStatus = errSecSuccess
                var stored: Data?
                var readOverride: Data??
                private(set) var addCalls = 0

                func update(_ data: Data) -> OSStatus {
                    if updateStatus == errSecSuccess { stored = data }
                    return updateStatus
                }
                func add(_ data: Data) -> OSStatus {
                    addCalls += 1
                    if addStatus == errSecSuccess { stored = data }
                    return addStatus
                }
                func read() -> Data? {
                    if let readOverride { return readOverride }
                    return stored
                }
            }

            // Update-in-place success: no add attempted.
            let updating = ScriptedBacking()
            updating.stored = Data("old-token".utf8)
            try DeviceTokenStore(backing: updating).store("new-token")
            #expect(updating.addCalls == 0)
            #expect(updating.stored == Data("new-token".utf8))

            // Not-found falls through to add.
            let adding = ScriptedBacking()
            adding.updateStatus = errSecItemNotFound
            try DeviceTokenStore(backing: adding).store("fresh")
            #expect(adding.addCalls == 1)

            // Any other update status is a typed failure — and the existing item
            // is untouched (the store has no delete path at all).
            let failing = ScriptedBacking()
            failing.stored = Data("live-bearer".utf8)
            failing.updateStatus = errSecInteractionNotAllowed
            #expect(throws: DeviceTokenStoreError.writeFailed(errSecInteractionNotAllowed)) {
                try DeviceTokenStore(backing: failing).store("replacement")
            }
            #expect(failing.stored == Data("live-bearer".utf8))
            #expect(failing.addCalls == 0)

            // Add failure after not-found is a typed failure too.
            let addFailing = ScriptedBacking()
            addFailing.updateStatus = errSecItemNotFound
            addFailing.addStatus = errSecDuplicateItem
            #expect(throws: DeviceTokenStoreError.writeFailed(errSecDuplicateItem)) {
                try DeviceTokenStore(backing: addFailing).store("t")
            }

            // Read-back mismatch refuses success even when the write reported OK.
            let lying = ScriptedBacking()
            lying.readOverride = Data("different-bytes".utf8)
            #expect(throws: DeviceTokenStoreError.readbackFailed) {
                try DeviceTokenStore(backing: lying).store("expected-bytes")
            }
        }

        @Test func accountIDComesFromJWTSubClaim() throws {
            // Matching sub and account_id resolves; a disagreement is refused.
            func jwt(claims: [String: Any]) throws -> String {
                let payload = try JSONSerialization.data(withJSONObject: claims)
                let base64 = payload.base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
                return "eyJhbGciOiJFZERTQSJ9.\(base64).c2ln"
            }
            let good = try jwt(claims: ["sub": "01JACCT", "account_id": "01JACCT"])
            #expect(try AccountClient.accountID(fromJWT: good) == "01JACCT")

            let mismatched = try jwt(claims: ["sub": "01JACCT", "account_id": "01JOTHER"])
            #expect(throws: (any Error).self) {
                _ = try AccountClient.accountID(fromJWT: mismatched)
            }
            #expect(throws: (any Error).self) {
                _ = try AccountClient.accountID(fromJWT: "not-a-jwt")
            }
        }

        @Test func ed25519SignatureVerifiesOverTheHashNotTheJSON() throws {
            // Guards the "sign the 32-byte hash itself" rule: verifying the vector
            // signature against the canonical JSON must FAIL, against the hash must
            // pass. This catches the classic sign-the-wrong-bytes regression.
            let publicKey = try Curve25519.Signing.PublicKey(
                rawRepresentation: #require(HexEncoding.decode(Self.expectedEd25519PublicHex)))
            let signature = try #require(HexEncoding.decode(Self.expectedEd25519SignatureHex))
            let hash = try #require(HexEncoding.decode(Self.expectedContextHashHex))
            let canonical = Data(Self.expectedCanonical.utf8)

            #expect(publicKey.isValidSignature(signature, for: hash))
            #expect(!publicKey.isValidSignature(signature, for: canonical))
        }

        @Test func escapingCoversQuotesBackslashesAndControls() throws {
            // The canonicalizer only meets exotic strings via device_name (user
            // input). Assert the escaping path renders them as standard JSON so
            // the server-side canonical compare cannot diverge on a fancy name.
            let x25519Private = Curve25519.KeyAgreement.PrivateKey()
            let ed25519Private = Curve25519.Signing.PrivateKey()
            let context = EnrollmentCrypto.EnrollContext(
                accountID: "acct-demo",
                challengeID: "c",
                deviceName: "Robin's \"iPhone\"\\ \n\ttest",
                ed25519PublicKeyHex: "ab",
                nonceHex: "cd",
                platform: "ios",
                pushSealPublicKeyHex: nil,
                serverEphemeralX25519PublicKeyHex: String(repeating: "33", count: 32),
                x25519PublicKeyHex: "ef")

            let proofs = try EnrollmentCrypto.proofs(
                context: context,
                x25519PrivateKey: x25519Private,
                ed25519PrivateKey: ed25519Private)
            let json = try #require(String(data: proofs.canonicalContext, encoding: .utf8))
            #expect(json.contains(#""device_name":"Robin's \"iPhone\"\\ \n\ttest""#))

            // The canonical bytes must still parse as standard JSON.
            let parsed = try JSONSerialization.jsonObject(with: proofs.canonicalContext) as? [String: String]
            #expect(parsed?["device_name"] == "Robin's \"iPhone\"\\ \n\ttest")
        }

        // MARK: Registry-snapshot signature verification
        //
        // The snapshot the enroll reply carries is signed by the account key. On a
        // RE-enrollment a key pinned by the previous enrollment exists beforehand,
        // so the signature can — and must — be checked against it. These tests mint
        // real signatures with a known seed (the same one DeviceRecordVerifierTests
        // uses, so the pinned pubkey is known) rather than hardcoding bytes.

        /// Seed whose public key is the pinned account key below.
        private static let snapshotSigningSeed = Data(repeating: 7, count: 32)
        private static let snapshotKeyID = "fed-cloud-v1-test"

        /// The independently-pinned account key a previous enrollment would have
        /// stored: the public half of the signing seed, under the snapshot key id.
        private var snapshotPin: DeviceRecordVerifier.SigningKeyPin {
            let key = try! Curve25519.Signing.PrivateKey(rawRepresentation: Self.snapshotSigningSeed)
            return DeviceRecordVerifier.SigningKeyPin(
                keyID: Self.snapshotKeyID,
                ed25519PublicKey: key.publicKey.rawRepresentation)
        }

        /// A registry snapshot payload in the documented shape.
        private func snapshotPayload() -> [String: JSONValue] {
            ["type": .string("registry_snapshot"), "devices": .array([])]
        }

        /// Mints a signed registry snapshot envelope over the payload, using the
        /// same construction the verifier checks (canonical JSON -> SHA-256 ->
        /// Ed25519). `tamper` flips a signature byte to forge it; `keyID` can claim
        /// a different key to simulate a rotation.
        private func signedSnapshot(
            keyID: String = snapshotKeyID,
            payload: [String: JSONValue]? = nil,
            tamper: Bool = false
        ) throws -> JSONValue {
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Self.snapshotSigningSeed)
            let body = payload ?? snapshotPayload()
            let digest = Data(SHA256.hash(data: Data(DeviceRecordVerifier.canonicalJSON(body).utf8)))
            var signature = Data(try key.signature(for: digest))
            if tamper { signature[0] ^= 0x01 }
            return .object([
                "type": .string("signed"),
                "key_id": .string(keyID),
                "alg": .string("EdDSA"),
                "sig_hex": .string(HexEncoding.encode(signature)),
                "payload": .object(body),
            ])
        }

        /// Builds an enroll reply carrying the given snapshot, for driving complete().
        private func outcomeWithSnapshot(_ snapshot: JSONValue, token: String = "tok") -> AccountClient.EnrollmentOutcome {
            AccountClient.EnrollmentOutcome(
                deviceToken: token,
                tokenExpiresAtMs: nil,
                accountSigningKey: nil,
                registrySnapshot: snapshot)
        }

        @Test func snapshotSignatureVerifiesAgainstAPinnedKey() throws {
            // A snapshot genuinely signed by the pinned key verifies (no throw).
            try AccountClient.validateRegistrySnapshot(try signedSnapshot(), pin: snapshotPin)

            // And through complete(), against the pinned key, it is a fully clean
            // enrollment (the signature verifies, so no degrade).
            let completion = try AccountClient.complete(
                outcomeWithSnapshot(try signedSnapshot(), token: "tok-valid"),
                persistToken: { _ in },
                pin: snapshotPin)
            guard case .enrolled = completion else {
                Issue.record("expected clean enrollment, got \(completion)")
                return
            }
        }

        @Test func forgedSnapshotSignatureDegradesAgainstAPinnedKey() throws {
            let forged = try signedSnapshot(tamper: true)
            // The rule: a forged signature against the pinned key is refused.
            #expect(throws: (any Error).self) {
                try AccountClient.validateRegistrySnapshot(forged, pin: snapshotPin)
            }
            // The call site: through complete() the token is STILL persisted
            // (custody first) but the completion degrades — it never fails the
            // enrollment and never reports clean.
            var persisted: [String] = []
            let completion = try AccountClient.complete(
                outcomeWithSnapshot(forged, token: "tok-forged"),
                persistToken: { persisted.append($0) },
                pin: snapshotPin)
            #expect(persisted == ["tok-forged"])
            guard case .enrolledNeedsSnapshotSync = completion else {
                Issue.record("expected needs-snapshot-sync, got \(completion)")
                return
            }
        }

        @Test func snapshotKeyRotationDegradesRatherThanFailing() throws {
            // Signed by the same key but claiming a NEW key id: a rotation, not a
            // forgery. The pinned key is stale, so the snapshot is unvouched and
            // complete() degrades to needs-snapshot-sync instead of failing.
            let rotated = try signedSnapshot(keyID: "fed-cloud-v2-rotated")
            var persisted: [String] = []
            let completion = try AccountClient.complete(
                outcomeWithSnapshot(rotated, token: "tok-rot"),
                persistToken: { persisted.append($0) },
                pin: snapshotPin)
            #expect(persisted == ["tok-rot"])
            guard case .enrolledNeedsSnapshotSync = completion else {
                Issue.record("rotation must degrade, not fail enrollment; got \(completion)")
                return
            }
        }

        @Test func snapshotCompletesCleanOnShapeAloneWithoutAPin() throws {
            // First enrollment: no independent pin, so a garbage signature on a
            // well-shaped snapshot still completes clean (shape-only). This is the
            // contract the forged-signature test above must NOT break.
            let garbage = try outcome(
                #"{"device_token":"tok-nopin","registry_snapshot":{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","devices":[]}}}"#)
            var persisted: [String] = []
            let completion = try AccountClient.complete(garbage) { persisted.append($0) }
            #expect(persisted == ["tok-nopin"])
            guard case .enrolled = completion else {
                Issue.record("expected clean enrollment without a pin, got \(completion)")
                return
            }
        }

        @Test func independentSigningPinReadsThePersistedPin() throws {
            // Guards the CALL SITE: enroll() reads the pin to verify against via
            // this helper. It must be nil when nothing is pinned (first enrollment)
            // and round-trip a pin a previous enrollment stored.
            let before = FedSettings.load()
            defer { before.save() }

            FedSettings().save()
            #expect(AccountClient.independentSigningPin() == nil)

            var pinned = FedSettings()
            pinned.accountKeyId = Self.snapshotKeyID
            pinned.accountSigningPubkeyHex = HexEncoding.encode(snapshotPin.ed25519PublicKey)
            pinned.save()
            let read = try #require(AccountClient.independentSigningPin())
            #expect(read == snapshotPin)
        }
    }
}


/// The snapshot signature is only meaningful if it is checked against a key that
/// existed BEFORE the reply carrying the signature.
///
/// `enroll()` reads the previously pinned key and only afterwards persists the
/// key from this reply. Reversed, verification would check the reply against its
/// own key: anyone able to forge the snapshot forges the key beside it, and the
/// check would pass while proving nothing — worse than no check, because it
/// reads as verification.
///
/// Every unit test of the verification itself passes under that reversal, since
/// each one supplies the pin directly. The ordering lives in an instance method
/// that performs the enrollment round trip, which no unit test can drive, so
/// this reads the source — the same approach as the navigation and relay-backoff
/// call-site guards, and for the same reason.
struct SnapshotVerificationOrderingTests {

    /// The pin must be read before this reply's key replaces it.
    @Test func thePinIsReadBeforeTheReplysOwnKeyOverwritesIt() throws {
        let body = try enrollBody()

        let read = try #require(
            body.range(of: "independentSigningPin()"),
            "enroll() no longer reads a previously pinned key")
        let overwrite = try #require(
            body.range(of: "persistSigningKeyPin(from:"),
            "enroll() no longer persists the reply's signing key")

        #expect(read.lowerBound < overwrite.lowerBound, """
            enroll() persists this reply's signing key before reading the pin, so \
            the snapshot would be verified against the key that arrived with it
            """)
    }

    /// The scan must be reading the real method. A range that silently resolved
    /// to nothing would leave the check above comparing positions in an empty
    /// string.
    @Test func theScanReachesTheEnrollmentMethod() throws {
        let body = try enrollBody()

        #expect(body.count > 400, "expected the enroll body, read \(body.count) characters")
        #expect(body.contains("challengeAndProofs"), "expected the enrollment round trip")
        #expect(body.contains("Self.complete("), "expected the completion call")
    }

    /// The text of `enroll(`, from its declaration to the next declaration.
    private func enrollBody() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Enrollment/AccountClient.swift")
        let source = try String(contentsOf: path, encoding: .utf8)

        let start = try #require(
            source.range(of: "func enroll("), "enroll( not found — renamed? this guard is now blind")
        let rest = source[start.upperBound...]
        guard let next = rest.range(of: "\n    /// Persists the account signing-key pin") else {
            return String(rest)
        }
        return String(rest[..<next.lowerBound])
    }
}

/// The enrollment reply once carried a cursor-inert `server_seq` that the
/// account plane has since retired from the wire. Nothing on the phone reads
/// it, so nothing on the phone may validate it either.
struct RegistrySnapshotRetiredFieldTests {

    /// A stray `server_seq` — any value at all — is ignored, never refused.
    ///
    /// This pins that no shape check for the retired field survived: a validator
    /// that still inspected it would turn a harmless leftover on some older
    /// emitter into a failed enrollment for a field the contract says to ignore.
    @Test func aStrayRetiredSequenceFieldIsIgnored() throws {
        for value in [#""not-a-number""#, "null", #""3""#, "[]"] {
            try AccountClient.validateRegistrySnapshot(try snapshot(
                #"{"type":"signed","key_id":"k1","sig_hex":"ab","payload":{"type":"registry_snapshot","server_seq":"# + value + #","devices":[]}}"#))
        }
    }

    /// Decodes through the SAME path enrollment uses, so the fixture cannot encode a
    /// shape the real reply could never produce.
    private func snapshot(_ json: String) throws -> JSONValue {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let outcome = try decoder.decode(
            AccountClient.EnrollmentOutcome.self,
            from: Data((#"{"device_token":"t","registry_snapshot":"# + json + "}").utf8))
        return try #require(outcome.registrySnapshot)
    }
}
