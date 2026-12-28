import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A recorded settings card with two changes in the words of the settings' owners.
@MainActor
enum ConfigPlanTextsTests {
    typealias Object = [String: Any]

    static func card(edit: (inout Object) -> Void = { _ in }) throws -> Object {
        let sample = try ConfigConsentSamples.json(ConfigConsentSamples.fixtures.appendingPathComponent("config-plan-texts-v1"), "both-lists.json")
        let read = try #require((sample["operator_reads"] as? [Object])?.first { $0["route"] as? String == "phone" && $0["method"] as? String == "consent.get" })
        var card = try #require((read["reply"] as? Object)?["result"] as? Object)
        edit(&card)
        return card
    }
}
