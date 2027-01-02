import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct AllComputersTests {
    private let fixtures = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/all_computers")

    private func recording() throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("replies.json"))
    }

    @Test func recordedReplyDecodesAndMatchesTheLivePages() throws {
        let expected = try Bridge.decoder().decode(AllComputers.Pages.self, from: recording())
        let core = try AllComputers()
        let computers: [AllComputers.Computer] = [
            .init(id: "willow", name: "Willow", main: false, reach: .off(sinceMs: 1_798_737_600_000)),
            .init(id: "oak-server", name: "Oak server", main: false, reach: .connected),
            .init(id: "birch", name: "Birch", main: false, reach: .connected),
        ]
        for computer in computers {
            let file = fixtures.appendingPathComponent("ck-computer-v1/invented-\(computer.id).json")
            let body = try String(contentsOf: file, encoding: .utf8)
            let reading = try core.answer(id: computer.id, body: "{\"computer\":\(body)}")
            #expect(reading.isReadable)
            #expect(reading.readAtMs != nil)
        }
        let notes = try core.notes(body: #"""
        {"notes":{"part":"subc","to":"0.25.80","changelog":{"earlier_missing":true,"entries":[
          {"version":"0.25.80","published_at":"2026-12-29T14:00:00Z","notes":"### New\n\n- One"},
          {"version":"0.25.79","notes":"Old.","truncated":true}
        ]}}}
        """#)
        #expect(notes.isReadable && notes.part == "core")
        let page = try core.pages(languages: ["en"], computers: computers, notesRefused: [:])
        #expect(page == expected)
        #expect(page.updates.computers.map(\.id) == ["willow", "oak-server", "birch"])
        let willow = try #require(page.computers["willow"])
        #expect(willow.parts.line?.pieces.contains(.time(at: 1_798_737_600_000, form: .moment)) == true)
        let trouble = try #require(page.computers["birch"]?.parts.groups.first?.rows.first)
        #expect(trouble.needsAttention && trouble.quotes == ["The backup disk can’t be reached."])
        #expect(!String(reflecting: trouble).contains("backup disk"))
        #expect(!String(reflecting: computers).contains("Oak server"))
        let release = try #require(page.updates.parts.first?.notes)
        #expect(release.versions.last?.isCut == true)
        #expect(release.versions.first?.text == "### New\n\n- One")
    }

    @Test func unknownToneKeepsItsSentenceAndTheRestOfThePage() throws {
        let data = try recording()
        let expected = try Bridge.decoder().decode(AllComputers.Pages.self, from: data)
        var wire = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var computers = try #require(wire["computers"] as? [String: Any])
        var birch = try #require(computers["birch"] as? [String: Any])
        var brief = try #require(birch["brief"] as? [String: Any])
        brief["tone"] = "future_tone"
        birch["brief"] = brief
        computers["birch"] = birch
        wire["computers"] = computers
        let changed = try Bridge.decoder().decode(AllComputers.Pages.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(changed.computers["birch"]?.brief?.tone == .other("future_tone"))
        #expect(changed.computers["birch"]?.brief?.says == expected.computers["birch"]?.brief?.says)
        #expect(changed.computers["birch"]?.parts == expected.computers["birch"]?.parts)
        #expect(changed.row == expected.row)
        #expect(changed.updates == expected.updates)
    }

    private let sentenceJSON = #"{"language":"en","pieces":[{"words":{"text":"Some words"}}]}"#
    private var sentence: SharedSentence { .init(language: "en", pieces: [.words(text: "Some words")]) }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Bridge.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func updateButtonAndWindowKeepThePlansAndPieces() throws {
        var wire = try #require(JSONSerialization.jsonObject(with: recording()) as? [String: Any])
        var updates = try #require(wire["updates"] as? [String: Any])
        updates["update_button"] = ["computer": "oak", "says": try JSONSerialization.jsonObject(with: Data(sentenceJSON.utf8))]
        wire["updates"] = updates
        let pages = try Bridge.decoder().decode(AllComputers.Pages.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(pages.updates.updateButton?.computer == "oak")
        #expect(pages.updates.updateButton?.says == sentence)

        let window = try decode(AllComputers.UpdateWindow.self, """
        {"title":\(sentenceJSON),"what_happens":\(sentenceJSON),"button":\(sentenceJSON),"rows":[
          {"id":"oak","name":\(sentenceJSON),"says":\(sentenceJSON),"quote":null,"plan_digest":"plan","is_ticked":true},
          {"id":"yew","name":\(sentenceJSON),"says":\(sentenceJSON),"quote":"A private quote","plan_digest":null,"is_ticked":false}
        ]}
        """)
        #expect(window.whatHappens == sentence && window.button == sentence)
        #expect(window.rows[0].planDigest == "plan" && window.rows[0].isTicked)
        #expect(window.rows[1].planDigest == nil && !window.rows[1].isTicked)
        #expect(window.rows[1].quote == "A private quote")
        #expect(!String(reflecting: window.rows[1]).contains("A private quote"))
    }

    @Test func aRoundsRepliesDecode() throws {
        let consent = try decode(AllComputers.ConsentReply.self, #"{"statement":"aGVsbG8"}"#)
        #expect(consent.statement == "aGVsbG8")
        #expect(try decode(AllComputers.RoundStepReply.self, #"{"memory":"kept"}"#).memory == "kept")
        #expect(try decode(AllComputers.RoundTakeReply.self, #"{"is_taken":true}"#).isTaken)
        #expect(try decode(AllComputers.RoundStandsReply.self, #"{"round":null}"#).round == nil)
    }

    private func round(state: String, next: String) throws -> AllComputers.RoundStand {
        let reply = try decode(AllComputers.RoundStandsReply.self, """
        {"round":{"title":\(sentenceJSON),"above":\(sentenceJSON),"stop":{"id":"oak","label":\(sentenceJSON)},"next":\(next),"lines":[
          {"id":"oak","name":\(sentenceJSON),"says":\(sentenceJSON),"quote":null,"refusal":\(sentenceJSON),"plan_digest":"kept-plan","state":"\(state)"}
        ]}}
        """)
        return try #require(reply.round)
    }

    @Test func roundDecodesAllNextActions() throws {
        let start = try round(state: "starts", next: #"{"start":{"id":"oak","plan_digest":"kept-plan"}}"#)
        #expect(start.above == sentence && start.stop == .init(id: "oak", label: sentence) && start.lines[0].state == .starts)
        #expect(start.lines[0].planDigest == "kept-plan" && start.lines[0].refusal == sentence)
        #expect(start.next == .start(id: "oak", plan: "kept-plan"))
        #expect(try round(state: "restarting", next: #""wait""#).next == .wait)
        #expect(try round(state: "updated", next: #""done""#).next == .done)
        #expect(try round(state: "updated", next: #""over""#).next == .over)
        #expect(try round(state: "trouble", next: """
        {"ask_to_go_on":{"about":"oak","then":"yew","says":\(sentenceJSON),"button":\(sentenceJSON)}}
        """).next == .askToGoOn(about: "oak", then: "yew", says: sentence, button: sentence))
        #expect(try round(state: "not_started", next: """
        {"ask_again":{"ids":["oak"],"says":\(sentenceJSON)}}
        """).next == .askAgain(ids: ["oak"], says: sentence))
    }

    @Test func unknownRoundStateAndActionKeepTheRestAndNeverStart() throws {
        for action in [
            #""new_action""#,
            #"{"new_action":{"id":"oak","plan_digest":"kept-plan"}}"#,
            #"{"new_action":{},"start":{"id":"oak","plan_digest":"kept-plan"}}"#,
        ] {
            let result = try round(state: "new_state", next: action)
            #expect(result.next == .other)
            #expect(result.lines[0].state == .other("new_state"))
            #expect(result.lines[0].says == sentence && result.lines[0].planDigest == "kept-plan")
            #expect(result.title == sentence)
        }
    }

    /// The real library: what a round remembers goes out as text, and comes back in after a restart.
    @Test func aRoundRemembersItsStepsAcrossARestart() throws {
        let rules = try AllComputers(), plan = String(repeating: "ab", count: 32)
        let known = [AllComputers.Computer(id: "oak", name: "Oak", main: false, reach: .off(sinceMs: nil))]
        let confirm = AllComputers.RoundStep.confirm(me: "phone", issuedAtMs: 1_000, computers: [.init(id: "oak", planDigest: plan)])
        let tried = try rules.roundWould(confirm)
        #expect(try rules.roundStands(languages: ["en"], known: known, nowMs: 2_000) == nil, "nothing has changed yet")
        #expect(try rules.roundStep(confirm) == tried)
        let refused = try rules.roundStep(.acceptRefused(id: "oak", code: "not_an_approver"))
        let started = try rules.roundStep(.starts(id: "oak"))
        #expect(Set([tried, refused, started]).count == 3)
        #expect(try rules.roundStep(.startEnded(id: "oak", end: .lost)) != started)
        #expect(try rules.roundStep(.startEnded(id: "oak", end: .refused(code: "no_room"))) != started)

        let opened = try AllComputers()
        #expect(try !opened.roundTake("not what it remembered"))
        #expect(try opened.roundTake(started))
        let line = try #require(opened.roundStands(languages: ["en"], known: known, nowMs: 2_000)?.lines.first)
        #expect(line.state == .away && line.planDigest == plan)
        #expect(line.refusal == nil, "since then it was told to start")
        #expect(throws: (any Error).self, "without a round there's nothing to remember") { try AllComputers().roundStep(.starts(id: "oak")) }
    }
}
