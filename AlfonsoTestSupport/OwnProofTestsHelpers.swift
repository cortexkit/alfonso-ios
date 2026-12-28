import Foundation
import Network
import Testing
import UIKit
@testable import Alfonso
@testable import SubcFed

@MainActor
enum OwnProofTestsHelpers {
    static let sampleFolder = TestFolders.fixtures
        .appendingPathComponent("android-proof-vectors-v1.1")

    static func quietLog(root: URL? = nil) -> ConnectionLog {
        ConnectionLog(process: .app, container: { root })
    }

    static func sampleCases() throws -> [[String: Any]] {
        let data = try Data(contentsOf: sampleFolder.appendingPathComponent("own-proof-read.json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["cases"] as? [[String: Any]])
    }

    static func sampleReplyData(_ id: String) throws -> Data {
        let all = try sampleCases()
        let item = try #require(all.first { ($0["id"] as? String) == id })
        let reply = try #require(item["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
    }
}
