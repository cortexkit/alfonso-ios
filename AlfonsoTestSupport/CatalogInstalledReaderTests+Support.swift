import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

enum CatalogComputerSamples {
    static func records(_ directory: String, _ file: String) throws -> [[String: Any]] {
        let url = TestFolders.fixtures
            .appendingPathComponent("\(directory)/\(file).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    static func installed(_ file: String) throws -> [Data] {
        try records("catalog-installed-v1.11", file).map {
            try JSONSerialization.data(withJSONObject: try #require($0["reply"]))
        }
    }

    static func projectReply(_ file: String, method: FedOperation) throws -> Data {
        let record = try #require(records("project-kinds-v1.1", file).first)
        #expect(record["op"] as? String == method.rawValue)
        return try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
    }

    static func watchNotices() throws -> [Data] {
        let record = try #require(records("catalog-installed-v1.11", "watch").first)
        let frames = try #require(record["frames"] as? [[String: Any]])
        return try frames.map { try JSONSerialization.data(withJSONObject: try #require($0["body"])) }
    }
}
