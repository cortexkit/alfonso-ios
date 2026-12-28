import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Draws the pages notes appear on, with invented content, for a person to
/// look at. Each is saved light and dark when `TestRenders` has a folder, and
/// its words are checked either way.
@MainActor @Suite(.serialized)
struct NotesPictureTests {
    private static let rail = "The rail is on the harbour side"
    private static let styles: [(UIUserInterfaceStyle, String)] = [(.light, "light"), (.dark, "dark")]

    private func draw(_ name: String, _ controller: @MainActor () async throws -> UIViewController,
                      prepare: @MainActor (UIWindow, UIViewController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (style, suffix) in Self.styles {
            let page = try await controller()
            try await AppearanceProbe.withWindow(in: scene, style: style, category: .large, make: { page }) { window, _ in
                try await prepare(window, page)
                try await Task.sleep(for: .milliseconds(300))
                let shot = try UIKitComparison.capture(window)
                if let folder = try TestRenders.folder("notes") {
                    try shot.png.write(to: folder.appendingPathComponent("\(name)-\(suffix).png"), options: .atomic)
                }
            }
        }
    }

    private func words(in window: UIWindow) -> [String] {
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        return views(window).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }
    }

    private func wait(for text: String, in window: UIWindow) async throws {
        let shown = await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return words(in: window).contains { $0.contains(text) }
        }
        try #require(shown, "\(text) isn't on the page: \(words(in: window))")
    }

    // MARK: The reader

    private func notes() throws -> [ReviewNote] {
        let juniper = ReviewAuthor(kind: "agent", id: HarbourWalk.agent.agentID)
        return try [
            HarbourWalk.note("n1", .question, on: Self.rail, "Is the rail on the right side?",
                             replies: [(juniper, "Walking down towards the water it is on your left: the harbour side is the left side of the ramp.")]),
            HarbourWalk.note("n2", .finding, on: "The stone lookout looks back over the masts", "Name what you can see from it."),
            HarbourWalk.note("n3", on: "from April to October", "Is March closed?"),
        ]
    }

    private func upperPath() throws -> ReviewNoteDraft {
        ReviewNoteDraft(clientNoteId: "d1", kind: .comment, anchor: try HarbourWalk.anchor("The upper path follows the cliff garden"),
                        text: "Say that the upper path has no steps.")
    }

    private func page(_ model: ReviewReaderModel, name: String = "handout.md", source: Bool = false) -> DocumentReaderPage {
        DocumentReaderPage(title: name, mime: source ? "text/html" : "text/markdown",
                           digest: "/srv/harbour-walk • \(AskDetailView.byteCountText(model.file.utf8.count))", noun: "file",
                           reading: source ? .source(model.file, line: nil) : .markdown(model.file), review: model)
    }

    @Test func aDocumentWithFourNotes() async throws {
        try await draw("document") {
            page(try await ReviewNumbersTestsHelpers.model(try notes(), drafts: [try upperPath()]))
        } prepare: { window, _ in
            try await wait(for: "Send to Juniper", in: window)
            #expect(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return ReviewNumbersTestsHelpers.views(window).filter { $0 is ReviewNoteDot }.count == 4
            })
        }
    }

    @Test func aPagesSourceWithANote() async throws {
        try await draw("source") {
            let note = try HarbourWalk.note("n1", on: "The upper path has no steps", in: HarbourWalk.page, "It has three at the gate.")
            return page(try await ReviewNumbersTestsHelpers.model([note], file: HarbourWalk.page, name: "leaflet.html"), name: "leaflet.html", source: true)
        } prepare: { window, _ in try await wait(for: "1 open note", in: window) }
    }

    private func sheet(_ name: String, showing text: String, notes: [ReviewNote],
                       _ make: @escaping @MainActor (ReviewReaderModel) -> UIViewController) async throws {
        try await draw(name) {
            page(try await ReviewNumbersTestsHelpers.model(notes, drafts: [try upperPath()]))
        } prepare: { window, page in
            let model = try #require(ReviewNumbersTestsHelpers.reader(in: page)?.model)
            let sheet = make(model)
            sheet.modalPresentationStyle = .pageSheet
            await withCheckedContinuation { done in page.present(sheet, animated: false) { done.resume() } }
            try await wait(for: text, in: window)
        }
    }

    @Test func aThreadWithAnAnswer() async throws {
        try await sheet("thread", showing: "Open · 1 answer", notes: try notes()) {
            ReviewNoteThread(model: $0, noteID: "n1", close: {})
        }
    }

    @Test func theListWithNotesNotInThisVersion() async throws {
        let earlier = HarbourWalk.text + "\n\n" + HarbourWalk.removed
        let gone = try HarbourWalk.note("n4", on: HarbourWalk.removed, in: earlier, "Can people cycle through here?")
        try await sheet("list", showing: "Can people cycle through here?", notes: try [notes()[0], notes()[1], gone]) {
            ReviewNotesList(model: $0, openMark: { _ in }, close: {})
        }
    }

    // MARK: The question

    private enum Outcome { case chosen, unreachable, without, refused, answerMissing }

    private func question(_ name: String, _ outcome: Outcome, showing text: String) async throws {
        AgentCreatureDirectory.shared.update([
            .init(agentID: HarbourWalk.agent.agentID, name: "Juniper", harness: "pi", session: "ses_juniper_walk", creature: nil),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        var phones: [NotesPhone] = []
        defer { phones.forEach { $0.remove() } }
        try await draw(name) {
            let phone = NotesPhone()
            phones.append(phone)
            try phone.write([try upperPath(), ReviewNoteDraft(clientNoteId: "d2", kind: .question, anchor: try HarbourWalk.anchor(Self.rail),
                                                              text: "Is the rail on the right side?")], on: HarbourWalk.handout)
            let record = try HarbourWalk.record(documents: [HarbourWalk.handout])
            let ask = try HarbourWalk.decoded(record)
            let computer = NotesComputer(ask: record)
            switch outcome {
            case .chosen: break
            case .unreachable, .without: await computer.setOffline(true)
            case .refused: await computer.fail(.reviewCreate, .refuses("file_unreadable"))
            case .answerMissing: await computer.fail(.askPersistAnswer, .refuses("busy_elsewhere"))
            }
            let environment = AppEnvironment(
                managementClient: computer, transportDescription: "Fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true),
                askDrafts: AskDraftStore(directory: phone.folder.appendingPathComponent("page")))
            return AskRecordScreen(requestID: ask.requestID, engine: try phone.engine(computer, ask: ask), initial: ask,
                                   computerNames: ["home-pc"], environment: environment, activity: UserActivityMonitor(),
                                   sceneState: .background, now: { Date(timeIntervalSince1970: 1_797_000_720) })
        } prepare: { window, page in
            let screen = try #require(page as? AskRecordScreen)
            let detail = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
            try await wait(for: "2 notes not sent", in: window)
            for _ in 0..<(outcome == .chosen ? 1 : 2) {
                let option = try #require(ReviewNumbersTestsHelpers.views(detail.view).compactMap { $0 as? AskPageButton }
                    .first { $0.accessibilityLabel?.hasPrefix("Request changes") == true })
                #expect(option.accessibilityActivate())
                #expect(await WatchTestSupport.eventually {
                    !screen.engine.isSubmitting && (screen.engine.armedAnswer != nil || outcome == .answerMissing)
                })
            }
            @MainActor func link() -> AskPageButton? {
                ReviewNumbersTestsHelpers.views(detail.view).compactMap { $0 as? AskPageButton }
                    .first { $0.accessibilityLabel == AskDocumentNotes.leaveOutTitle }
            }
            if outcome == .unreachable || outcome == .without {
                #expect(await WatchTestSupport.eventually { window.layoutIfNeeded(); return link() != nil })
            }
            if outcome == .without { #expect(try #require(link()).accessibilityActivate()) }
            try await wait(for: text, in: window)
        }
    }

    @Test func aQuestionAnsweredWithoutItsNotes() async throws {
        try await question("question-without", .without, showing: AskDocumentNotes.withoutText)
    }

    @Test func aQuestionWhoseNotesGoWithTheAnswer() async throws {
        try await question("question-chosen", .chosen, showing: "2 notes go with your answer")
    }

    @Test func aQuestionWhoseComputerCannotBeReached() async throws {
        try await question("question-unreachable", .unreachable, showing: AskDocumentNotes.unreachableText)
    }

    @Test func aQuestionWhoseNotesWereRefused() async throws {
        try await question("question-refused", .refused, showing: AskDocumentNotes.withoutText)
    }

    @Test func aQuestionWhoseNotesWentWithoutTheAnswer() async throws {
        try await question("question-answer-missing", .answerMissing, showing: AskDocumentNotes.answerMissingText)
    }
}
