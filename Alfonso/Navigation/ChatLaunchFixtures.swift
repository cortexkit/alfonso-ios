#if DEBUG
import Observation
import SubcChatAskSupport
import UIKit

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

/// A chat whose computer isn't paired, with a photo that is ready to be sent, to look at how a message waits.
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
            client: AttachmentSendFailureFixtureClient(),
            levelWiring: .fixture(level: nil)))
    }
}

#endif
