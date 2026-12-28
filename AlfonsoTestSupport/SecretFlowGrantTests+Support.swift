import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SecretListFlowVectors {
    struct Case {
        let name: String
        let body: Data
    }

    static func cases() throws -> [Case] {
        let url = TestFolders.fixtures
            .appendingPathComponent("secret-list-flow-vectors-v1/secret-list-flow-v1.json")
        let data = try Data(contentsOf: url)
        try #require(hash(data) == "f375497e666d8d83f9d31dfd5c631b6852aadff0b047e38eec6b36949648a7b7")
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        try #require(root["v"] as? String == "ck-secret-list-flow-vectors/v1")
        let rows = try #require(root["cases"] as? [[String: Any]])
        try #require(rows.count == 4)
        return try rows.map { row in
            let name = try #require(row["case"] as? String)
            let encoded = try #require(row["reply_b64url"] as? String)
            let bytes = try #require(Base64URL.decode(encoded))
            let expectedHash = try #require(row["reply_sha256"] as? String)
            try #require(hash(bytes) == expectedHash, "\(name): reply bytes changed")
            let request = try #require(row["request"] as? [String: Any])
            try #require(request["method"] as? String == "secret.list")
            return Case(name: name, body: try FedManagementClient.decodeReply(body: bytes, method: "secret.list"))
        }
    }

    static func body(_ name: String) throws -> Data {
        try #require(try cases().first { $0.name == name }).body
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
