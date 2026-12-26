import CryptoKit
import Foundation
import Security

enum RecoveryPasskeyPhoneSeal {
    static let version = "ck-vault-recovery-passkey-envelope/v1"
    enum Invalid: Error { case payload, envelope, signature, randomness }

    struct Payload: Equatable, Sendable {
        let credentialID: Data
        let kemCiphertext: Data
        let sealedPRF: Data

        init(credentialID: Data, kemCiphertext: Data, sealedPRF: Data) throws {
            guard (1...1_023).contains(credentialID.count), kemCiphertext.count == 1_088, sealedPRF.count == 72
            else { throw Invalid.payload }
            self.credentialID = credentialID
            self.kemCiphertext = kemCiphertext
            self.sealedPRF = sealedPRF
        }

        var hash: Data {
            var length = UInt16(credentialID.count).bigEndian
            var hash = SHA256()
            withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
            hash.update(data: credentialID)
            hash.update(data: kemCiphertext)
            hash.update(data: sealedPRF)
            return Data(hash.finalize())
        }
    }

    struct Request: Equatable, Sendable {
        let envelope: Data
        let signature: Data
        let payload: Payload

        init(envelope: Data, signature: Data, payload: Payload) throws {
            guard (1...1_024).contains(envelope.count), (1...72).contains(signature.count)
            else { throw Invalid.envelope }
            self.envelope = envelope
            self.signature = signature
            self.payload = payload
        }

        var params: [String: String] {
            ["envelope_b64url": Base64URL.encode(envelope), "signature_b64url": Base64URL.encode(signature),
             "credential_id_b64url": Base64URL.encode(payload.credentialID),
             "kem_ciphertext_b64url": Base64URL.encode(payload.kemCiphertext),
             "sealed_prf_b64url": Base64URL.encode(payload.sealedPRF)]
        }
    }

    static func envelope(statement: RecoveryPasskeyPhoneStatement, payload: Payload, fingerprint: String,
                         issuedAtMillis: Int64) throws -> Data {
        guard fingerprint.range(of: "\\A[0-9a-f]{32}\\z", options: .regularExpression) != nil,
              (statement.issuedAtMillis..<statement.expiresAtMillis).contains(issuedAtMillis),
              let bytes = SecretCanonicalJSON.encode([
                  "v": version, "decision": "allow", "device_fingerprint": fingerprint,
                  "request_id": statement.requestID, "statement_sha256": Hex.lowercase(statement.hash),
                  "payload_sha256": Hex.lowercase(payload.hash), "issued_at_ms": issuedAtMillis,
              ])
        else { throw Invalid.envelope }
        return bytes
    }

    static func sign(statement: RecoveryPasskeyPhoneStatement, payload: Payload, fingerprint: String,
                     issuedAtMillis: Int64, signer: any SecretApprovalSigner, reason: String) async throws -> Request {
        let bytes = try envelope(statement: statement, payload: payload, fingerprint: fingerprint,
                                 issuedAtMillis: issuedAtMillis)
        let signature = try await signer.sign(bytes, reason: reason)
        guard SecretSignature.isValid(signature, for: bytes, publicKey: try signer.publicKeyX963())
        else { throw Invalid.signature }
        return try Request(envelope: bytes, signature: signature, payload: payload)
    }

    static func payload(statement: RecoveryPasskeyPhoneStatement, credentialID: Data,
                        prfOutput: SymmetricKey) throws -> Payload {
        let key = try MLKEM768.PublicKey(rawRepresentation: statement.kemPublicKey)
        let encapsulation = try key.encapsulate()
        let sealed = try seal(prfOutput, sharedSecret: encapsulation.sharedSecret,
                              statementHash: statement.hash, credentialID: credentialID, nonce: randomBytes(24))
        return try Payload(credentialID: credentialID, kemCiphertext: encapsulation.encapsulated, sealedPRF: sealed)
    }

    static func transportKey(sharedSecret: SymmetricKey, statementHash: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: sharedSecret, salt: statementHash,
                               info: Data("claustrum/passkey-phone-transport/v1".utf8), outputByteCount: 32)
    }

    static func associatedData(statementHash: Data, credentialID: Data) -> Data { statementHash + credentialID }

    static func seal(_ output: SymmetricKey, sharedSecret: SymmetricKey, statementHash: Data,
                     credentialID: Data, nonce: Data) throws -> Data {
        guard output.bitCount == 256, statementHash.count == 32, (1...1_023).contains(credentialID.count)
        else { throw Invalid.payload }
        let transport = transportKey(sharedSecret: sharedSecret, statementHash: statementHash)
        let aad = associatedData(statementHash: statementHash, credentialID: credentialID)
        // Keep the PRF output in CryptoKit's key storage until it goes into the cipher.
        return try output.withUnsafeBytes { bytes in
            var plaintext = Data(bytes)
            defer { plaintext.resetBytes(in: plaintext.startIndex..<plaintext.endIndex) }
            return try nonce + XChaCha20Poly1305.seal(plaintext, key: transport, nonce: nonce, authenticating: aad)
        }
    }

    static func randomBytes(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Invalid.randomness }
        return data
    }
}
