import CryptoKit
import Foundation

/// Shared signature primitives. Each wire format defines the bytes it signs.
enum EnrollmentSignature {
    static func sha256(_ bytes: Data) -> Data {
        Data(SHA256.hash(data: bytes))
    }

    static func verifies(_ signature: Data, for message: Data, publicKey bytes: Data) -> Bool {
        let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes)
        return publicKey?.isValidSignature(signature, for: message) == true
    }
}
