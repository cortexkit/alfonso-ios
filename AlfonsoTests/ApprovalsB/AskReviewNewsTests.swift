import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A question says that its Fonso answered the person's notes or replaced a document, until the person has seen it here.
@MainActor
struct AskReviewNewsTests: AsyncPredicateTestWaits {
    private static let computer = "home-pc"

    @MainActor private struct Phone {
        let settings = MemorySettings()
        let viewed: ReviewViewedStore
        let news: AskReviewNews
        let directory = AgentCreatureDirectory()

        init() {
            viewed = ReviewViewedStore(defaults: settings)
            news = AskReviewNews(viewed: viewed, settings: settings)
            directory.update([.init(agentID: "agent-juniper", name: "Juniper", harness: "claude", session: "ses_juniper_walk", creature: nil)])
        }

        func lines(_ ask: AskRequest) -> AskReviewNews.Lines {
            news.lines(for: ask, on: AskReviewNewsTests.computer, in: directory, languages: ["en"])
        }
    }

    private func ask(_ reviews: [[String: Any]], before: [String] = []) throws -> AskRequest {
        var record = try #require(JSONSerialization.jsonObject(with: HarbourWalk.record(handoutBefore: before)) as? [String: Any])
        record["reviews"] = reviews
        return try HarbourWalk.decoded(JSONSerialization.data(withJSONObject: record))
    }

    @Test func answeredNotesStandOnTheListAndBesideTheDocumentUntilTheyWereShown() throws {
        let phone = Phone()
        let ask = try ask([["id": "rv", "artifact": HarbourWalk.handout, "lastAgentReplyAtMs": 5_000]])
        let new = phone.lines(ask)
        #expect(new.row?.text == "Juniper answered your notes")
        #expect(new.documents.mapValues(\.text) == [HarbourWalk.handout: "Juniper answered your notes"])
        #expect(new.gone == nil)

        phone.viewed.markOpened(computer: Self.computer, review: "rv", atMs: 5_000)
        #expect(phone.lines(ask) == .none)
        let later = try self.ask([["id": "rv", "artifact": HarbourWalk.handout, "lastAgentReplyAtMs": 5_001]])
        #expect(phone.lines(later).row != nil, "a second answer is new again")
    }

    @Test func aReplacedDocumentIsNewUntilItWasOpened() throws {
        let phone = Phone()
        let ask = try ask([], before: ["artifact-first"])
        #expect(phone.lines(ask) == .none, "nobody has read an earlier version here")
        phone.news.opened(artifact: "artifact-first", on: Self.computer)
        let new = phone.lines(ask)
        #expect(new.row?.text == "Juniper changed the document")
        #expect(new.documents.mapValues(\.text) == [HarbourWalk.handout: "Juniper changed the document"])
        phone.news.opened(artifact: HarbourWalk.handout, on: Self.computer, at: Date().addingTimeInterval(1))
        #expect(phone.lines(ask) == .none)
    }

    @Test func notesOnADocumentThatIsGoneAreSaidByTheQuestion() throws {
        let phone = Phone()
        let ask = try ask([["id": "rv", "artifact": "artifact-gone", "lastAgentReplyAtMs": 5_000]])
        let new = phone.lines(ask)
        #expect(new.row?.text == "Juniper answered your notes")
        #expect(new.documents.isEmpty)
        #expect(new.gone?.review == "rv" && new.gone?.opens == true)
        phone.news.leftQuestion(ask, on: Self.computer)
        #expect(phone.lines(ask) == new, "it can be opened, so having seen the question isn't enough")

        let unnamed = try self.ask([["id": "rv", "lastAgentReplyAtMs": 5_000]])
        #expect(phone.lines(unnamed).gone?.opens == false)
        phone.news.leftQuestion(unnamed, on: Self.computer)
        #expect(phone.lines(unnamed) == .none)
    }

    @Test func whoeverShowsALineHearsWhenItEnds() async throws {
        let phone = Phone()
        let ask = try ask([["id": "rv", "artifact": HarbourWalk.handout, "lastAgentReplyAtMs": 5_000]], before: ["artifact-first"])
        for end in [{ phone.viewed.markOpened(computer: Self.computer, review: "rv", atMs: 5_000) },
                    { phone.news.opened(artifact: HarbourWalk.handout, on: Self.computer) }] {
            let changed = LockedValue(false)
            withObservationTracking { _ = phone.lines(ask) } onChange: { changed.withLock { $0 = true } }
            end()
            #expect(changed.withLock { $0 })
        }
    }

    /// The computer's own answers, with its placeholders filled in.
    @Test func theRecordedQuestionsReadTheSame() throws {
        func recorded(_ name: String) throws -> AskRequest {
            var text = try String(contentsOf: TestFolders.fixtures.appendingPathComponent("ask-review-news-v1/\(name).json"), encoding: .utf8)
            for (place, time) in [("served-at", 5_000), ("revised-at", 6_000), ("notice-at", 7_000)] {
                text = text.replacingOccurrences(of: "\"<\(place)>\"", with: "\(time)")
            }
            let file = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let list = try #require((file["list"] as? [String: Any])?["reply"] as? [Any])
            return try JSONDecoder().decode([AskRequest].self, from: JSONSerialization.data(withJSONObject: list))[0]
        }
        let phone = Phone()
        #expect(phone.lines(try recorded("before-review")) == .none)
        #expect(phone.lines(try recorded("open-notes")) == .none)
        let answered = try recorded("after-replies")
        let document = try #require(answered.attachments?.first?.artifactID)
        #expect(phone.lines(answered).row != nil && phone.lines(answered).documents[document] != nil)
        #expect(phone.lines(try recorded("changed-document")).row != nil)
    }

    /// `TEST_RUNNER_MOCK_RENDER_DIR` names the folder for the pictures.
    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("ask-review-news") else { return }
        let phone = NotesPhone()
        defer { phone.remove() }
        AgentCreatureDirectory.shared.update([.init(agentID: "agent-juniper", name: "Juniper", harness: "claude", session: "ses_juniper_walk", creature: nil)])
        let renders = AccountDeletionRenderTests()
        for (look, style, category) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                                        ("largest-text", .light, .accessibilityExtraExtraExtraLarge)] {
            for (name, artifact) in [("answered", HarbourWalk.handout), ("gone", "artifact-gone")] {
                let ask = try ask([["id": "rv", "artifact": artifact, "lastAgentReplyAtMs": 5_000]])
                let engine = try phone.engine(NotesComputer(ask: HarbourWalk.record()), ask: ask)
                let page = AskDetailView(model: engine, ask: ask, sceneState: .background)
                try await renders.draw("page-\(name)-\(look)", page: page, style: style, category: category, into: folder) { _ in }
            }
            let host = UIViewController()
            host.view.backgroundColor = AgentPagePalette.UIColors.paper
            var item = AgentPagePresentation.NeedsYouItem(source: .ask(requestID: HarbourWalk.ask), question: "Can the handout go to the printer like this?",
                                                          options: [], isBlocking: true, isHardToUndo: false, raisedAtMs: nil)
            item.news = PermissionText("Juniper answered with a new version")
            try await renders.draw("row-\(look)", page: host, style: style, category: category, into: folder) { page in
                let note = NeedsYouNoteView()
                let content = NeedsYouNoteView.Content(item: item, question: NSAttributedString(string: item.question, attributes: [.font: BellDrawing.question]), age: "3h")
                let width = page.view.bounds.width - 40
                note.configure(content, width: width) { _ in }
                note.frame = CGRect(x: 20, y: 80, width: width, height: NeedsYouNoteView.height(content, width: width))
                page.view.addSubview(note)
            }
        }
    }
}
