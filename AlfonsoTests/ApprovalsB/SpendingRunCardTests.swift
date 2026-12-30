import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Requests of the Spending Tracker for money above a limit: for one step, or up to an amount for a whole run. What a yes covers stands only in
/// the Tracker's own words, so the page must show them as they are and add none about one step.
@MainActor @Suite(.serialized)
struct SpendingRunCardTests {
    private static let folder = SignedSample.fixtures.appendingPathComponent("consent-requester-astrocyte-run-v1")

    private static func result(_ name: String) throws -> [String: Any] {
        let reply = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("\(name).json"))) as? [String: Any]
        return try #require(reply?["result"] as? [String: Any])
    }

    private static func served(_ name: String) throws -> [String: Any] { try result("\(name)-phone-get-reply") }

    @Test func aYesWithoutTheCheckLeavesTheCardOpenAndTheRecordedAnswersSettleIt() throws {
        for (name, choice) in [("once", "allow_once"), ("over", "allow_run"), ("remaining", "deny")] {
            guard case let .settled(record) = try ElicitationReplyParser.answerOutcome(from: Self.result("\(name)-phone-answer-reply"))
            else { Issue.record("\(name) isn't settled"); continue }
            #expect(record.answeredChoiceID == choice && !record.isPending)
        }
        for name in ["once", "over"] {
            guard case let .cardRefused(.presenceRequired, card, _) = try ElicitationReplyParser.answerOutcome(
                from: Self.result("\(name)-phone-answer-without-check-reply")) else { Issue.record("\(name) isn't refused"); continue }
            #expect(card.isPending)
        }
    }

    @Test func theListHasAllThreeAndTheHistorySaysWhatWasAllowed() throws {
        let page = try ElicitationReplyParser.page(from: Self.result("phone-list-reply"))
        #expect(page.unreadable.isEmpty && page.records.map(\.title) == [
            "Allow $5.80 extra for this step?", "Allow up to $1.00 extra for this run?", "Allow up to $5.00 extra for this run?"])
        let rules = try HistoryRules(start: .init(languages: ["en"], device: .iPhone, check: .screenLock))
        _ = try rules.handle(.computers(computers: [.init(key: "studio", name: "Studio", keepsHistory: true)], now: 0))
        let turn = try rules.handle(.open(about: nil, now: 0))
        let question = try #require(turn.asks.first)
        let body = try JSONSerialization.data(withJSONObject: Self.result("phone-history-reply"))
        _ = try rules.handle(.heard(id: question.id, end: .answer(body: body), now: 1))
        let history = try #require(try rules.page(now: 1))
        let says = PermissionSays(now: .now)
        #expect(history.rows.map { says.history($0.answer).map(\.text).joined(separator: "\n") } == ["Not allowed", "Allowed for this run", "Allowed once"])
    }

    @Test(arguments: [("remaining", "allow_run"), ("over", "allow_run"), ("once", "allow_once")])
    func theTrackersWordsAndChoiceStayAsTheyAre(_ name: String, _ choice: String) async throws {
        let wire = try Self.served(name)
        let record = try ElicitationRecord(wire: wire)
        #expect(!record.inputsUnreadable && !record.optionsIncomplete && !record.spendingMediaMarked)
        #expect(record.options.map(\.id) == [choice, "deny"])
        let yes = try #require(record.options.first)
        #expect(yes.effect == .grant && record.requiresPresence(for: yes))

        let now = Date(timeIntervalSince1970: 11)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        #expect(store.canAnswer(record))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now }, sceneState: .foregroundInactive)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 1_600))
        try await AppearanceProbe().show(screen, in: window)
        defer { window.isHidden = true }
        try await UIKitComparison.waitForApprovalDetails(in: window)
        let texts = UIKitComparison.visibleTexts(in: window)
        func says(_ text: String) -> Bool { texts.contains { $0.contains(text) } }
        let title = try #require(wire["title"] as? String), prompt = try #require(wire["prompt"] as? String)
        #expect(says(title) && says(prompt) && says(yes.label))
        for fact in try #require(wire["facts"] as? [[String: String]]) { #expect(says(fact["value"] ?? "?")) }
        let own = try [wire["title"], wire["prompt"]].map { try #require($0 as? String) } + record.facts.map(\.label)
        if choice == "allow_run" {
            #expect(!texts.contains { text in text.lowercased().contains("only this step") && !own.contains(text) })
            #expect(!says("Allow once"))
        }
    }
}
