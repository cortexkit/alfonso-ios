#if DEBUG
import Observation
import SubcChatAskSupport
import UIKit

/// Leaves the availability follow-up pending after an attachment send fails, so
/// the failure state can be inspected without depending on a live daemon.
///
/// The launch argument `-send-failure-mode` picks the failure: `unreachable`
/// (nothing reached the computer, so the message waits and is retried),
/// `dropped` (the connection dropped mid-send), or by default a refusal.
private actor AttachmentSendFailureFixtureSender: AlfonChatSender {
    private var availabilityChecks = 0

    func availability() async -> AlfonChatAvailability {
        availabilityChecks += 1
        guard availabilityChecks > 1 else { return .available }
        try? await Task.sleep(for: .seconds(600))
        return .available
    }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        switch UserDefaults.standard.string(forKey: "send-failure-mode") {
        case "unreachable":
            throw UndispatchedCallError(ManagementCallError(
                message: "no dialable candidates (relay: rendezvous connect failed: "
                    + "upgradeFailed(urlErrorCode: Optional(-1009)) in phase connecting)"))
        case "dropped":
            throw ManagementCallError(message: "the session closed before the reply arrived")
        default:
            throw ManagementCallError(
                message: "session.enqueue_user_message: invalid_request: the message text or attached file was refused by the host",
                code: "invalid_request")
        }
    }
}

private actor AttachmentSendFailureFixtureClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "messages": (1...12).map { ordinal in
                [
                    "ordinal": ordinal,
                    "role": ordinal.isMultiple(of: 3) ? "user" : "assistant",
                    "text": "Fixture transcript row \(ordinal): readable content stays above the send error.",
                ] as [String: Any]
            },
            "nextBeforeOrdinal": 1,
            "acceptsAttachments": true,
            "acceptedMimeTypes": ["image/jpeg"],
        ])
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

@MainActor
enum ChatLaunchFixtures {
    static func attachmentFailure() -> UIViewController {
        let session = "attachment-send-failure-fixture"
        let composition = ChatCompositionCache.shared.composition(for: session)
        if composition.draft.isEmpty, composition.attachments.isEmpty {
            ChatCompositionCache.shared.setDraft("Large photo send", for: session)
            ChatCompositionCache.shared.setAttachments([
                MessageAttachment(mime: "image/jpeg", filename: "large-photo.jpg",
                                  data: Data(repeating: 0x41, count: 1_048_576)),
            ], for: session)
        }
        return UINavigationController(rootViewController: ConversationScreenController(
            label: "Attachment failure fixture", session: session,
            sender: AttachmentSendFailureFixtureSender(), client: AttachmentSendFailureFixtureClient(),
            levelWiring: .fixture(level: nil)))
    }
}

#endif
