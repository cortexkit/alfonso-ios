import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct PermissionRulesTests {
    private typealias Rules = PermissionRules
    private static let now: Int64 = 1_060_000
    private static let clocks = Rules.Clocks(steady: 5_000, real: now)

    private struct Fixture: Decodable {
        struct Kept: Decodable { let bytes: Data? }
        struct ServiceRules: Decodable { let rules: [Rules.ServiceRule] }

        let turns: [Rules.Turn]
        let pages: [Rules.Page]
        let holders: [Rules.HolderPage]
        let searches: [Rules.Search]
        let asking: [Rules.Asking?]
        let kept: [Kept]
        let serviceRules: [ServiceRules]
    }

    private func fixtures() throws -> Fixture {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/permissions/replies.json")
        return try Bridge.decoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func sharedRepliesDecodeWithoutLosingWorkOrFiledWords() throws {
        let replies = try fixtures()
        #expect(replies.pages.first?.holders.first?.fonso == "agent-alf")
        #expect(replies.holders.flatMap(\.rows).contains { $0.refusal && $0.buttons.contains { $0.command == .allowAgain } })
        #expect(replies.searches.first?.groups.first?.rows.first?.title == .asWritten("github.com"))
        #expect(replies.kept.first?.bytes?.isEmpty == false)
        #expect(replies.turns.contains { $0.prepare != nil })
        #expect(replies.turns.contains { $0.sign != nil && $0.sign?.id == $0.signing })
        #expect(replies.turns.contains { $0.publish != nil })
        #expect(replies.asking.contains { if case .sheet? = $0 { true } else { false } })
        #expect(replies.serviceRules.first?.rules.contains { $0.removable == .offered(asksThePerson: false) } == true)
    }

    @Test func aRevokeGoesThroughTheRealLibrary() throws {
        let replies = try fixtures()
        let rules = try Rules(start: .init(languages: ["en"], device: .iPhone, check: .faceID))
        #expect(rules.firstTurn == replies.turns[0])
        #expect(try rules.handle(.computers(computers: [.init(key: "studio", name: "studio", machine: "10000000000000000000000000000000")])) == replies.turns[1])
        _ = try rules.handle(.fonsos(fonsos: [.init(id: "agent-alf", name: "Alf", on: "studio")]))
        let read = try rules.handle(.read(computers: ["studio"]))
        #expect(read == replies.turns[2])
        let listing = try #require(read.asks.first)
        #expect(try rules.handle(.heard(id: listing.id, end: .answer(body: body("list-all-ok.json")), now: Self.clocks)) == replies.turns[3])
        #expect(try rules.page(steady: Self.clocks.steady) == replies.pages[0])
        let holder = try rules.holder(.fonso(id: "agent-alf"), now: Self.now)
        #expect(holder == replies.holders[0])
        let search = try rules.search("github.com", now: Self.now)
        #expect(search == replies.searches[0])
        let row = try #require(search.groups.first?.rows.first)
        let pressed = try rules.handle(.press(row: row.key))
        #expect(pressed == replies.turns[4])
        let fresh = try #require(pressed.asks.first)
        #expect(try rules.handle(.heard(id: fresh.id, end: .answer(body: body("list-all-unchanged.json")), now: Self.clocks)) == replies.turns[5])
        let asking = try rules.asking()
        #expect(asking == replies.asking[0])
        guard case .question(let question) = try #require(asking) else {
            Issue.record("Expected the revoke question")
            return
        }
        let choice = try #require(question.choices.first)
        let called = try rules.handle(.confirm(id: question.id, choice: choice.id))
        #expect(called == replies.turns[6])
        let call = try #require(called.calls.first)
        #expect(call.operation == .revoke)
        #expect(try rules.handle(.ended(id: call.id, end: .answer(body: body("revoke-revoked.json")))) == replies.turns[7])
        #expect(try rules.search("github.com", now: Self.now) == replies.searches[1])
    }

    @Test func newRowWordsDoNotDiscardTheReply() throws {
        let row = Data(#"{"key":"example","module":"future","refusal":true,"title":{"future_title":{}},"lines":[{"role":"future_role","says":{"as_written":"filed"},"reasons":[]}],"buttons":[{"command":{"future_command":{}},"words":{"language":"en","pieces":[]},"under_way":false}]}"#.utf8)
        let result = try Bridge.decoder().decode(Rules.Row.self, from: row)
        #expect(result.title == .other("future_title"))
        #expect(result.lines.first?.role == .other("future_role"))
        #expect(result.lines.first?.says == .asWritten("filed"))
        #expect(result.buttons.first?.command == .other("future_command"))
        #expect(result.refusal)
        #expect(!String(reflecting: result).contains("filed"))
    }

    private func body(_ file: String) throws -> Data {
        let url = TestFolders.fixtures.appendingPathComponent("permissions-v1/\(file)")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(root["reply"]))
    }
}
