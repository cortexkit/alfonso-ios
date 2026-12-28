import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum SealedTextSamples {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("sealed-text-v1.1")

    static func object(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func card(_ name: String = "phone-card-reply", live: Bool = false) throws -> [String: Any] {
        var card = try #require(object(name)["result"] as? [String: Any])
        if live { card["expiresAtMs"] = Int64(Date().timeIntervalSince1970 * 1_000) + 300_000 }
        return card
    }

    static func input() throws -> [String: Any] {
        let inputs = try #require(card()["inputs"] as? [[String: Any]])
        return try #require(inputs.first)
    }
}
