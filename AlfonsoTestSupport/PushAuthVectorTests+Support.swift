import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

/// Held samples of push sender key operations and version 2 envelopes.
enum PushAuthVectorCorpus {
    /// The operation samples, each a readable `.json`, canonical `.jcs` and
    /// the producer's `.sha256` of the canonical bytes.
    static let sampleNames = [
        "sender-keys-current", "sender-keys-retiring", "sender-keys-vault-outage",
        "sender-key-ack", "sender-key-ack-unknown",
    ]

    /// Independent pins for every file, the producer's digest files included:
    /// comparing a canonical file only to its neighbouring digest would accept
    /// both being replaced together.
    static let expectedSHA256: [String: String] = [
        "README.md": "c1b7cdd22c02f01f5ed08bb6e303c7728d4fa6c4a03e05ddad512943c394dddb",
        "SHA256SUMS": "02a820b00adbc2d0ec66f220eb5552f78e7bc2ba709acd423e52b9b93ea9c49c",
        "push-sealed-payload.json": "b05e1b6018ad87a9e79650ecb048b773a9405659810a3dab1a52ac2ace548f9f",
        "sealed-envelopes.json": "5d1f43e6e8821b67774f7ab6e73a44ff56ca174a5c407a5537ae766efe4d2a98",
        "sender-key-ack-unknown.jcs": "b6dfd80f66bc8d79044f1e34fc0bb5a39d83f7ccf530e84fef50aee6a85e7706",
        "sender-key-ack-unknown.json": "e9bfb4a14d89a3a2391ff101f85e53afaf6868b53ba14f2db478c6f5cb1761b9",
        "sender-key-ack-unknown.sha256": "5629b68a8ddbc39885833bdbbce5081e5e71bbad67aa21624b2a8b47b8da2792",
        "sender-key-ack.jcs": "9a766a4b4b52e909fa917db3df75a26f720de653fbdfda08a15264794bb91117",
        "sender-key-ack.json": "b3bfc9f5fb87e319b18dfa74f043513c0e114f1e22eeed7ca8e6ed48855acaec",
        "sender-key-ack.sha256": "68cb1c7799c35cba7f9812b08112a3c7630632ee296869e5c3b3f5ddd01bcc29",
        "sender-keys-current.jcs": "8eca38d2354a92978ba5eac5e91d64a9110594a50c29037d1b9674aed5c9d687",
        "sender-keys-current.json": "b4aae47aead977406734639618b9190723b4bc9d95bb1fac31dfa6fe32bb338e",
        "sender-keys-current.sha256": "b22b313dca6edf330650561e75784a22ce0cfe8f0b4cc7a42f2d2a4fd3a1f4af",
        "sender-keys-retiring.jcs": "31e0976895d89dd78e27bb8ab55e731ca5a350d6692abd3d0ceebdd6e1c7732b",
        "sender-keys-retiring.json": "e403f8b3ab46f90f4119274414ef591aca723f00736846256a12012628bc705d",
        "sender-keys-retiring.sha256": "f3caa5eca183953af9bb54d3dbd519cb0238d1a19e26a294717afa13961f9f7e",
        "sender-keys-vault-outage.jcs": "df317d829d26c19e593d9df4daca0e4c449479176a68ca483a02d6da14ebd545",
        "sender-keys-vault-outage.json": "6a783b96cd3b93dc156d572d6f146ea03196ee163725f78baa6c3ad88af286d9",
        "sender-keys-vault-outage.sha256": "dcec1a4233500e0593780d1974de71a556a843b98b9db8b7f8db4d2ac4202988",
    ]

    /// The two corpus sender keys the samples list, as prefrontal spells them.
    static let macSenderKeyID = "d19bf3f082782c87"
    static let macSenderPublicKey = "7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13"
    static let imposterKeyID = "19bd195f8fa9ecb9"
    static let imposterPublicKey = "7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b14"

    static var directory: URL {
        TestFolders.fixtures
            .appendingPathComponent("push-auth-v1", isDirectory: true)
    }

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func sha256(_ name: String) throws -> String {
        SHA256.hash(data: try bytes(name)).map { String(format: "%02x", $0) }.joined()
    }

    /// One operation sample's readable form, `{method, params, result}` or
    /// `{method, params, error}`.
    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes("\(name).json")) as? [String: Any])
    }

    /// A sample as the fed wire carries it: the reply envelope holding its
    /// `result` or its `error` frame body.
    static func wireBody(_ name: String) throws -> Data {
        let sample = try sample(name)
        var envelope: [String: Any] = [:]
        if let result = sample["result"] { envelope["result"] = result }
        if let error = sample["error"] { envelope["error"] = error }
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    /// A sample's reply as `FedManagementClient.call` returns it: the result,
    /// unwrapped and normalized, or the typed refusal it throws.
    static func reply(_ name: String) throws -> Data {
        let method = try #require(try sample(name)["method"] as? String)
        return try FedManagementClient.decodeReply(body: wireBody(name), method: method)
    }

    /// The vendored copy of commons' sealed-payload corpus, whose keys sealed
    /// `sealed-envelopes.json`.
    static func corpus() throws -> PushVectorCorpus.Corpus {
        try JSONDecoder().decode(PushVectorCorpus.Corpus.self, from: bytes("push-sealed-payload.json"))
    }

    struct Envelopes: Decodable {
        let authInfoUTF8: String
        let cases: [Envelope]

        private enum CodingKeys: String, CodingKey {
            case authInfoUTF8 = "auth_info_utf8"
            case cases
        }
    }

    struct Envelope: Decodable {
        let name: String
        let envelopeHex: String
        let expectation: String
        let plaintextSample: String
        let plaintextSHA256: String
        let recipient: String
        let sender: String

        private enum CodingKeys: String, CodingKey {
            case name
            case envelopeHex = "envelope_hex"
            case expectation = "expect"
            case plaintextSample = "plaintext_sample"
            case plaintextSHA256 = "plaintext_sha256"
            case recipient
            case sender
        }
    }

    static func envelopes() throws -> Envelopes {
        try JSONDecoder().decode(Envelopes.self, from: bytes("sealed-envelopes.json"))
    }
}
