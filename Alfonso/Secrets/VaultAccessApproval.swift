import Foundation

enum VaultAccessApproval {
    static let tag = "ck-vault-access-envelope/v1"

    enum Fault: Error { case invalidEnvelope, invalidSignature }

    struct Signed: Sendable {
        let envelope: Data
        let signature: Data
        let issuedAtMillis: Int64

        fileprivate init(envelope: Data, signature: Data, issuedAtMillis: Int64) {
            self.envelope = envelope
            self.signature = signature
            self.issuedAtMillis = issuedAtMillis
        }

        var params: [String: any Sendable] {
            ["envelope_b64url": Base64URL.encode(envelope), "signature_b64url": Base64URL.encode(signature)]
        }
    }

    static func envelope(for statement: VaultAccessStatement, fingerprint: String, issuedAtMillis: Int64) throws -> Data {
        guard fingerprint.range(of: "\\A[0-9a-f]{32}\\z", options: .regularExpression) != nil,
              (statement.issuedAtMillis..<statement.expiresAtMillis).contains(issuedAtMillis),
              let bytes = SecretCanonicalJSON.encode([
                  "v": tag, "request_id": statement.requestID, "statement_sha256": statement.statementSHA256,
                  "decision": "allow", "device_fingerprint": fingerprint, "issued_at_ms": issuedAtMillis,
              ])
        else { throw Fault.invalidEnvelope }
        return bytes
    }

    static func sign(_ statement: VaultAccessStatement, fingerprint: String, issuedAtMillis: Int64,
                     keys: SecretPhoneKeys, reason: String) async throws -> Signed {
        let envelope = try envelope(for: statement, fingerprint: fingerprint, issuedAtMillis: issuedAtMillis)
        let signature = try await keys.approval.sign(envelope, reason: reason)
        guard SecretSignature.isValid(signature, for: envelope, publicKey: try keys.approvalPublicKey())
        else { throw Fault.invalidSignature }
        return Signed(envelope: envelope, signature: signature, issuedAtMillis: issuedAtMillis)
    }
}
