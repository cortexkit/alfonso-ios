import Foundation
import Testing
@testable import SignedKit

struct AutomationReviewRulesTests {
    private typealias Rules = AutomationReviewRules
    private static let now: Int64 = 11_000

    private struct Story: Decodable, ApprovalPayload {
        let turns: [Rules.Turn]
        let cards: [Rules.Page]
        let reminders: [Rules.Reminders]
        let rows: [Rules.Row]
    }

    private func fixtures() throws -> [String: Story] {
        try Bridge.decoder().decode([String: Story].self, from: RestoreRulesTestFiles.data("automation_review", "replies"))
    }

    @Test func allRecordedRepliesDecodeIncludingDetailsAndReminders() throws {
        let replies = try fixtures()
        let details = try #require(replies["details"])
        let canGoOn = try #require(details.cards[1].card?.detail)
        guard case .canGoOn = canGoOn else { Issue.record("Expected the Can go on details"); return }
        let reminders = try #require(details.reminders.first)
        #expect(reminders.rows.map(\.flowID) == ["reminder-note", "reminder-unknown"])
        #expect(reminders.rows.first?.agentID == "Fonso")
        #expect(details.cards[2].card?.detail == .reminders(reminders))
        #expect(details.rows.map(\.canGoOn) == [true, false])
        #expect(details.rows.map(\.restorePending) == [true, true])
        #expect(replies["replaced"]?.cards[2].card?.buttons.map(\.choice) == [.keepAllOff])
        #expect(replies["answered"]?.cards.last?.notice?.confirmed == .keepAllOff)
        #expect(replies["lost"]?.cards.last?.notice?.confirmed == .keepAllOff)
    }

    @Test func aLostChoiceReadsTheReceiptThroughTheRealLibrary() throws {
        let reply = try #require(fixtures()["lost"])
        let rules = try Rules(start: .init(languages: ["en"]))
        #expect(rules.firstTurn == reply.turns[0])
        #expect(try rules.handle(.connected(status: true, resume: true)) == reply.turns[1])
        let opened = try rules.handle(.open)
        #expect(opened == reply.turns[2])

        let samples = try RestoreRulesTestFiles.data("restore-receipts-v1-pretag", "cases")
        let cases = try #require(JSONSerialization.jsonObject(with: samples) as? [[String: Any]])
        let recorded = try #require(cases.first)
        let pending = try JSONSerialization.data(withJSONObject: try #require(recorded["pending"]))
        let discovery = try #require(opened.asks.first)
        #expect(try rules.handle(.answer(id: discovery.id, end: .answer(body: pending))) == reply.turns[3])
        let ready = try rules.card(now: Self.now, computer: "Studio")
        #expect(ready == reply.cards[0])
        let button = try #require(ready.card?.buttons.first { $0.choice == .switchBackOn })
        let press = Rules.Event.choose(key: button.key, choice: button.choice)
        let turn = try rules.handle(press)
        #expect(turn == reply.turns[4])
        #expect(try rules.handle(press) == reply.turns[5])
        let change = try #require(turn.changes.first)
        #expect(try rules.mayDispatch(change.id))
        #expect(try rules.card(now: Self.now, computer: "Studio") == reply.cards[1])

        let lost = Rules.Event.answer(id: change.id, end: .mayHaveRun)
        let recovery = try rules.handle(lost)
        #expect(recovery == reply.turns[6])
        #expect(try !rules.mayDispatch(change.id))
        #expect(try rules.handle(lost) == reply.turns[7])
        #expect(try rules.card(now: Self.now, computer: "Studio") == reply.cards[2])
        let readback = try JSONSerialization.data(withJSONObject: try #require(recorded["readback"]))
        let receipt = try #require(recovery.asks.first)
        #expect(try rules.handle(.answer(id: receipt.id, end: .answer(body: readback))) == reply.turns[8])
        let settled = try rules.card(now: Self.now, computer: "Studio")
        #expect(settled == reply.cards[3])
        #expect(settled.notice?.confirmed == .keepAllOff)
    }

    @Test func unknownReviewValuesKeepTheRestOfTheReply() throws {
        let source = Data(#"""
        {"status":"future_status","card":{"heading":{"language":"en","pieces":[]},
         "can_go_on":{"key":6,"label":{"language":"en","pieces":[]},"count":4},
         "reminders":{"key":6,"label":{"language":"en","pieces":[]},"count":2},
         "buttons":[{"key":6,"label":{"language":"en","pieces":[]},"choice":"future_choice"}],
         "detail":{"future_detail":{"unreadable_unknown_value":42}},"can_press":false,"sending":"future_choice"}}
        """#.utf8)
        let page = try Bridge.decoder().decode(Rules.Page.self, from: source)
        let card = try #require(page.card)
        #expect(page.status == .other("future_status"))
        #expect(card.buttons.first?.choice == .other("future_choice"))
        #expect(card.buttons.first?.key == 6)
        #expect(card.canGoOn.count == 4)
        #expect(card.detail == .other("future_detail"))
        #expect(card.sending == .other("future_choice"))

        let wire = Data(#"{"asks":[{"id":63,"operation":"flow.future_status","params":"{}"}],"changes":[]}"#.utf8)
        let turn = try Bridge.decoder().decode(Rules.Turn.self, from: wire)
        #expect(turn.asks.first?.operation == .other("flow.future_status"))
        #expect(turn.asks.first?.id == 63)
        #expect(turn.asks.first?.params == "{}")
    }
}
