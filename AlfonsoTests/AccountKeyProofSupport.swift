import CryptoKit
import Foundation
import SubcFed
@testable import Alfonso

extension AccountKeyProof {
    /// CortexKit's list as the published samples have it, under their test root, with keys whose private halves everybody can work out.
    static func testing(_ preferences: SharedPreferences, newest: @escaping @Sendable () async throws -> Data = { throw URLError(.notConnectedToInternet) }) -> Self {
        Self(trust: TestKeys.trust, carried: TestKeys.list, preferences: preferences, newest: newest)
    }

    enum TestKeys {
        nonisolated(unsafe) static let root: [String: Any] = {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/account-key-v1/cases.json")
            return ((try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any]) ?? [:]
        }()
        static var trust: FleetKeyList.Trust {
            let trust = root["trust"] as? [String: String]
            return .init(keyID: trust?["key_id"] ?? "", publicKey: HexEncoding.decode(trust?["public_key"] ?? "") ?? Data())
        }
        static var list: Data { Data((root["list"] as? String ?? "").utf8) }

        static func key(_ label: String) -> Curve25519.Signing.PrivateKey {
            let seed = SHA256.hash(data: Data("CortexKit example only: \(label)".utf8))
            // Any 32 bytes are a key.
            return try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed))
        }

        /// A list with this number and these keys, signed by the test root.
        static func list(number: Int, keys: [(id: String, state: String)]) throws -> Data {
            let rows = keys.map { row in
                #"{"key_id":"\#(row.id)","public_key":"\#(HexEncoding.encode(key("account-key/\(row.id)").publicKey.rawRepresentation))","purpose":"account-key","state":"\#(row.state)"}"#
            }
            let document = #"{"format":"cortexkit-keys/v1","issued_at":"2027-01-01T00:00:00Z","keys":[\#(rows.joined(separator: ","))],"seq":\#(number)}"#
            let signature = try key(trust.keyID).signature(for: Data("cortexkit-keys/v1".utf8) + [0] + SHA256.hash(data: Data(document.utf8)))
            return try JSONSerialization.data(withJSONObject: ["document": document, "key_id": trust.keyID, "signature": HexEncoding.encode(signature)])
        }

        /// The reply to a joining with a certificate for its account key, if it has one, made as the account service makes it.
        static func certified(_ reply: Data, authorization: String?, signer: String = "account-key-test-1") -> Data {
            guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
                  let accountKey = object["account_signing_key"] as? [String: String], let id = accountKey["key_id"],
                  let publicKey = accountKey["ed25519_pubkey_hex"] else { return reply }
            // The certificate is for the account that asked: a phone that joins at once shows who signed in, and one that was approved shows
            // its request, which names the account. A test can still put another account in the reply's device token.
            let bearer = authorization.map { $0.replacingOccurrences(of: "Bearer ", with: "") }
            guard let account = bearer.flatMap({ try? AccountClient.canonicalAccountID(fromJWT: $0) }) ?? bearer.flatMap(requestAccount)
                    ?? (object["device_token"] as? String).flatMap(AccountClient.accountULID(fromDeviceToken:)) else { return reply }
            let document = #"{"account_id":"\#(account)","format":"ck-account-key/v1","key_id":"\#(id)","public_key":"\#(publicKey)"}"#
            let signed = Data("ck-account-key/v1".utf8) + [0] + SHA256.hash(data: Data(document.utf8))
            guard let signature = try? key("account-key/\(signer)").signature(for: signed),
                  let certificate = try? JSONSerialization.data(withJSONObject: ["document": document, "key_id": signer, "signature": HexEncoding.encode(signature)]),
                  let end = reply.lastIndex(of: UInt8(ascii: "}")) else { return reply }
            return reply[..<end] + Data(#","account_key_certificate":"#.utf8) + certificate + reply[end...]
        }

        /// The account in the token of a joining request, `rdv-enrollment-v1.<the request in base64url>.<signature>`.
        private static func requestAccount(_ token: String) -> String? {
            let parts = token.split(separator: ".")
            guard parts.count == 3, parts[0] == "rdv-enrollment-v1" else { return nil }
            var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            text += String(repeating: "=", count: (4 - text.count % 4) % 4)
            return Data(base64Encoded: text).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["account"] as? String
        }

        /// The reply as it was recorded. A signature is another one each time, so replies are compared without the certificate.
        static func withoutCertificate(_ reply: Data) -> NSDictionary? {
            guard var object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else { return nil }
            object["account_key_certificate"] = nil
            return object as NSDictionary
        }
    }
}
