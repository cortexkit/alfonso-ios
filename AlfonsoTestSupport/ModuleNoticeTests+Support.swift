import Foundation
import SubcFed
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

enum ModuleNoticeTestData {
    static func object(_ name: String) throws -> [String: Any] {
        let file = TestFolders.fixtures
            .appendingPathComponent("module-notice-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func samples() throws -> [[String: Any]] {
        try #require(object("module-notice")["samples"] as? [[String: Any]])
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(samples().first { $0["name"] as? String == name })
    }

    static func page() throws -> NoticePage {
        try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(#require(sample("app-list")["result"])))
    }

    static func push() throws -> [String: Any] {
        try #require(sample("push-plaintext")["payload"] as? [String: Any])
    }
}
