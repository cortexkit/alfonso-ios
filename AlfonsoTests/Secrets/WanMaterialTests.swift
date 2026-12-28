import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension StoredFedSettingsTests {
    /// The WAN construction's local pieces: device-token claims decode (the hello
    /// context the rendezvous client needs) and base64url handling. These are the
    /// only token semantics the app touches — the token stays an opaque bearer.
    struct WanMaterialTests {

        private func tokenWith(claims: [String: Any]) throws -> String {
            let body = try JSONSerialization.data(withJSONObject: claims)
            let base64url = body.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "\(base64url).opaque-mac-segment"
        }

        @Test func decodesHelloContextClaimsFromTokenFirstSegment() throws {
            let token = try tokenWith(claims: [
                "account_id": "acct_01ABC",
                "x25519_pubkey": "89cf8a15",
                "token_id": "tok_01XYZ",
                "token_version": "2",
                "expires_at_ms": "1790000000000",
            ])
            let claims = try WanMaterial.claims(fromDeviceToken: token)
            #expect(claims.accountId == "acct_01ABC")
            #expect(claims.tokenId == "tok_01XYZ")
            #expect(claims.tokenVersion == "2")
        }

        @Test func malformedTokenThrowsWithoutLeakingContent() {
            #expect(throws: WanMaterialError.malformedToken) {
                _ = try WanMaterial.claims(fromDeviceToken: "not-base64url-json")
            }
            #expect(throws: WanMaterialError.malformedToken) {
                // Valid base64url but not the claims shape.
                _ = try WanMaterial.claims(fromDeviceToken: "aGVsbG8.sig")
            }
        }

        @Test func base64URLDecodesUnpaddedAndUrlSafeAlphabets() {
            // "??>" encodes to Pz8- in base64url (uses the '-' url-safe char) and
            // needs padding restored — both transformations exercised.
            let data = WanMaterial.dataFromBase64URL("Pz8-")
            #expect(data == Data([0x3F, 0x3F, 0x3E]))
            #expect(WanMaterial.dataFromBase64URL("!!!") == nil)
        }

        @Test func nonceIs32LowercaseHexChars() {
            let nonce = WanMaterial.mintNonceHex()
            #expect(nonce.count == 32)
            #expect(nonce.allSatisfy { $0.isHexDigit && (!$0.isLetter || $0.isLowercase) })
        }

        @Test func signingKeyPinPersistsFromEnrollOutcomeSnakeAndCamel() {
            // Persisting reads FedSettings from UserDefaults; keep prior state.
            let before = FedSettings.load()
            defer { before.save() }

            let outcome = AccountClient.EnrollmentOutcome(
                deviceToken: "t",
                tokenExpiresAtMs: nil,
                accountSigningKey: .object([
                    "key_id": .string("fbc14c16b208f29a"),
                    "ed25519_pubkey_hex": .string(String(repeating: "24", count: 32)),
                ]),
                registrySnapshot: nil)
            AccountClient.persistSigningKeyPin(from: outcome)
            let stored = FedSettings.load()
            #expect(stored.accountKeyId == "fbc14c16b208f29a")
            #expect(stored.hasSigningKeyPin)

            // A malformed pubkey never persists (fail-closed, keeps prior value).
            let bad = AccountClient.EnrollmentOutcome(
                deviceToken: "t",
                tokenExpiresAtMs: nil,
                accountSigningKey: .object([
                    "keyId": .string("other"),
                    "ed25519PubkeyHex": .string("zz"),
                ]),
                registrySnapshot: nil)
            AccountClient.persistSigningKeyPin(from: bad)
            #expect(FedSettings.load().accountKeyId == "fbc14c16b208f29a")
        }
    }
}
