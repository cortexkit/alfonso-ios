import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

enum SecretLocalVectors {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("secret-local-use-vectors-v1.2")
    static func pack() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("vectors.json"))) as? [String: Any])
    }
    static func object(_ value: Any?) throws -> [String: Any] { try #require(value as? [String: Any]) }
    static func bytes(_ value: Any?) throws -> Data {
        let record = try object(value)
        let bytes = try #require((record["b64url"] as? String).flatMap(Base64URL.decode))
        #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == record["sha256"] as? String)
        if let json = record["json"] { #expect(SecretCanonicalJSON.encode(json) == bytes) }
        return bytes
    }
    static func cases() throws -> [[String: Any]] { try #require(pack()["cases"] as? [[String: Any]]) }
    static func statement(_ index: Int) throws -> [String: Any] { try object(object(cases()[index]["statement"])["json"]) }
    static func canonical(_ object: [String: Any]) throws -> Data { try #require(SecretCanonicalJSON.encode(object)) }
    static func record(bytes: Data, requestID: String, forwarded: Bool = false) throws -> ElicitationRecord {
        try ElicitationRecord(wire: SecretUseSamples.recordObject(items: [(requestID, bytes)]))
    }
    static let members = SecretVaultMembers(memberIDs: ["fed-computer:22222222222222222222222222222222",
                                                       "fed-computer:11111111111111111111111111111111"])
}
