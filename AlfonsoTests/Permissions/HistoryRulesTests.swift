import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct HistoryRulesTests {
    private typealias Rules = HistoryRules
    private static let now: Int64 = 11_000

    private struct Fixture: Decodable, ApprovalPayload {
        let deleted: Story
        let lost: Story
        let filtered: Story
    }

    private struct Story: Decodable, ApprovalPayload {
        struct Rejected: Decodable, ApprovalPayload { let refused: Refusal }
        let turns: [Rules.Turn]
        let pages: [Rules.Page?]
        let answers: [Rules.Answer]
        let questions: [Rules.QuestionWords]
        let refusals: [Rejected]
    }

    private func fixtures() throws -> Fixture {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/history/replies.json")
        return try Bridge.decoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func sharedRepliesDecodeWithMissingComputersAndForgottenReads() throws {
        let replies = try fixtures()
        let page = try #require(replies.deleted.pages[0])
        #expect(page.notes.contains { $0.title.pieces.contains { piece in
            if case .name(let text, .computer, _) = piece { return text == "Cabin Computer" }
            return false
        } })
        let refusal = try #require(page.rows.first { $0.refusal })
        #expect(replies.deleted.answers[0].key == refusal.key)
        #expect(!replies.deleted.answers[0].facts.isEmpty)
        #expect(replies.lost.turns[11].deletes.isEmpty)
        #expect(replies.lost.turns[11].asks.count == 1)
        #expect(replies.filtered.turns[3].forget == replies.filtered.turns[2].asks.map(\.id))
        #expect(replies.filtered.turns[5].unexpected.first?.computer == "studio")
        #expect(replies.deleted.refusals[0].refused == .badRequest(part: "id"))
        #expect(!String(reflecting: page).contains("Cabin Computer"))
    }

    @Test func aDeleteGoesThroughTheRealLibrary() throws {
        let reply = try fixtures().deleted
        let now = Self.now
        let rules = try Rules(start: .init(languages: ["en"], device: .iPhone, check: .faceID))
        #expect(rules.firstTurn == reply.turns[0])
        let computers: [Rules.Computer] = [
            .init(key: "studio", name: "Studio", keepsHistory: true),
            .init(key: "cabin", name: "Cabin Computer", keepsHistory: true),
        ]
        #expect(try rules.handle(.computers(computers: computers, now: now)) == reply.turns[1])
        #expect(try rules.handle(.ownDevice(id: "11111111111111111111111111111111")) == reply.turns[2])
        let reads = try rules.handle(.open(about: nil, now: now))
        #expect(reads == reply.turns[3])
        let studio = try #require(reads.asks.first { $0.computer == "studio" })
        let wake = try #require(reads.wakeAt)
        let recorded = TestFolders.fixtures.appendingPathComponent("consent-requester-astrocyte-run-v1/phone-history-reply.json")
        #expect(try rules.handle(.heard(id: studio.id, end: .answer(body: Data(contentsOf: recorded)), now: now)) == reply.turns[4])
        #expect(try rules.handle(.tick(now: wake)) == reply.turns[5])
        let cabin = try #require(reads.asks.first { $0.computer == "cabin" })
        #expect(try rules.handle(.heard(id: cabin.id, end: .noAnswer, now: wake)) == reply.turns[6])
        let list = try rules.page(now: now)
        let page = try #require(list)
        #expect(page == reply.pages[0])
        let row = try #require(page.rows.first { $0.refusal })
        #expect(try rules.handle(.openAnswer(row: row.key)) == reply.turns[7])
        #expect(try rules.answer(now: now) == reply.answers[0])
        #expect(try rules.handle(.pressDelete(computer: "studio")) == reply.turns[8])
        let asked = try rules.question(now: now)
        let question = try #require(asked)
        #expect(question == reply.questions[0])
        let confirmed = try rules.handle(.confirm(id: question.id))
        #expect(confirmed == reply.turns[9])
        let check = try #require(confirmed.checks.first)
        let checked = try rules.handle(.checked(id: check.id, end: .verified, now: wake))
        #expect(checked == reply.turns[10])
        let call = try #require(checked.deletes.first)
        #expect(call.operation == .delete)

        let deleteReply = try producerSteps("answer-history-v1/deleted.json")
        let done = Rules.Event.ended(id: call.id, end: .answer(body: deleteReply[1]), now: wake + 1)
        let ended = try rules.handle(done)
        #expect(ended == reply.turns[11])
        #expect(try rules.page(now: now) == reply.pages[1])
        #expect(throws: Refusal.badRequest(part: "id")) { _ = try rules.handle(done) }
        let refresh = try #require(ended.asks.first)
        #expect(try rules.handle(.heard(id: refresh.id, end: .answer(body: deleteReply[2]), now: now)) == reply.turns[12])
        #expect(try rules.page(now: now) == reply.pages[2])
        #expect(try rules.handle(.putAway(computer: "studio")) == reply.turns[13])
    }

    @Test func unknownAreaValuesKeepTheirNeighbours() throws {
        let source = Data(#"{"asks":[{"id":42,"computer":"private computer","operation":"new_read","params":"{}"}],"deletes":[],"checks":[],"forget":[5],"wake_at":25,"unexpected":[]}"#.utf8)
        let turn = try Bridge.decoder().decode(Rules.Turn.self, from: source)
        #expect(turn.asks.first?.operation == .other("new_read"))
        #expect(turn.asks.first?.id == 42)
        #expect(turn.forget == [5])
        #expect(turn.wakeAt == 25)
        #expect(!String(reflecting: turn).contains("private computer"))

        let rowSource = Data(#"{"key":"row","at":44,"refusal":true,"day":{"language":"en","pieces":[]},"time":{"language":"en","pieces":[]},"title":{"new_reading":{}},"asker":[],"answer":{"as_written":"filed"},"by":{"language":"en","pieces":[]}}"#.utf8)
        let row = try Bridge.decoder().decode(Rules.Row.self, from: rowSource)
        #expect(row.title == .other("new_reading"))
        #expect(row.answer == .asWritten("filed"))
        #expect(row.refusal)
        #expect(row.at == 44)

        struct Filters: Decodable { let by: Rules.Whose; let more: Rules.More; let isReading: Bool }
        let filters = try Bridge.decoder().decode(Filters.self, from: Data(#"{"by":"new_author","more":"new_more","is_reading":true}"#.utf8))
        #expect(filters.by == .other("new_author"))
        #expect(filters.more == .other("new_more"))
        #expect(filters.isReading)
    }

    private func producerSteps(_ name: String) throws -> [Data] {
        let url = TestFolders.fixtures.appendingPathComponent(name)
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let steps = try #require(root["steps"] as? [[String: Any]])
        return try steps.map { step in try JSONSerialization.data(withJSONObject: #require(step["reply"])) }
    }
}
