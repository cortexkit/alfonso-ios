import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct MailPageTests {
    private func recording() throws -> Data {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/mail-page/replies.json")
        return try Data(contentsOf: url)
    }

    @Test func recordedReplySequenceDecodesAndMatchesTheFirstLiveTurns() throws {
        let turns = try Bridge.decoder().decode([MailPage.Turn].self, from: recording())
        let now = Date(timeIntervalSince1970: 0.7)
        let fonso = MailPage.Fonso(id: "agent_0123456789abcdef", name: "Mira")
        let mail = try MailPage(fonso, languages: ["en"], tablet: false, now: now, zone: .gmt)
        #expect(mail.first == turns.first)
        let home = try mail.handle(.home(computer: "01010101010101010101010101010101"), at: 1_000, now: now)
        #expect(home == turns[1])
        #expect(try !MailPage.help(fonso, languages: ["en"]).isEmpty)

        let pages = turns.compactMap(\.page)
        let pick = try #require(pages.compactMap { page -> MailPage.Pick? in
            if case .pick(let pick) = page, !pick.rows.isEmpty { return pick }; return nil
        }.first)
        #expect(pick.rows[0].source == .gmail)
        #expect(pick.rows[0].canPick)
        let box = try #require(pages.compactMap { page -> MailPage.Rule? in
            if case .rule(let rule) = page, rule.boxes != nil { return rule }; return nil
        }.first)
        #expect(box.isNew)
        #expect(box.main?.works == false)
        #expect(box.main?.spoken != nil)
        let commit = try #require(turns.flatMap(\.`do`).compactMap { order -> MailPage.Ask? in
            if case .ask(let ask) = order, ask.operation == "mail.commit" { return ask }; return nil
        }.first)
        #expect(commit.part == "entorhinal")
        #expect(commit.checks)
        #expect(commit.body.contains("review_id"))
        let assigned = try #require(pages.compactMap { page -> MailPage.List.Assigned? in
            if case .list(let list) = page { return list.rows.first }; return nil
        }.last)
        #expect(assigned.open.press == .open)
        #expect(assigned.open.label == nil)
        #expect(assigned.source == .gmail)
    }

    @Test func unknownCodesKeepTheRestOfTheTurn() throws {
        let data = Data(#"""
        {"do":[{"future_order":{"any":true}},{"unwatch":{"number":23}}],"asks":null,"is_changing":false,"wakes_at":123,
         "row":{"is_shown":true,"label":{"language":"en","pieces":[]}},
         "page":{"list":{"title":{"language":"en","pieces":[]},"rows":[{"assignment_id":"kept",
          "address":{"language":"en","pieces":[]},"source":"future_source","lines":[
           {"tone":"future_tone","text":{"language":"en","pieces":[{"words":{"text":"Still a line"}}]}}],
          "open":{"number":6,"press":"open","works":false,"waits":false,"checks":false},"actions":[]}],
          "assign":{"number":9,"press":"future_press","label":{"language":"en","pieces":[{"words":{"text":"Still a button"}}]},
           "works":true,"waits":false,"checks":false}}}}
        """#.utf8)
        let turn = try Bridge.decoder().decode(MailPage.Turn.self, from: data)
        #expect(turn.do == [.other("future_order"), .unwatch(number: 23)])
        #expect(turn.wakesAt == 123)
        guard case .list(let list) = turn.page else { Issue.record("Expected the list to survive"); return }
        #expect(list.assign.press == .other("future_press"))
        #expect(list.assign.number == 9)
        #expect(list.assign.works)
        #expect(list.assign.label?.pieces == [.words(text: "Still a button")])
        let row = try #require(list.rows.first)
        #expect(row.assignmentID == "kept")
        #expect(row.source == .other("future_source"))
        #expect(!row.open.works)
        #expect(row.lines.first?.tone == .other("future_tone"))
        #expect(row.lines.first?.text.pieces == [.words(text: "Still a line")])
    }
}
