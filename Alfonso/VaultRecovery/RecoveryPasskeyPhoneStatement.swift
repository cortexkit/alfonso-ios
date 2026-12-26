import CryptoKit
import Foundation

struct RecoveryPasskeyPhoneStatement: Equatable, Sendable {
    static let version = "ck-vault-recovery-passkey-statement/v1"
    static let relyingParty = "recovery.cortexkit.io"
    private static let wireMillis: ClosedRange<Int64> = 0...9_007_199_254_740_991
    enum Invalid: Error { case statement }

    let bytes: Data
    let hash: Data
    let requestID: String
    let computer: String
    let recoveryKeyID: String
    let prfInput: Data
    let kemPublicKey: Data
    let issuedAtMillis: Int64
    let expiresAtMillis: Int64

    var passkeySalt: Data {
        var input = Data("ck-recovery-passkey-phone-prf/v1".utf8)
        input.append(0)
        input.append(contentsOf: computer.utf8)
        input.append(0)
        input.append(prfInput)
        return Data(SHA256.hash(data: input))
    }

    init(base64URL: String) throws(Invalid) {
        guard base64URL.utf8.count <= 5_462, let bytes = Base64URL.decode(base64URL) else { throw .statement }
        try self.init(bytes: bytes)
    }

    init(bytes: Data) throws(Invalid) {
        guard bytes.count <= 4_096,
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(object.keys) == ["v", "request_id", "computer", "recovery_key_id", "rp_id",
                                   "prf_input_b64url", "kem", "kem_public_b64url", "issued_at_ms", "expires_at_ms"],
              object["v"] as? String == Self.version, object["rp_id"] as? String == Self.relyingParty,
              object["kem"] as? String == "ML-KEM-768",
              let requestID = try? ManifestBindingReading.text(object, "request_id", pattern: "[0-9a-f]{32}"),
              let computer = try? ManifestBindingReading.text(object, "computer", pattern: "fed-computer:[0-9a-f]{32}"),
              let recoveryKeyID = object["recovery_key_id"] as? String, !recoveryKeyID.isEmpty,
              let input = (object["prf_input_b64url"] as? String).flatMap(Base64URL.decode), input.count == 32,
              let publicKey = (object["kem_public_b64url"] as? String).flatMap(Base64URL.decode), publicKey.count == 1_184,
              let issued = try? ManifestBindingReading.integer(object, "issued_at_ms"), Self.wireMillis.contains(issued),
              let expires = try? ManifestBindingReading.integer(object, "expires_at_ms"), Self.wireMillis.contains(expires),
              expires == issued + 600_000,
              SecretCanonicalJSON.encode(object) == bytes
        else { throw .statement }
        self.bytes = bytes
        hash = Data(SHA256.hash(data: bytes))
        self.requestID = requestID
        self.computer = computer
        self.recoveryKeyID = recoveryKeyID
        prfInput = input
        kemPublicKey = publicKey
        issuedAtMillis = issued
        expiresAtMillis = expires
        guard canonicalBytes() == bytes else { throw .statement }
    }

    func canonicalBytes() -> Data? {
        SecretCanonicalJSON.encode([
            "v": Self.version, "request_id": requestID, "computer": computer, "recovery_key_id": recoveryKeyID,
            "rp_id": Self.relyingParty, "prf_input_b64url": Base64URL.encode(prfInput), "kem": "ML-KEM-768",
            "kem_public_b64url": Base64URL.encode(kemPublicKey), "issued_at_ms": issuedAtMillis, "expires_at_ms": expiresAtMillis,
        ])
    }
}
