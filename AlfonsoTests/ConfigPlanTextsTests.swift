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

extension ApprovalSignedPageTests {
    @Test func settingsExactValuesAreOneTapAway() async throws {
        let phone = try SignedApprovalTestPage.phone(ConfigPlanTextsTests.card())
        let words = try #require(phone.words?.signed?.settings)
        let exact = ApprovalText(now: phone.now).plain(try #require(words.exact))
        try await SignedApprovalTestPage.host(phone, size: .init(width: 402, height: 6_000)) { window in
            @MainActor func texts() -> String {
                UIKitComparison.visibleTexts(in: phone.view).joined(separator: "\n")
                    .replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{2060}", with: "")
            }
            let before = texts()
            #expect(before.contains("30 min"), "The settings service's words are missing")
            #expect(before.contains("2 h 15 min"))
            #expect(!before.contains("/ask_before_sending"))
            let button = try #require(SignedApprovalTestPage.buttons(in: phone.view).first { $0.accessibilityLabel == exact })
            #expect(button.accessibilityActivate())
            window.layoutIfNeeded()
            let after = texts()
            #expect(after.contains("/ask_before_sending") && after.contains("8100000"))
            #expect(after.contains("30 min") && after.contains("2 h 15 min"), "The exact values must not replace the readable words")
        }
    }
}

/// Settings cards with their changes in words, as Approvals serves them.
@MainActor
struct ConfigPlanTextsServedTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "config-plan-texts-v1",
                                         manifest: "852f2c0b66622fe06ce43fcbc9a98fec6c93571b4360ca9ed1e8d9cae8ad8558")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    @Test(arguments: ["both-lists", "project-setting", "directions-only"])
    func theListTheReadAndTheWatchSayTheSame(_ file: String) throws {
        let reads = try #require(Self.samples.object(file)["operator_reads"] as? [Samples.Object]).filter { $0["route"] as? String == "phone" }
        func read(_ method: String) throws -> Samples.Object { try #require(reads.first { $0["method"] as? String == "consent.\(method)" }) }
        let card = try Samples.card(get: #require(read("get")["reply"] as? Samples.Object))
        #expect(try Samples.cards(list: #require(read("list_pending")["reply"] as? Samples.Object)) == [card])
        #expect(try Samples.card(watch: #require(read("watch_pending")["item"] as? Samples.Object)) == card)

    }

    /// The same plan filed again with other words stays one card, and the page has to show the new ones.
    @Test func otherWordsForTheSamePlanReplaceTheFirst() throws {
        let sample = try Self.samples.object("changed-in-place")
        let items = try #require((sample["open_page"] as? Samples.Object)?["items"] as? [Samples.Object])
        let cards = try items.map(Samples.card(watch:))
        try #require(cards.count == 2)
        #expect(cards[0].id == cards[1].id)
        #expect(cards[0] != cards[1] && !cards[0].hasSameTerms(as: cards[1]))
        #expect(try Samples.cards(list: #require((sample["list_now"] as? Samples.Object)?["reply"] as? Samples.Object)) == [cards[1]])
    }
}
