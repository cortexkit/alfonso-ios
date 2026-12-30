import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct CatalogRulesTests {
    private typealias Rules = CatalogRules

    private struct Story: Decodable, ApprovalPayload {
        struct Rejected: Decodable, ApprovalPayload { let refused: Refusal }
        let turns: [Rules.Turn]
        let refusals: [Rejected]
        let questions: [QuestionReply]?
    }

    private struct QuestionReply: Decodable, ApprovalPayload {
        let kind: String
        let replyBytes: String

        func read<View: Decodable>(_ type: View.Type) throws -> View {
            try Bridge.decoder().decode(Asked<View>.self, from: Data(replyBytes.utf8)).ok
        }
    }

    private struct Asked<View: Decodable>: Decodable { let ok: View }
    private struct TextReply: Decodable, ApprovalPayload { let text: Rules.Text? }

    private struct RecordedReply: Decodable, ApprovalPayload {
        let `case`: String
        let replyBytes: String
    }

    private var directory: URL {
        TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/catalog")
    }

    private func fixtures() throws -> [String: Story] {
        try Bridge.decoder().decode([String: Story].self, from: Data(contentsOf: directory.appendingPathComponent("replies.json")))
    }

    private func now(_ steady: Int64) -> Rules.Now {
        Rules.Now(steady: steady, real: steady + 100, lasting: steady + 100)
    }

    @Test func recordedCatalogTurnsAndRefusalsDecode() throws {
        let stories = try fixtures()
        let switches = try #require(stories["switch"])
        #expect(switches.turns.flatMap(\.calls).first?.operation == .autoUpdatesSet)
        #expect(switches.refusals.first?.refused == .badRequest(part: "id"))
        let packages = try #require(stories["packages"])
        #expect(packages.turns.flatMap(\.packages).contains(.init(kind: "plugin", name: "@vendor/skill-title-third-party")))
        #expect(packages.turns.flatMap(\.asks).contains { $0.operation == .reviewPrepare })
        #expect(packages.refusals.last?.refused == .badRequest(part: "key"))
    }

    @Test func realCatalogLibraryHandsOffAReadOnlyOnce() throws {
        let stories = try fixtures()
        let expected = try #require(stories["switch"])
        let rules = try Rules(start: .init(now: now(0), computers: [.init(key: "studio", name: "Studio")], app: .init(languages: ["en"])))
        #expect(rules.firstTurn == expected.turns[0])
        #expect(try rules.handle(.opens, now: now(1)) == expected.turns[1])
        let session = try rules.handle(.sessionUp(computer: "studio"), now: now(2))
        #expect(session == expected.turns[2])
        #expect(try rules.handle(.offers(computer: "studio", review: true, switch: true), now: now(3)) == expected.turns[3])

        let ask = try #require(session.asks.first)
        let source = try Data(contentsOf: directory.appendingPathComponent("switch.json"))
        let replies = try Bridge.decoder().decode([RecordedReply].self, from: source)
        let answer = try #require(replies.first { $0.case == "terminal-never-set" })
        let heard = Rules.Event.heard(id: ask.id, end: .answer(body: Data(answer.replyBytes.utf8)), asked: 3, clockAhead: 0)
        do {
            _ = try rules.handle(.watchEnded(id: ask.id), now: now(4))
            Issue.record("A watch end must not consume a read")
        } catch { #expect(error == .badRequest(part: "id")) }
        let turn = try rules.handle(heard, now: now(4))
        #expect(turn == expected.turns[4])
        let list = try Rules.List(page: #require(expected.questions?.first).read(Rules.ListPage.self), rows: [], inUseRows: [])
        #expect(try rules.list(now: now(4)) == list)
        #expect(try rules.list(now: now(5)) == list)
        let store = try #require(turn.store.first)
        let bytes = try rules.toStore(store.name)
        let saved = try #require(bytes)
        #expect(!saved.isEmpty)
        #expect(try rules.toStore(store.name) == saved)
        do {
            _ = try rules.handle(heard, now: now(5))
            Issue.record("A second answer must not give any work")
        } catch { #expect(error == .badRequest(part: "id")) }
    }

    @Test func everyRecordedCatalogQuestionDecodes() throws {
        let stories = try fixtures()
        let questions = stories.values.flatMap { $0.questions ?? [] }
        #expect(Set(questions.map(\.kind)) == ["list", "shelf", "rows", "package", "under_way", "sheet", "review", "needs", "text"])
        for reply in questions {
            switch reply.kind {
            case "list": _ = try reply.read(Rules.ListPage.self)
            case "rows": _ = try reply.read(Rules.RowsReply.self)
            case "shelf": _ = try reply.read(Rules.ShelfReply.self)
            case "package": _ = try reply.read(Rules.Package.self)
            case "under_way": _ = try reply.read(Rules.UnderWayReply.self)
            case "sheet": _ = try reply.read(Rules.SheetReply.self)
            case "review": _ = try reply.read(Rules.ReviewReply.self)
            case "needs": _ = try reply.read(Rules.NeedsReply.self)
            case "text": _ = try reply.read(TextReply.self)
            default: Issue.record("Unknown catalog question in the fixture")
            }
        }
    }

    @Test func printingInstallationSheetDoesNotRevealNamesPathsOrPrograms() throws {
        let stories = try fixtures()
        let program = try #require(stories["review_text"]?.questions)
        let sheets = program.filter { $0.kind == "sheet" }
        let reply = try #require(sheets.last)
        let sheet = try #require(reply.read(Rules.SheetReply.self).sheet)
        let text = try #require(program.first { $0.kind == "text" }).read(TextReply.self)
        #expect(sheet.name == .own("@example/flow-board-tidy"))
        #expect(sheet.textID == text.text?.id)
        let line = try #require(text.text?.lines.first?.line.parts.first)
        guard case let .words(source) = line else { Issue.record("Expected program text"); return }
        #expect(source.hasPrefix("// private program 000"))
        let paths = try #require(stories["review_text"]?.turns.flatMap(\.asks).first { $0.operation == .reviewSource })
        #expect(!paths.params.isEmpty)
        for description in [String(describing: sheet), String(reflecting: sheet), String(reflecting: sheet.name)] {
            for value in ["@example/flow-board-tidy", "Studio", "<source-3>", source] {
                #expect(!description.contains(value))
            }
        }
        // A right can include the exact path it allows. Keep it available for drawing but not for printing the sheet.
        let path = "/private/catalog/review"
        var wire = try #require(JSONSerialization.jsonObject(with: Data(reply.replyBytes.utf8)) as? [String: Any])
        var ok = try #require(wire["ok"] as? [String: Any])
        var rawSheet = try #require(ok["sheet"] as? [String: Any])
        let title = try #require(rawSheet["title"])
        rawSheet["access"] = [["version": sheet.version, "package": "private-flow", "title": title, "allow": title,
                               "rights": [["words": title, "exact": [path]]], "ticked": false]]
        ok["sheet"] = rawSheet
        wire["ok"] = ok
        let bytes = try JSONSerialization.data(withJSONObject: wire)
        let withPath = try #require(Bridge.decoder().decode(Asked<Rules.SheetReply>.self, from: bytes).ok.sheet)
        #expect(withPath.access.first?.rights.first?.exact == [path])
        #expect(!String(reflecting: withPath).contains(path))
        let needs = try #require(stories["review_needs"]?.questions?.first { reply in
            reply.kind == "needs" && (try? reply.read(Rules.NeedsReply.self).needs) != nil
        }).read(Rules.NeedsReply.self).needs
        let facts = try #require(needs)
        #expect(!facts.reviewDigest.isEmpty)
        #expect(!String(reflecting: facts).contains(facts.reviewDigest))
        #expect(!String(reflecting: facts).contains("<connect-ref-1>"))
    }

    @Test func catalogViewsKeepWordsSeparateAndStayPrivateWhenPrinted() throws {
        let stories = try fixtures()
        let replies = try #require(stories["drawing_tr"]?.questions)
        let list = try Rules.List(page: #require(replies.first { $0.kind == "list" }).read(Rules.ListPage.self), rows: [], inUseRows: [])
        let package = try #require(replies.first { $0.kind == "package" }).read(Rules.Package.self)
        guard case let .page(page) = package else { Issue.record("Expected a catalog package"); return }
        #expect(list.title.language == "tr")
        #expect(list.shelves(in: Locale(identifier: "tr_TR")).map(\.code) == ["code", "calendar", "data", "other"])
        #expect(page.by?.name == .own("@vendor"))
        #expect(page.summary == .own("Publisher **plain** words."))
        #expect(page.outside?.language == "tr")
        let publisher = try #require(page.by)
        for description in [String(describing: page), String(reflecting: package), String(reflecting: list), String(reflecting: publisher)] {
            for name in ["@vendor", "Attic", "Studio", "Publisher **plain** words."] {
                #expect(!description.contains(name))
            }
        }
    }

    @Test func unknownLineAndButtonKeepOtherAndProseKeepsItsMarks() throws {
        let decoder = Bridge.decoder()
        let line = try decoder.decode(Rules.Line.self, from: Data(#"{"new_kind":{"text":"private"}}"#.utf8))
        let button = try decoder.decode(Rules.Button.self, from: Data(#"{"new_button":{"words":"private"}}"#.utf8))
        #expect(line == .other("new_kind"))
        #expect(button == .other("new_button"))
        #expect(try decoder.decode(Rules.Standing.self, from: Data(#""new_standing""#.utf8)) == .other("new_standing"))
        #expect(try decoder.decode(Rules.PackageChange.self, from: Data(#""new_change""#.utf8)) == .other("new_change"))
        #expect(try decoder.decode(Rules.Command.self, from: Data(#"{"new_command":{}}"#.utf8)) == .other("new_command"))
        let source = Data(#"{"prose":{"prose":{"paragraphs":[{"parts":[{"words":{"text":"**publisher**"}},{"code":{"text":"\\u202e"}}]}]}}}"#.utf8)
        let decoded = try decoder.decode(Rules.Line.self, from: source)
        guard case let .prose(prose) = decoded else { Issue.record("Expected a prose line"); return }
        #expect(prose.paragraphs.first?.parts == [.words("**publisher**"), .code(#"\u202e"#)])
        #expect(!String(reflecting: decoded).contains("publisher"))
    }

    @Test func unknownWordsKeepTheRestOfTheTurnAndPayloadsStayPrivate() throws {
        let data = Data(#"""
        {"fetches":[{"id":1,"path":"/secret-path","longest_ms":100}],
         "asks":[{"id":2,"computer":"secret-computer","service":"new_service","operation":"new.call","params":"{}","longest_ms":200}],
         "calls":[],"open":[],"close":[3],"forget":[4],"store":[],
         "records":[{"key":"secret-key","record":"secret-record","sealed":"secret-seal"}],
         "unseal":[],"drop":[],"changed":["new_change","list"],"packages":[{"kind":"new-kind","name":"secret-name"}],"wake_at":55,
         "unexpected":[{"code":"new_code","part":"secret-part"}]}
        """#.utf8)
        let turn = try Bridge.decoder().decode(Rules.Turn.self, from: data)
        let ask = try #require(turn.asks.first)
        #expect(ask.service == .other("new_service"))
        #expect(ask.operation == .other("new.call"))
        #expect(turn.unexpected.first?.code == .other("new_code"))
        #expect(turn.changed == [.other("new_change"), .list])
        #expect(turn.packages == [.init(kind: "new-kind", name: "secret-name")])
        #expect(turn.close == [3] && turn.forget == [4] && turn.wakeAt == 55)
        #expect(turn.records.first?.sealed == "secret-seal")
        #expect(!String(reflecting: turn).contains("secret"))
        #expect(!String(reflecting: ask).contains("secret"))
        #expect(!String(reflecting: turn.fetches).contains("secret"))
        #expect(!String(reflecting: turn.records).contains("secret"))
    }
}
