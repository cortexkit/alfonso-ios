import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An alert goes from the lock screen once its post or message was on screen
/// in the app.
@MainActor
@Suite(.serialized)
struct SeenInAppTests {
    private static func delivered(_ id: String, _ info: [AnyHashable: Any]) -> DeliveredNotification {
        DeliveredNotification(id: id, askID: nil, agentMessage: NotificationReconcileRunner.agentMessage(in: info),
                              roomPost: NotificationReconcileRunner.roomPost(in: info))
    }

    private static func post(_ room: String, _ seq: Int, stage: String = PushExtensionStage.openedRoom) -> [AnyHashable: Any] {
        [PushPayloadKeys.extensionStage: stage, PushPayloadKeys.roomID: room, PushPayloadKeys.postSeq: seq]
    }

    private static func message(_ callKey: String, stage: String = PushExtensionStage.openedAgentMessage) -> [AnyHashable: Any] {
        [PushPayloadKeys.extensionStage: stage, PushPayloadKeys.agentMessageID: "m:1", PushPayloadKeys.agentMessageAgentID: "agent",
         PushPayloadKeys.agentMessageEventAtMs: 1, PushPayloadKeys.agentMessageCallKey: callKey]
    }

    @Test func whatWasSeenCoversItsAlertsAndNoOthers() async throws {
        var cleared: [SeenInApp.Seen] = []
        let app = SeenInApp(pause: .zero) { cleared.append($0) }
        app.note(roomID: "rm_a", through: 6)
        app.note(roomID: "rm_a", through: 5)
        app.note(messages: ["ck_1", "ck_2"])
        #expect(await WatchTestSupport.eventually { cleared.count == 1 })
        app.note(messages: ["ck_2"])
        await WatchTestSupport.settle()
        #expect(cleared == [.init(posts: ["rm_a": 6], messages: ["ck_1", "ck_2"])], "each thing seen is cleared once, together")

        let alerts = [Self.delivered("older post", Self.post("rm_a", 4)), Self.delivered("post", Self.post("rm_a", 6)),
                      Self.delivered("newer post", Self.post("rm_a", 7)), Self.delivered("other room", Self.post("rm_b", 1)),
                      Self.delivered("unopened post", Self.post("rm_a", 4, stage: "entered")),
                      Self.delivered("message", Self.message("ck_1")), Self.delivered("newer message", Self.message("ck_3")),
                      Self.delivered("unopened message", Self.message("ck_1", stage: "entered")),
                      DeliveredNotification(id: "question", askID: "ask_1")]
        #expect(alerts.filter(app.seen.covers).map(\.id) == ["older post", "post", "message"])

        func arriving(_ fields: [String: Any]) throws -> Bool {
            app.seen.covers(plaintext: try JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try arriving(["kind": "room_mention", "roomId": "rm_a", "postSeq": 6, "eventAtMs": 1]))
        #expect(try !arriving(["kind": "room_mention", "roomId": "rm_a", "postSeq": 7, "eventAtMs": 1]))
        #expect(try !arriving(["kind": "delivery", "askId": "rm_a", "eventAtMs": 1]))
        func say(_ callKey: String) -> [String: Any] {
            ["kind": "agent_message", "agentId": "agent", "machineId": "machine", "callKey": callKey, "sessionId": "ses",
             "runner": "runner", "harness": "broca", "excerpt": "Done.", "level": "attention", "eventAtMs": 1,
             "sender": ["id": "agent", "kind": "agent", "name": "Cedar"]]
        }
        #expect(try arriving(say("ck_1")))
        #expect(try !arriving(say("ck_3")))
    }

    /// A chat reports its messages only while the person has it in front of
    /// them, and only those that are on screen.
    @Test func aChatReportsTheMessagesOnScreen() async throws {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0; layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero; layout.estimatedItemSize = .zero
        let list = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 400), collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        list.delegate = controller
        controller.install(on: list)
        list.prepareHeightsForWidth = { [weak controller] in controller?.prepareHeights(for: $0) }
        var reported: Set<String> = []
        controller.onMessagesSeen = { reported.formUnion($0) }

        let entries = try (0..<60).map { index -> AlfonChatEntry in
            let part = try #require(TranscriptSpokenMessage(wire: ["type": "message", "text": "Message \(index).", "callKey": "ck_\(index)"],
                                                            position: 0, precedingToolCount: 0))
            return .message(AgentTranscriptMessage(ordinal: Int64(index), role: "assistant", messageID: "msg_\(index)", text: "",
                                                   blockSummaries: []), part)
        }
        await controller.prepareHeightsGradually(for: entries, width: 390)
        let host = UIViewController()
        host.view.addSubview(list)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        controller.update(entries: entries,
            version: ChatDrawVersion(number: 60001),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        try #require(await WatchTestSupport.eventually { @MainActor in
            list.layoutIfNeeded()
            return !list.indexPathsForVisibleItems.isEmpty
        })
        #expect(reported.isEmpty, "a chat out of sight reported its messages")

        func onScreen() -> Set<String> { Set(list.indexPathsForVisibleItems.map { "ck_\($0.item)" }) }
        controller.setPageVisible(true)
        #expect(reported == onScreen() && reported.count < 60)
        controller.setPageVisible(false)
        let before = reported
        // The chat opened at its newest message and follows it until the
        // person scrolls up.
        list.sticksToBottom = false
        list.contentOffset = .zero
        list.layoutIfNeeded()
        #expect(reported == before)
        #expect(onScreen().contains("ck_0") && !before.contains("ck_0"))
        controller.setPageVisible(true)
        #expect(reported == before.union(onScreen()))
    }
}
