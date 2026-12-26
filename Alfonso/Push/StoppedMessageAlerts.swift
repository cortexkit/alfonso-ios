import CryptoKit
import Foundation
import UserNotifications

/// One silent alert for each chat in which a message of the person's stopped
/// for good while they looked at something else. Without it, only the chat
/// itself says so, and the person goes on waiting for an answer.
///
/// A message that only waits gets none: it still goes out by itself. Neither
/// does one that may have arrived, because "couldn't be sent" could be wrong.
@MainActor
final class StoppedMessageAlerts {
    struct Chat: Hashable, Sendable {
        /// The Fonso's id. It stays when the Fonso moves and gets a new chat.
        let agentID: String?
        let session: String
        /// The paired computer the message was for (`PairedComputer.id`).
        var computer: String?

        fileprivate var key: String { agentID ?? session }

        fileprivate func isSame(as other: Chat) -> Bool {
            session == other.session || (agentID != nil && agentID == other.agentID)
        }
    }

    nonisolated static let identifierPrefix = "message-stopped."

    static var shared: StoppedMessageAlerts { AppStores.current.stoppedMessageAlerts }

    private struct Front {
        weak var screen: AnyObject?
        let chat: Chat
    }

    /// The chats in front of the person.
    private var inFront: [Front] = []
    private let name: (String) -> String?
    private let post: (UNNotificationRequest) -> Void
    private let remove: ([String]) -> Void
    private let tapKey: () throws -> SymmetricKey

    init(name: @escaping (String) -> String?, post: @escaping (UNNotificationRequest) -> Void,
         remove: @escaping ([String]) -> Void,
         tapKey: @escaping () throws -> SymmetricKey = { try PushTapKeyStore.shared.key() }) {
        self.name = name
        self.post = post
        self.remove = remove
        self.tapKey = tapKey
    }

    /// Alerts in the phone's own notification centre. The demo's stores and
    /// the tests' don't use this one.
    static func onThisPhone(name: @escaping (String) -> String?) -> StoppedMessageAlerts {
        StoppedMessageAlerts(name: name, post: { request in
            UNUserNotificationCenter.current().add(request)
        }, remove: { ids in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        })
    }

    func messageStopped(in chat: Chat) {
        guard !inFront.contains(where: { $0.screen != nil && $0.chat.isSame(as: chat) }) else { return }
        post(request(for: chat))
    }

    /// `screen` shows `chat` to the person now, or nothing any more. Seeing the
    /// chat says all that the alert had to say.
    func show(_ chat: Chat?, on screen: AnyObject) {
        guard inFront.first(where: { $0.screen === screen })?.chat != chat else { return }
        inFront.removeAll { $0.screen == nil || $0.screen === screen }
        guard let chat else { return }
        inFront.append(Front(screen: screen, chat: chat))
        // An alert from before its chat had a Fonso is kept under the session.
        remove(Array(Set([chat.key, chat.session]).map(Self.identifier)))
    }

    static func sentence(name: String?) -> String {
        name.map { "Your message to \($0) couldn't be sent" } ?? "Your message couldn't be sent"
    }

    private static func identifier(_ key: String) -> String { identifierPrefix + key }

    /// The same identifier for every message of a chat, so a second one takes
    /// the first one's place.
    private func request(for chat: Chat) -> UNNotificationRequest {
        let identifier = Self.identifier(chat.key)
        let content = UNMutableNotificationContent()
        content.body = Self.sentence(name: chat.agentID.flatMap(name))
        content.sound = nil
        // In the list, without lighting the screen.
        content.interruptionLevel = .passive
        if let agentID = chat.agentID {
            content.threadIdentifier = agentID
            var info: [AnyHashable: Any] = [
                PushPayloadKeys.extensionStage: PushExtensionStage.messageStopped,
                PushPayloadKeys.agentMessageAgentID: agentID,
                PushPayloadKeys.agentMessageSessionID: chat.session,
            ]
            info[PushPayloadKeys.verifiedComputer] = chat.computer
            // Signed as the notification extension signs its own, because a tap
            // names a computer only with that proof.
            if let key = try? tapKey() {
                info[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(identifier: identifier, info: info, key: key)
            }
            content.userInfo = info
        }
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }
}
