import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// While the first page loads, the empty state stands in for the conversation
/// and must stand where the conversation would: above the composer, and above
/// the keyboard when one is up. Centred in the whole view instead, its spinner
/// sat under the keyboard at exactly the moment the reader was watching for it.
@MainActor
@Suite(.serialized)
struct EmptyStateClearanceTests {

    /// The empty state ends above the capsule at rest, and follows it up when
    /// the bar grows. A unit test can't raise a keyboard, and the page's
    /// keyboard layout guide follows only the real one, so the bar grows by a
    /// draft of several lines instead: a keyboard and a taller bar both reach
    /// the empty state as a change of the conversation's clearance.
    @Test func theLoadingStateClearsTheComposer() async throws {
        let screen = try makeLoadingScreen()
        defer { screen.window.isHidden = true }

        let emptyState = try #require(
            descendant(of: TranscriptEmptyStateView.self, in: screen.window))
        #expect(!emptyState.isHidden, "the first page never arrives, so the empty state must show")
        let field = try #require(descendant(of: ComposerTextField.self, in: screen.controller.view))
        // The field sits in the capsule's content view.
        let capsule = try #require(field.superview?.superview)

        let restingBottom = emptyState.convert(emptyState.bounds, to: nil).maxY
        let restingCapsuleTop = capsule.convert(capsule.bounds, to: nil).minY
        #expect(restingBottom <= restingCapsuleTop + 0.5, """
            at rest the empty state ends at \(restingBottom), below the capsule's top \
            \(restingCapsuleTop)
            """)

        field.text = "one\ntwo\nthree\nfour"
        screen.controller.textViewDidChange(field)
        let raised = await eventually {
            screen.window.layoutIfNeeded()
            let capsuleTop = capsule.convert(capsule.bounds, to: nil).minY
            let bottom = emptyState.convert(emptyState.bounds, to: nil).maxY
            return capsuleTop < restingCapsuleTop && bottom <= capsuleTop + 0.5
        }
        let capsuleTop = capsule.convert(capsule.bounds, to: nil).minY
        #expect(capsuleTop < restingCapsuleTop, "setup: four lines didn't grow the bar")
        #expect(raised, """
            the bar grew but the empty state did not follow: bottom \
            \(emptyState.convert(emptyState.bounds, to: nil).maxY), capsule top \(capsuleTop)
            """)
    }

    /// Polls a condition across main-actor turns for up to two seconds.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: Fixture

    private struct LoadingScreen {
        let window: UIWindow
        let controller: AlfonChatViewController
    }

    /// A client whose first page never comes back, so the screen stays in its
    /// loading state for as long as the test looks at it.
    private actor NeverRepliesClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await Task.sleep(for: .seconds(3_600))
            return Data()
        }

        /// A watch that opens and never says a word.
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch { ScriptedWatch() }

        func isOperationAvailable(_ method: String) async -> Bool { true }
    }

    private actor SilentSender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(
            _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
        ) async throws -> EnqueueMessageOutcome { .delivered }
    }

    private func makeLoadingScreen() throws -> LoadingScreen {
        let session = "ses_empty_state_\(UUID().uuidString)"
        let controller = AlfonChatViewController(
            agentLabel: "Test agent", session: session, sender: SilentSender(),
            client: NeverRepliesClient(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to attach the fixture to")
        let window = UIWindow(windowScene: scene)
        // The screen's own size: the bar rests on the screen's home indicator
        // inset.
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)
        window.layoutIfNeeded()
        return LoadingScreen(window: window, controller: controller)
    }

    private func descendant<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let match = descendant(of: type, in: subview) { return match }
        }
        return nil
    }
}
