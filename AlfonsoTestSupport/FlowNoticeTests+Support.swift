import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

enum FlowNoticeTestData {
    static func object(_ name: String) throws -> [String: Any] {
        let file = TestFolders.fixtures
            .appendingPathComponent("flow-notice-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func sample(_ name: String) throws -> [String: Any] {
        let samples = try #require(object("flow-notice")["samples"] as? [[String: Any]])
        return try #require(samples.first { $0["name"] as? String == name })
    }

    static func page() throws -> NoticePage {
        try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(#require(sample("app-read")["result"])))
    }

    static func push() throws -> [String: Any] {
        try #require(sample("phone-push")["payload"] as? [String: Any])
    }
}
