import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

enum ChatSearchSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("chat-search")
    static func data(_ path: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(path)) }
    static func object(_ path: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }
    static func canonical(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func reply(_ path: String) throws -> Data {
        let sample = try object("mc-app-read-samples-v2/\(path)")
        let request = try #require(sample["request"] as? [String: Any])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try #require(sample["response"])]),
            method: try #require(request["method"] as? String))
    }
}
