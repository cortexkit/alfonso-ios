import Foundation

/// Reuses the registered agent-secrets approval key and its per-signature Face ID
/// gate. The signer itself cannot make a key; its session may prepare and
/// register this phone's shared approval key before asking for Face ID.
struct ManifestBindingApproval {
    static let envelopeTag = "ck-manifest-binding-envelope/v1"
    static let reason = "Let the bot work on this repository"

    let keys: SecretPhoneKeys
    let deviceFingerprint: String
    let clock: @Sendable () -> Int64

    struct Signed: Sendable {
        let envelope: Data
        let signature: Data

        var params: [String: any Sendable] {
            ["envelope_b64url": Base64URL.encode(envelope), "signature_b64url": Base64URL.encode(signature)]
        }

        fileprivate init(envelope: Data, signature: Data) {
            self.envelope = envelope
            self.signature = signature
        }
    }

    /// Only allow has a wire form. A decline never signs and never calls the vault.
    func allow(_ statement: ManifestBindingStatement) async throws -> Signed {
        let issuedAt = clock()
        guard issuedAt >= 0, issuedAt <= 9_007_199_254_740_991,
              deviceFingerprint.range(of: "\\A[0-9a-f]{32}\\z", options: .regularExpression) != nil
        else { throw ManifestBindingFault.invalid("envelope") }
        guard issuedAt < statement.expiresAtMillis else { throw ManifestBindingFault.expired }
        let object: [String: Any] = [
            "v": Self.envelopeTag, "proposal_id": statement.proposalID,
            "statement_sha256": statement.statementSHA256, "decision": "allow",
            "device_fingerprint": deviceFingerprint, "issued_at_ms": issuedAt,
        ]
        guard let bytes = SecretCanonicalJSON.encode(object) else { throw ManifestBindingFault.nonCanonical }
        let signature = try await keys.approval.sign(bytes, reason: Self.reason)
        guard SecretSignature.isValid(signature, for: bytes, publicKey: try keys.approvalPublicKey())
        else { throw ManifestBindingFault.invalid("signature") }
        return Signed(envelope: bytes, signature: signature)
    }
}
