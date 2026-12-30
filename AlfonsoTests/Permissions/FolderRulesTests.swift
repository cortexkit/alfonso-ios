import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct FolderRulesTests {
    private typealias Rules = FolderRules
    private static let now: Int64 = 11_000

    private struct Fixture: Decodable, ApprovalPayload {
        let approved: Story
        let lost: Story
        let hidden: Story
    }

    private struct Story: Decodable, ApprovalPayload {
        struct Rejected: Decodable, ApprovalPayload { let refused: Refusal }
        let turns: [Rules.Turn]
        let pages: [Rules.Page?]
        let refusals: [Rejected]
    }

    private func fixtures() throws -> Fixture {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/folders/replies.json")
        return try Bridge.decoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func sharedRepliesDecodeWithTheHiddenPathCharacterIntact() throws {
        let replies = try fixtures()
        let row = try #require(replies.hidden.pages[0]?.projects.first)
        #expect(row.path[1].parts == [.words(text: "a"), .code(text: #"\u202e"#), .words(text: "b")])
        #expect(row.name == [.words(text: "A"), .code(text: #"\u200b"#)])
        #expect(row.button == nil)
        #expect(replies.approved.turns[6].approvals.first?.operation == .approveRootConfirmed)
        #expect(replies.lost.turns[7].approvals.isEmpty)
        #expect(replies.lost.turns[7].asks.count == 1)
        #expect(try #require(replies.approved.pages.last) == nil)
        #expect(replies.approved.refusals[1].refused == .badRequest(part: "id"))
        #expect(!String(reflecting: row.path).contains("202e"))
    }

    @Test func anApprovalGoesThroughTheRealLibrary() throws {
        let reply = try fixtures().approved
        let now = Self.now
        let rules = try Rules(start: .init(languages: ["en"]))
        #expect(rules.firstTurn == reply.turns[0])
        let session = Rules.Session(number: 1, lists: true, approvesProjects: true, approvesWorkspaces: true)
        let studio = Rules.Computer(key: "studio", name: "Studio", mark: "12ab", session: session)
        #expect(try rules.handle(.computers(computers: [studio])) == reply.turns[1])
        let read = try rules.handle(.open(computer: "studio"))
        #expect(read == reply.turns[2])

        let proof = try recordedReply("paired-folder-approval", named: "desktop-check-lost-approval")
        let result = try #require(proof["result"] as? [String: Any])
        let projects = try #require(result["projects"] as? [[String: Any]])
        var single = try #require(projects.first { $0["projectId"] as? String == "pj-single" })
        var roots = try #require(single["rootRecords"] as? [[String: Any]])
        roots[0]["approval"] = ["state": "unapproved"]
        single["rootRecords"] = roots
        // Keep the registration in the recording while replaying the folder before the tap.
        let before = try JSONSerialization.data(withJSONObject: ["result": ["workspaces": [], "projects": [single]]])
        let asked = try #require(read.asks.first)
        #expect(try rules.handle(.heard(id: asked.id, end: .answer(body: before))) == reply.turns[3])
        let list = try rules.page(now: now)
        let page = try #require(list)
        #expect(page == reply.pages[0])
        let key = try #require(page.projects.first?.key)
        let pressed = try rules.handle(.press(row: key))
        #expect(pressed == reply.turns[4])
        #expect(try rules.page(now: now) == reply.pages[1])
        let fresh = try #require(pressed.asks.first)
        #expect(try rules.handle(.heard(id: fresh.id, end: .answer(body: before))) == reply.turns[5])
        let refreshed = try rules.page(now: now)
        let ready = try #require(refreshed)
        #expect(ready == reply.pages[2])
        let sheet = try #require(ready.sheet)
        let approved = try rules.handle(.approve(id: sheet.id))
        #expect(approved == reply.turns[6])
        #expect(throws: Refusal.badRequest(part: "id")) { _ = try rules.handle(.approve(id: sheet.id)) }
        #expect(try rules.page(now: now) == reply.pages[3])

        let call = try #require(approved.approvals.first)
        let response = try recordedReply("approve-confirmed", named: "root-checked-match-phone")
        let end = Rules.Event.ended(id: call.id, end: .answer(body: try JSONSerialization.data(withJSONObject: response)))
        let ended = try rules.handle(end)
        #expect(ended == reply.turns[7])
        #expect(throws: Refusal.badRequest(part: "id")) { _ = try rules.handle(end) }
        #expect(try rules.page(now: now) == reply.pages[4])
        let verify = try #require(ended.asks.first)
        let body = try JSONSerialization.data(withJSONObject: proof)
        #expect(try rules.handle(.heard(id: verify.id, end: .answer(body: body))) == reply.turns[8])
        #expect(try rules.page(now: now) == reply.pages[5])
        #expect(try rules.handle(.computers(computers: [])) == reply.turns[9])
        #expect(try rules.page(now: now) == nil)
    }

    @Test func unknownAreaValuesKeepTheirNeighbours() throws {
        let turnSource = Data(#"{"asks":[{"id":42,"computer":"studio","operation":"new_read","params":"{}"}],"approvals":[]}"#.utf8)
        let turn = try Bridge.decoder().decode(Rules.Turn.self, from: turnSource)
        #expect(turn.asks.first?.operation == .other("new_read"))
        #expect(turn.asks.first?.id == 42)
        #expect(turn.asks.first?.params == "{}")

        let path = Data(#"[{"parts":[{"words":{"text":"private path"}},{"new_mark":{"text":"private mark"}},{"code":{"text":"visible"}}]}]"#.utf8)
        let steps = try Bridge.decoder().decode([Rules.PathStep].self, from: path)
        #expect(steps.first?.parts == [.words(text: "private path"), .other("new_mark"), .code(text: "visible")])
        #expect(!String(reflecting: steps).contains("private path"))
        let reflectedParts = String(reflecting: steps.first?.parts)
        #expect(!reflectedParts.contains("private mark"))
    }

    private func recordedReply(_ file: String, named name: String) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent("projects-place-v1.17/\(file).json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let recorded = try #require(cases.first { $0["case"] as? String == name })
        return try #require(recorded["reply"] as? [String: Any])
    }
}
