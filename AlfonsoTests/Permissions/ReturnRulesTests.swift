import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

enum RestoreRulesTestFiles {
    static func data(_ area: String, _ file: String) throws -> Data {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/\(area)/\(file).json")
        return try Data(contentsOf: url)
    }
}

struct ReturnRulesTests {
    private typealias Rules = ReturnRules
    private static let now: Int64 = 11_000

    private struct Story: Decodable, ApprovalPayload {
        let turns: [Rules.Turn]
        let pages: [Rules.Page]
    }

    private func fixtures() throws -> [String: Story] {
        try Bridge.decoder().decode([String: Story].self, from: RestoreRulesTestFiles.data("comeback", "replies"))
    }

    @Test func sharedRepliesDecodeWithDifferentTickEndsAndAnUnknownPart() throws {
        let replies = try fixtures()
        let watching = try #require(replies["watching"])
        #expect(watching.pages.map { $0.run?.state } == [.running, .partial, nil, .done])
        #expect(watching.pages[1].run?.parts?.rows.map(\.stateFact) == [.other("other"), .back])
        #expect(watching.pages[1].run?.parts?.rows.first?.state == nil)
        #expect(watching.pages[2].checklist?.rows.first?.id == "todo_1")
        #expect(replies["refused"]?.pages[2].notice?.kind == .refused)
        #expect(replies["not_sent"]?.pages[2].notice?.kind == .notSent)
        #expect(replies["uncertain"]?.pages[2].notice?.kind == .mayHaveRun)
        #expect(replies["answered"]?.pages[2].notice == nil)
    }

    @Test func aRefusedTickGoesThroughTheRealLibrary() throws {
        let reply = try #require(fixtures()["refused"])
        let rules = try Rules(start: .init(languages: ["en"]))
        #expect(rules.firstTurn == reply.turns[0])
        let opened = try rules.handle(.connection(source: .read, readWithdrawn: false, canTick: true, newSession: true))
        #expect(opened == reply.turns[1])

        let snapshot = try recorded("partial-with-todo", field: "response")
        let body = try JSONSerialization.data(withJSONObject: snapshot)
        let read = try #require(opened.read)
        #expect(try rules.handle(.answered(number: read, end: .answer(body: body), now: Self.now)) == reply.turns[2])
        let page = try rules.page(now: Self.now, computer: "Studio")
        #expect(page == reply.pages[0])
        let key = try #require(page.checklist?.rows.first?.key)

        let tick = try rules.handle(.tick(key: key, done: true))
        #expect(tick == reply.turns[3])
        let call = try #require(tick.ticks.first)
        #expect(try rules.mayDispatch(call.number))
        #expect(try rules.page(now: Self.now, computer: "Studio") == reply.pages[1])

        let error = try recorded("refused", field: "error")
        let code = try #require(error["code"] as? String)
        let detail = try JSONSerialization.data(withJSONObject: try #require(error["detail"]))
        let end = Rules.Event.tapped(number: call.number, end: .refused(code: code, detail: detail))
        let ended = try rules.handle(end)
        #expect(ended == reply.turns[4])
        #expect(try !rules.mayDispatch(call.number))
        #expect(try rules.page(now: Self.now, computer: "Studio") == reply.pages[2])
        #expect(try rules.handle(end) == reply.turns[5])
        let fresh = try #require(ended.read)
        #expect(try rules.handle(.answered(number: fresh, end: .answer(body: body), now: Self.now)) == reply.turns[6])
        #expect(try rules.page(now: Self.now, computer: "Studio") == reply.pages[3])
    }

    @Test func unknownRunPhasePartAndStepValuesKeepTheOtherFields() throws {
        let data = Data(#"""
        {"id":"run","heading":{"language":"en","pieces":[{"words":{"text":"heading"}}]},
         "state":"later_state","phase_fact":"later_phase","alive":true,"bytes":{"done":3,"total":5},"causes":[],
         "parts":{"heading":{"language":"en","pieces":[]},"rows":[
            {"id":"part","title":{"language":"en","pieces":[]},"state_fact":"later_part","causes":[
                {"text":{"language":"en","pieces":[]},"step":{"step":"later_step","about":"callosum"}}]},
            {"id":"next","title":{"language":"en","pieces":[]},"state_fact":"back","causes":[]}]}}
        """#.utf8)
        let run = try Bridge.decoder().decode(Rules.Run.self, from: data)
        #expect(run.heading.pieces == [.words(text: "heading")])
        #expect(run.state == .other("later_state"))
        #expect(run.phaseFact == .other("later_phase"))
        #expect(run.alive == true)
        #expect(run.bytes?.done == 3)
        #expect(run.parts?.rows.map(\.stateFact) == [.other("later_part"), .back])
        let step = try #require(run.parts?.rows.first?.causes.first?.step)
        #expect(step.step == .other("later_step"))
        #expect(step.about == "callosum")
    }

    private func recorded(_ name: String, field: String) throws -> [String: Any] {
        let data = try RestoreRulesTestFiles.data("restore-status-v1", "cases")
        let cases = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let recorded = try #require(cases.first { $0["case"] as? String == name })
        return try #require(recorded[field] as? [String: Any])
    }
}
