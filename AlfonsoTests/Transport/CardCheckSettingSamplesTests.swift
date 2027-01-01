import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Verifies the pinned card-check recordings through the list reader.
@MainActor
struct CardCheckSettingSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "card-check-setting-v1",
                                         manifest: "898aebfb6fef727ec7007900552fecf366ff5cf6cf419c5b5150b5d91153ae30")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    private static func reply(_ card: String, _ setting: String, _ part: String) throws -> Data {
        try Samples.bytes(samples.object("phone", [card, setting, part, "reply"]))
    }

    @Test func aCardWhoseTapIsEnoughAsksForNoCheck() throws {
        for part in ["list", "get"] {
            let reply = try FedManagementClient.decodeReply(body: Self.reply("sandbox", "tap", part), method: FedOperation.consentGet.rawValue)
            let result = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            let card = try ElicitationRecord(wire: (result["records"] as? [Any])?.first ?? result)
            #expect(!card.requirePresence)
        }
        #expect(try !Samples.card(get: Self.samples.object("phone", ["website", "tap", "get", "reply"])).requirePresence)
    }

    /// Each change of the setting sends the open card anew, with the same id.
    @Test func theOpenCardFollowsTheSetting() throws {
        let steps = try #require(Self.samples.object("switch-while-open", [])["steps"] as? [[String: Any]])
        var setting: String?, seen: [Bool] = [], ids: Set<String> = []
        for step in steps {
            if let changed = (step["setting"] as? [String: Any])?["card_check"] as? String { setting = changed }
            guard let item = step["watch_item"] as? [String: Any], item["card"] != nil else { continue }
            let card = try Samples.card(watch: item)
            ids.insert(card.id)
            if card.isPending { #expect(card.requirePresence == (setting == "tap_and_check")) }
            seen.append(card.requirePresence)
        }
        #expect(ids.count == 1 && Set(seen) == [true, false])
    }
}
