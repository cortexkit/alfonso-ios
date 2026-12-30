import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A session's system prompt shows folded in the transcript, as one card that
/// opens the whole prompt, rather than as thousands of words at the top of a
/// worker's transcript.
@MainActor
@Suite("system prompt row")
struct SystemPromptRowTests {
    private func descendants<T>(of type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { view in
            let current = (view as? T).map { [$0] } ?? []
            return current + descendants(of: type, in: view)
        }
    }

    private func turn(role: String, text: String) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: 0, role: role, text: text, blockSummaries: [])
    }

    private static let longPrompt = Array(
        repeating: "## Role\nYou are Mason, a non-interactive editing worker.\n", count: 400
    ).joined()

    /// The row is the same height whatever the prompt holds, so a long prompt
    /// costs the transcript one short card.
    @Test func aSystemTurnIsOneShortRowWhateverItsLength() {
        let width: CGFloat = 402
        let folded = TranscriptRowView.verticalPadding * 2 + SystemPromptRowView.height
        for text in ["Be brief.", Self.longPrompt] {
            let height = TranscriptRowView.height(entry: .turn(turn(role: "system", text: text)), width: width)
            #expect(height == ceil(folded), "a system prompt row measured \(height)pt")
        }
    }

    /// It draws the card and not the prompt, at exactly the height it
    /// promised, because the transcript sizes every row before drawing it.
    @Test func theRowDrawsTheCardAtItsPromisedHeight() {
        let width: CGFloat = 402
        let entry = AlfonChatEntry.turn(turn(role: "system", text: Self.longPrompt))
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: .zero)
        row.render(entry: entry) { _ in }
        row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        row.layoutIfNeeded()
        let drawn = row.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height

        #expect(abs(promised - drawn) < 1, "promised \(promised)pt, drew \(drawn)pt")
        #expect(descendants(of: SystemPromptRowView.self, in: row).count == 1)
        #expect(descendants(of: AgentTurnBodyView.self, in: row).isEmpty, "the prompt's text was drawn in line")
    }

    /// Tapping the card opens that turn's prompt.
    @Test func tappingTheCardOpensItsPrompt() throws {
        let message = turn(role: "system", text: "Role\nYou are Mason.")
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 80))
        var opened: [String] = []
        row.render(
            entry: .turn(message),
            onSelectSystemPrompt: { opened.append($0.text) }
        ) { _ in }
        let card = try #require(descendants(of: SystemPromptRowView.self, in: row).first)
        card.sendActions(for: .touchUpInside)
        #expect(opened == ["Role\nYou are Mason."])
    }

    /// Only the system prompt folds: an agent's reply still draws its words.
    @Test func anAgentReplyStillDrawsItsWords() {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 80))
        row.render(entry: .turn(turn(role: "assistant", text: "Done, and tested."))) { _ in }
        #expect(descendants(of: SystemPromptRowView.self, in: row).isEmpty)
        #expect(descendants(of: AgentTurnBodyView.self, in: row).count == 1)
    }

    /// A tap reaches the chat screen, which opens the reader. The cells and
    /// the screen are wired in the chat screen's source, which no unit test
    /// builds end to end, so the source is checked.
    @Test func theChatScreenOpensTheReaderFromATappedCard() throws {
        let source = try AlfonChatSource.read()
        let cellHandsOn = "onSelectSystemPrompt: { [weak self] message in\n"
            + String(repeating: " ", count: 16) + "self?.onSelectSystemPrompt?(message)"
        let screenOpens = "controller.onSelectSystemPrompt = { [weak self] message in\n"
            + String(repeating: " ", count: 12) + "self?.presentSystemPrompt(message)"
        #expect(source.contains(cellHandsOn), "the transcript's cells don't hand a tapped card to the collection")
        #expect(source.contains(screenOpens), "the chat screen doesn't open the reader for a tapped card")
    }

    @Test func theCardNamesThePromptsLength() {
        #expect(SystemPromptRowView.detail(for: "") == "Empty")
        #expect(SystemPromptRowView.detail(for: "Hello") == "1 word")
        #expect(SystemPromptRowView.detail(for: "You are\nMason, a worker.") == "5 words")
        // The count is grouped as the phone's region writes numbers, such as
        // "1,842" or "1.842".
        #expect(SystemPromptRowView.detail(for: Array(repeating: "word", count: 1842).joined(separator: " "))
                == "\(1842.formatted(.number.grouping(.automatic))) words")
    }
}

/// The chat screen pushed in a navigation stack, as a worker's transcript is,
/// keeps an inline bar. A bar that kept room for a large title left a blank
/// band under it while the conversation sat at its top, and collapsed and
/// reopened that band as live updates moved the conversation, so the whole
/// transcript moved up and down every few seconds during a run.
@MainActor
@Suite(.serialized)
struct ChatScreenBarTests {
    @Test func thePushedChatScreenKeepsAnInlineBar() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to host the screen in")
        let screen = makeIsolatedConversationScreen {
            ConversationScreenController(label: "Worker", session: "bar-test-\(UUID().uuidString)",
                client: ProjectsFixtureClient(), harness: "broca", readOnly: true, levelWiring: .fixture())
        }
        let host = UINavigationController(rootViewController: UIViewController())
        host.navigationBar.prefersLargeTitles = true
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        host.pushViewController(screen, animated: false)
        let shown = try #require(host.topViewController, "the screen's navigation stack never appeared")
        #expect(shown.navigationItem.largeTitleDisplayMode == .never,
                "the chat screen's bar keeps room for a large title")
    }

}
