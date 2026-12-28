import AuthenticationServices
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum RecoveryPhoneSamples {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("recovery-passkey-phone-v2", isDirectory: true)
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
