import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AskDraftPageTests {
    @Test func aClosedAskShowsTheDraftAndCopiesItsText() async throws {
        let folder = try TestRenders.folder("iphone")
        for (style, category, name) in [
            (UIUserInterfaceStyle.light, UIContentSizeCategory.large, "light"),
            (.dark, .large, "dark"), (.light, .accessibilityExtraExtraExtraLarge, "largest-text"),
        ] {
            let fixture = try await Fixture(style: style, category: category)
            defer { fixture.close() }
            let copy = try #require(fixture.button("Copy"))
            let discard = try #require(fixture.button("Discard"))
            #expect(fixture.labels.contains("Your draft"))
            #expect(fixture.labels.contains(fixture.ask.question))
            #expect(fixture.labels.contains(Fixture.text))
            #expect(fixture.button("Send answer") == nil)
            #expect(copy.bounds.height >= 44 && discard.bounds.height >= 44)
            #expect(copy.convert(copy.bounds, to: fixture.window).maxX <= fixture.window.bounds.maxX)
            #expect(discard.convert(discard.bounds, to: fixture.window).maxX <= fixture.window.bounds.maxX)
            #expect(copy.accessibilityActivate())
            #expect(fixture.copied == [Fixture.text])
            #expect(await fixture.client.calls.isEmpty)
            if let folder {
                try await Task.sleep(for: .milliseconds(50))
                let capture = try UIKitComparison.capture(fixture.window)
                try capture.png.write(to: folder.appendingPathComponent("closed-ask-\(name).png"), options: .atomic)
            }
        }
    }

    @Test func discardNeedsConfirmationBeforeDeletingTheSavedFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let file = try #require(FileManager.default.contentsOfDirectory(
            at: fixture.directory, includingPropertiesForKeys: nil).first)
        #expect(fixture.button("Discard draft") == nil)
        try #require(fixture.button("Discard")).sendActions(for: .touchUpInside)
        #expect(fixture.button("Copy") == nil)
        #expect(FileManager.default.fileExists(atPath: file.path), "one tap must not remove the saved draft")
        try #require(fixture.button("Cancel")).sendActions(for: .touchUpInside)
        #expect(fixture.button("Discard draft") == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))

        try #require(fixture.button("Discard")).sendActions(for: .touchUpInside)
        try #require(fixture.button("Discard draft")).sendActions(for: .touchUpInside)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!fixture.labels.contains("Your draft"))
        #expect(fixture.labels.contains(fixture.ask.question))
        #expect(fixture.newEngine().preservedDraft(requestID: fixture.ask.requestID) == nil)
    }

    @Test(arguments: [false, true]) func anUnreadableAskStillShowsItsSavedQuestionAndDraft(offline: Bool) async throws {
        let fixture = try await Fixture(recordRead: offline ? .lost : .data(Data("null".utf8)))
        defer { fixture.close() }
        for _ in 0..<90 where fixture.button("Copy") == nil { try await Task.sleep(for: .milliseconds(10)) }
        let copy = try #require(fixture.button("Copy"))
        #expect(fixture.labels.contains(fixture.ask.question))
        #expect(fixture.labels.contains("Your draft"))
        #expect(fixture.button("Discard") != nil)
        #expect(copy.accessibilityActivate())
        #expect(fixture.copied == [Fixture.text])
        #expect(fixture.screen.children.isEmpty, "the draft does not depend on loading the ask record")
    }

    @Test func aReopenedAskRestoresItsEditorsWithoutConsumingTheDraft() async throws {
        let fixture = try await Fixture(closed: false)
        defer { fixture.close() }
        let page = try #require(fixture.screen.children.first as? AskDetailView)
        #expect(page.freeText == Fixture.answer)
        #expect(page.clarificationText == Fixture.clarification)
        #expect(!fixture.labels.contains("Your draft"))
        #expect(fixture.newEngine().preservedDraft(requestID: fixture.ask.requestID)?.text == Fixture.text)
        page.editClarification("")
        #expect(fixture.newEngine().preservedDraft(requestID: fixture.ask.requestID)?.text == Fixture.answer)
        page.editFreeText("")
        #expect(fixture.newEngine().preservedDraft(requestID: fixture.ask.requestID) == nil)
    }

    enum WayOut: CaseIterable { case pageLeft, appClosed }

    @Test(arguments: WayOut.allCases) func wordsTypedOnAnOpenAskAreThereWhenItIsOpenedAgain(wayOut: WayOut) async throws {
        let fixture = try await Fixture(closed: false, kept: false)
        defer { fixture.close() }
        try fixture.type(Fixture.answer, into: "free-answer")
        try fixture.type(Fixture.clarification, into: "clarification")
        switch wayOut {
        case .pageLeft: fixture.leave()
        case .appClosed: fixture.resignActive()
        }
        #expect(await WatchTestSupport.eventually { fixture.savedText == Fixture.text })
        let reopened = fixture.reopen()
        #expect(reopened.freeText == Fixture.answer)
        #expect(reopened.clarificationText == Fixture.clarification)
    }

    @Test func wordsDeletedAfterTheyWereSavedDoNotComeBack() async throws {
        let fixture = try await Fixture(closed: false, kept: false)
        defer { fixture.close() }
        try fixture.type(Fixture.answer, into: "free-answer")
        try fixture.type(Fixture.clarification, into: "clarification")
        fixture.resignActive()
        try #require(fixture.savedText == Fixture.text)
        try fixture.type("", into: "free-answer")
        try fixture.type("", into: "clarification")
        fixture.page.refreshContent()
        #expect(fixture.page.freeText.isEmpty && fixture.page.clarificationText.isEmpty)
        fixture.leave()
        #expect(fixture.savedText == nil)
        let reopened = fixture.reopen()
        #expect(reopened.freeText.isEmpty && reopened.clarificationText.isEmpty)
    }

    @Test func aQuestionSentAfterItWasSavedDoesNotComeBack() async throws {
        let reply = Data("""
        {"requestID":"release","thread":[{"who":"user","text":"\(Fixture.clarification)","atMs":1796600002000}]}
        """.utf8)
        let fixture = try await Fixture(closed: false, kept: false, replies: [.data(reply)])
        defer { fixture.close() }
        try fixture.type(Fixture.clarification, into: "clarification")
        fixture.resignActive()
        try #require(fixture.savedText == Fixture.clarification)
        try #require(fixture.button("Send question")?.accessibilityActivate() == true)
        try #require(await WatchTestSupport.eventually {
            fixture.page.clarificationText.isEmpty && !fixture.screen.engine.isSubmitting
        })
        fixture.leave()
        #expect(fixture.savedText == nil)
        #expect(fixture.reopen().clarificationText.isEmpty)
    }

    /// The question reached the computer, but the app closed before the reply.
    @Test func aQuestionTheComputerRecordedWithoutReplyingIsNotOfferedAgain() async throws {
        let fixture = try await Fixture(closed: false, kept: false, replies: [.lost])
        defer { fixture.close() }
        try fixture.type(Fixture.clarification, into: "clarification")
        try #require(fixture.button("Send question")?.accessibilityActivate() == true)
        try #require(await WatchTestSupport.eventually {
            await fixture.client.calls.count == 1 && !fixture.screen.engine.isSubmitting
        })
        fixture.resignActive()
        #expect(fixture.reopen().clarificationText == Fixture.clarification, "a question that may not have arrived is lost")

        let sentAt = try #require(await fixture.client.calls.first?.params["atMs"] as? Int64)
        let recorded = LiveUpdateTestRecords.decode("""
        {"requestID":"release","question":"How should we roll out the update?","askedAt":1796600000000,"askerSessionID":"ada",
         "thread":[{"who":"user","text":"\(Fixture.clarification)","atMs":\(sentAt)}]}
        """)
        #expect(fixture.reopen(recorded).clarificationText.isEmpty)
        #expect(fixture.savedText == nil)
    }

    @Test func theRecordedAnswerIsNotShownAsAnUnsentDraft() async throws {
        let fixture = try await Fixture(closed: false)
        defer { fixture.close() }
        let answered = LiveUpdateTestRecords.decode("""
        {"requestID":"release","question":"How should we roll out the update?","askedAt":1796600000000,"askerSessionID":"ada",
         "answeredAt":1796600001000,"answer":"\(Fixture.answer)"}
        """)
        _ = fixture.reopen(answered)
        #expect(fixture.savedText == Fixture.clarification, "only the question was never sent")
    }

    @MainActor private final class Fixture {
        static let clarification = "Can we check the rollout numbers first?"
        static let answer = "Start with a small group of readers."
        static var text: String { clarification + "\n\n" + answer }

        let directory = ReviewVectors.temporaryURL("ask-drafts")
        let window: UIWindow
        let ask: AskRequest
        let screen: AskRecordScreen
        let client: ReviewTestClient
        private weak var previous: UIWindow?
        var copied: [String] { clipboard.values }

        init(style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
             closed: Bool = true, kept: Bool = true, replies: [ReviewTestClient.Reply] = [],
             recordRead: ReviewTestClient.Reply? = nil) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            client = ReviewTestClient(recordRead.map { [$0] } ?? replies, computer: "studio")
            let resolved = #", "canceledAt":1796600001000,"resolution":"dismissed""#
            ask = LiveUpdateTestRecords.decode("""
            {"requestID":"release","question":"How should we roll out the update?","askedAt":1796600000000,
             "askerSessionID":"ada"\(closed ? resolved : "")}
            """)
            let store = AskDraftStore(directory: directory)
            let original = AskListViewModel(client: client, askDrafts: store)
            if kept { original.preserveDraft(for: ask, clarification: Self.clarification, answer: Self.answer) }
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true),
                askDrafts: AskDraftStore(directory: directory))
            let clipboard = Clipboard()
            self.clipboard = clipboard
            screen = AskRecordScreen(requestID: ask.requestID, engine: environment.projects.askEngine,
                initial: recordRead == nil ? ask : nil, computerNames: ["Studio"], environment: environment,
                activity: UserActivityMonitor(), sceneState: .background, now: { Date(timeIntervalSince1970: 1_796_603_000) },
                copyDraft: { clipboard.values.append($0) })
            window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            do {
                try await AppearanceProbe().show(screen, in: window)
            } catch {
                close()
                throw error
            }
        }

        @MainActor private final class Clipboard { var values: [String] = [] }
        private let clipboard: Clipboard

        func newEngine() -> AskListViewModel { AskListViewModel(client: client, askDrafts: AskDraftStore(directory: directory)) }

        /// The draft a new launch of the app reads from disk.
        var savedText: String? { newEngine().preservedDraft(requestID: ask.requestID)?.text }
        var page: AskDetailView { screen.children.first as! AskDetailView }

        func type(_ text: String, into key: String) throws {
            let editor = try #require(page.mentionEditors[key]?.editor)
            editor.text = text
            editor.delegate?.textViewDidChange?(editor)
        }

        func leave() {
            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
        }

        func resignActive() { NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil) }

        /// The ask's page as a new launch of the app builds it.
        func reopen(_ record: AskRequest? = nil) -> AskDetailView {
            let page = AskDetailView(model: newEngine(), ask: record ?? ask, sceneState: .background)
            page.loadViewIfNeeded()
            return page
        }

        private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
        var labels: [String] { WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel) }
        func button(_ title: String) -> AskPageButton? {
            descendants(screen.view).compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel == title }
        }

        func close() {
            window.isHidden = true
            previous?.makeKey()
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }
    }
}
