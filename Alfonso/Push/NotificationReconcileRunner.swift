import CryptoKit
import Foundation
import UserNotifications

/// Clears displayed notifications whose questions no longer need an answer.
///
/// Bridges the decision in `NotificationReconcile` to the two system calls it
/// needs: reading what is on screen, and removing what is stale. Kept apart from
/// the rule so the rule stays testable — this half cannot run in a test, because
/// the notification centre is the device's.
enum NotificationReconcileRunner {
    /// Reads the notification centre, decides, and removes.
    ///
    /// Takes the pending asks rather than fetching them: the caller already
    /// holds a fleet snapshot, and a second read here could disagree with what
    /// the screen is showing.
    ///
    /// Does nothing when the pending set is unavailable, which is the rule's
    /// decision rather than this function's — a failed read is not evidence that
    /// anything resolved, and clearing on a blip would destroy questions that
    /// are still waiting. A list without the time it was asked for counts as
    /// unavailable.
    static func run(
        pending: PendingAsks,
        pendingElicitations: PendingAsks,
        asksRead: AnsweredListTimes?,
        cardsRead: AnsweredListTimes?,
        center: UNUserNotificationCenter = .current()
    ) async {
        let shown = await center.deliveredNotifications().map { (request: $0.request, arrivedAt: $0.date) }
        let requests = shown.map(\.request)
        var stale = staleNotificationIDs(
            in: requests, arrivals: Dictionary(shown.map { ($0.request.identifier, $0.arrivedAt) }, uniquingKeysWith: max),
            pending: asksRead == nil ? .unavailable : pending,
            pendingElicitations: cardsRead == nil ? .unavailable : pendingElicitations,
            asksRead: asksRead, cardsRead: cardsRead)
        let recorded = PushReplayMarks.shared()?.confirmationIdentifiers() ?? []
        stale += staleConfirmationIDs(in: requests, recordedIdentifiers: recorded)
        guard !stale.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: Array(Set(stale)))
    }

    /// The waiting-confirmation notifications the open-time sweep removes
    /// (`NotificationReconcile.staleConfirmationIDs`). Nothing is removed when
    /// the tap key can't be read, since no notification could then be told
    /// apart from an authenticated one.
    static func staleConfirmationIDs(
        in requests: [UNNotificationRequest], recordedIdentifiers: Set<String>, now: Date = Date(),
        tapKey: () throws -> SymmetricKey = { try PushTapKeyStore.shared.key() }
    ) -> [String] {
        guard let key = try? tapKey() else { return [] }
        return NotificationReconcile.staleConfirmationIDs(
            delivered: requests.map { deliveredNotification($0, tapKey: key) },
            recordedIdentifiers: recordedIdentifiers, now: now)
    }

    static func staleNotificationIDs(
        in requests: [UNNotificationRequest], arrivals: [String: Date] = [:],
        pending: PendingAsks, pendingElicitations: PendingAsks,
        asksRead: AnsweredListTimes? = nil, cardsRead: AnsweredListTimes? = nil,
        tapKey: () throws -> SymmetricKey = { try PushTapKeyStore.shared.key() }
    ) -> [String] {
        let key = pending != .unavailable || pendingElicitations != .unavailable ? try? tapKey() : nil
        return NotificationReconcile.staleNotificationIDs(
            delivered: requests.map {
                var notification = deliveredNotification($0, tapKey: key)
                notification.arrivedAt = arrivals[$0.identifier]
                return notification
            },
            pending: pending, pendingElicitations: pendingElicitations, asksRead: asksRead, cardsRead: cardsRead)
    }

    /// Removes the notifications for one named question.
    ///
    /// Used when a withdrawal names its own question, which is more direct than the
    /// sweep above: no fleet snapshot is needed, so this works on a woken app that
    /// has not polled and may have no network.
    ///
    /// Removes EVERY notification carrying that id rather than one. A question
    /// asked, withdrawn and asked again produces several, and leaving the earlier
    /// ones would show a reader questions that have already gone.
    ///
    /// Returns how many were removed. Zero is a real answer rather than a failure —
    /// the notification may already be gone — but the caller needs it, because a
    /// wake that changed nothing must not be reported to the system as productive.
    @discardableResult
    static func remove(
        askID: String,
        computerID: String?,
        center: UNUserNotificationCenter = .current()
    ) async -> Int {
        await remove(.ask(askID), computerID: computerID, center: center)
    }

    /// Removes the notifications for one consent request, on the same terms.
    @discardableResult
    static func remove(
        elicitationID: String,
        round: UInt64 = 0,
        computerID: String?,
        notificationID: String? = nil,
        center: UNUserNotificationCenter = .current()
    ) async -> Int {
        await remove(.elicitation(elicitationID), computerID: computerID, center: center,
                     round: round, notificationID: notificationID)
    }

    static func remove(
        agentMessageID: String, agentID: String, eventAtMs: Int64,
        computerID: String?,
        center: UNUserNotificationCenter = .current()
    ) async -> Int {
        await remove(.agentMessage(agentMessageID, agentID: agentID, eventAtMs: eventAtMs),
                     computerID: computerID, center: center)
    }

    /// Removes the one delivered waiting-confirmation alert a withdrawal
    /// names, on the same terms.
    static func remove(
        confirmationRef: String, notificationID: String,
        computerID: String?,
        center: UNUserNotificationCenter = .current()
    ) async -> Int {
        await remove(.confirmation(confirmationRef, notificationID: notificationID),
                     computerID: computerID, center: center)
    }

    /// Removes the notifications about posts and messages that were on screen
    /// in the app.
    static func remove(seen: SeenInApp.Seen, center: UNUserNotificationCenter = .current()) async {
        let delivered = await center.deliveredNotifications().map { deliveredNotification($0.request, tapKey: nil) }
        let matching = delivered.filter(seen.covers).map(\.id)
        guard !matching.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: matching)
    }

    static func roomPost(in info: [AnyHashable: Any]) -> DeliveredNotification.RoomPost? {
        guard info[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedRoom,
              let roomID = info[PushPayloadKeys.roomID] as? String,
              let seq = (info[PushPayloadKeys.postSeq] as? NSNumber)?.uint64Value else { return nil }
        return .init(roomID: roomID, seq: seq)
    }

    static func agentMessage(in info: [AnyHashable: Any]) -> DeliveredNotification.AgentMessage? {
        guard info[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedAgentMessage,
              let collapseID = info[PushPayloadKeys.agentMessageID] as? String,
              let agentID = info[PushPayloadKeys.agentMessageAgentID] as? String,
              let stamp = (info[PushPayloadKeys.agentMessageEventAtMs] as? NSNumber)?.int64Value else { return nil }
        return .init(collapseID: collapseID, agentID: agentID, eventAtMs: stamp,
                     callKey: info[PushPayloadKeys.agentMessageCallKey] as? String)
    }

    /// Reads what is displayed and removes what the withdrawal names, matched by
    /// `NotificationReconcile.notificationIDs(clearedBy:delivered:)` so an ask
    /// withdrawal and a consent withdrawal each clear only their own type.
    private static func remove(
        _ retraction: PushRetraction, computerID: String?, center: UNUserNotificationCenter,
        round: UInt64 = 0, notificationID: String? = nil
    ) async -> Int {
        guard let computerID, let key = try? PushTapKeyStore.shared.key() else { return 0 }
        let delivered = await center.deliveredNotifications().map { deliveredNotification($0.request, tapKey: key) }
        let matching = NotificationReconcile.notificationIDs(
            clearedBy: retraction, delivered: delivered, round: round, computerID: computerID,
            notificationID: notificationID)
        guard !matching.isEmpty else { return 0 }
        center.removeDeliveredNotifications(withIdentifiers: matching)
        return matching.count
    }

    static func deliveredNotification(_ request: UNNotificationRequest, tapKey: SymmetricKey?) -> DeliveredNotification {
        let info = request.content.userInfo
        let verified = tapKey.map { key in
            PushTapAuthentication.verifies(identifier: request.identifier, info: info, key: { key })
        } ?? false
        let verifiedComputerID = verified ? info[PushPayloadKeys.verifiedComputer] as? String : nil
        let reference = verified ? confirmationRef(in: info, verifiedComputerID: verifiedComputerID) : nil
        let expiry = (info[PushPayloadKeys.openedConfirmationExpiresAtMs] as? NSNumber)?.uint64Value
        let stage = info[PushPayloadKeys.extensionStage] as? String ?? ""
        return DeliveredNotification(
            id: request.identifier,
            askID: info[PushPayloadKeys.askID] as? String,
            elicitationID: verified ? info[PushPayloadKeys.elicitationID] as? String : nil,
            round: (info[PushPayloadKeys.round] as? NSNumber)?.uint64Value ?? 0,
            agentMessage: agentMessage(in: info),
            roomPost: roomPost(in: info),
            verifiedComputerID: verifiedComputerID,
            confirmationRef: reference,
            confirmationExpiresAtMs: reference != nil ? expiry : nil,
            verifiedOpened: verified && stage.hasPrefix("opened"))
    }

    /// The reference of an opened alert, only when its sealed computer is the
    /// computer whose key verified it.
    private static func confirmationRef(in info: [AnyHashable: Any], verifiedComputerID: String?) -> String? {
        guard info[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedConfirmation,
              let computer = info[PushPayloadKeys.openedConfirmationComputer] as? String,
              let verifiedComputerID, computer.utf8.elementsEqual(verifiedComputerID.utf8) else { return nil }
        return info[PushPayloadKeys.openedConfirmationRef] as? String
    }
}
