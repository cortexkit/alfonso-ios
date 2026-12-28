import Testing
import UIKit
@testable import Alfonso

/// One conversation screen with a composer, in its own window.
@MainActor
struct ComposerScreenFixture {
    let window: UIWindow
    let controller: AlfonChatViewController

    actor NeverRepliesClient: ManagementClient {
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

    init() throws {
        controller = AlfonChatViewController(
            agentLabel: "Test agent", session: "ses_accessory_\(UUID().uuidString)",
            sender: SilentSender(), client: NeverRepliesClient(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to attach the fixture to")
        window = UIWindow(windowScene: scene)
        // The whole screen, as the app's own window is: the bar stands on the
        // page's keyboard layout guide, which rests on the screen's home
        // indicator inset. A fixed iPhone-sized window matched only that one
        // simulator and failed on a larger one.
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
    }

    func finish() {
        controller.viewWillDisappear(false)
        window.isHidden = true
        window.rootViewController = nil
    }

    static func descendant<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = descendant(of: type, in: child) { return match }
        }
        return nil
    }
}

extension AlfonChatViewController {
    /// Where a test looks for the composer's views: the bar stands in the
    /// screen's own page.
    var composerSearchRoot: UIView { view }
}
