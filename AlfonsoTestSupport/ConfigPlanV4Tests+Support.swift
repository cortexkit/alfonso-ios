import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

enum ConfigPlanV4Samples {
    static let folder = ConfigConsentSamples.fixtures.appendingPathComponent("config-plan-v4")

    static func json(_ name: String) throws -> [String: Any] {
        try ConfigConsentSamples.json(folder, name + ".json")
    }

    static func card(_ name: String) throws -> [String: Any] {
        try #require(json(name)["phone"] as? [String: Any])
    }

    static func body(_ name: String) throws -> [String: Any] {
        let params = try #require(json(name)["params"] as? [String: Any])
        return try #require(params["config_plan"] as? [String: Any])
    }
}
