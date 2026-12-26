import UIKit

/// One piece of an agent's delegated work as a transcript to read, opened
/// from the agent's details page (`WorkTranscriptRoute`).
///
/// It is the chat screen without its message bar: the same rows, paging up
/// through older messages, and live text while the worker runs. Its reads go
/// to Occipital (`ModuleRoutedClient.sessionReader`) with the worker's
/// registered harness and chat id, not the name of its runner.
enum WorkTranscriptViewController {
    /// The client of the computer the route names, or nil when no paired
    /// computer has that key any more. No other computer's client stands in:
    /// the session is on that computer alone.
    @MainActor static func make(route: WorkTranscriptRoute, client: (any ManagementClient)?,
                               levelWiring: ChatLevelWiring,
                               pushPeerThread: @escaping (PeerThreadRoute) -> Void) -> UIViewController {
        if let client, let reader = ModuleRoutedClient.sessionReader(over: client) {
            return ConversationScreenController(label: route.title, session: route.session,
                sender: ReadOnlyChatSender(), client: reader, harness: route.harness,
                readOnly: true, levelWiring: levelWiring, pushPeerThread: pushPeerThread)
        } else {
            // The route is made only for a paired computer whose client can
            // route reads, so this shows when that computer was unpaired
            // after the route was made.
            return WorkTranscriptUnavailableController()
        }
    }
}

final class WorkTranscriptUnavailableController: UIViewController {
    private let message = PaperText.label("This transcript can't be opened from this phone.", color: AgentPagePalette.UIColors.inkSoft)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        message.font = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)
        message.isAccessibilityElement = true
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            message.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 24),
            message.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24),
        ])
    }
}

/// The sender of a screen nobody writes to: it never offers sending, and
/// refuses a send without reaching any computer.
struct ReadOnlyChatSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .notPermitted }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(ManagementCallError(message: "this transcript only reads"))
    }
}
