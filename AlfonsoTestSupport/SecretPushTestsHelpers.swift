import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

enum SecretPushTestsHelpers {
    /// Envelopes made by `cortexkit-push-seal`, the library that the computers
    /// seal alerts with. The file is the one at the Git tag `push-seal-v3` of its
    /// repository, github.com/cortexkit/commons.
    struct Samples: Decodable {
        struct KeyPair: Decodable {
            let pkHex: String
            let skHex: String
        }
        struct Keys: Decodable {
            let computerSender: KeyPair
            let phoneRecipient: KeyPair
        }
        struct Envelope: Decodable {
            let name: String
            let envelopeHex: String
            let expectedSenderPubkeyHex: String
            let pskHex: String?
            let pskIdHex: String?
            let textUtf8: String?
            let openAs: String?
            let error: String?
        }
        let keys: Keys
        let opens: [Envelope]
        let mustNotOpen: [Envelope]

        static let sha256 = "5735871f8a86595b26d8a1c7e9f30db6c0d59e7a91f4ee2b76cbb4ad9d277744"

        static func load() throws -> Samples {
            let file = TestFolders.fixtures
                .appendingPathComponent("push-sealed-payload-v3.json")
            let data = try Data(contentsOf: file)
            try #require(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Samples.self, from: data)
        }

        func phone() throws -> Curve25519.KeyAgreement.PrivateKey {
            try .init(rawRepresentation: Data(validatingHex: keys.phoneRecipient.skHex))
        }

        /// The key of the computer that sealed the envelopes that open.
        func senderKey(secret: PushSecret?) throws -> PushSenderKey {
            let key = try Data(validatingHex: keys.computerSender.pkHex)
            return PushSenderKey(keyID: SealedPushPayload.keyID(for: try .init(rawRepresentation: key)), publicKey: key,
                                 state: .current, secret: secret)
        }

        func short() throws -> (blob: Data, secret: PushSecret, text: String) {
            let short = try #require(opens.first { $0.name == "short" })
            return (try Data(validatingHex: short.envelopeHex), try short.secret(), try #require(short.textUtf8))
        }
    }
}
