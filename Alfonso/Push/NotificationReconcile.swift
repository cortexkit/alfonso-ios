import Foundation

/// A notification currently displayed on the device.
///
/// `askID` is absent when the payload could not be read — before first unlock,
/// or on a version the extension does not understand. The notification is still
/// on screen; the app simply cannot say what it is about.
struct DeliveredNotification: Equatable {
    struct AgentMessage: Equatable {
        let collapseID: String
        let agentID: String
        let eventAtMs: Int64
        /// Names the message in its Fonso's chat.
        var callKey: String? = nil
    }

    struct RoomPost: Equatable {
        let roomID: String
        let seq: UInt64
    }

    let id: String
    let askID: String?
    /// When iOS showed it, by the phone's clock.
    var arrivedAt: Date? = nil
    /// The consent request the notification is about, when it is one.
    var elicitationID: String? = nil
    var round: UInt64 = 0
    var agentMessage: AgentMessage? = nil
    var roomPost: RoomPost? = nil
    var verifiedComputerID: String? = nil
    /// The reference of an opened waiting-confirmation alert whose tap proof
    /// verified and whose sealed computer is its verified computer.
    var confirmationRef: String? = nil
    /// That alert's original expiry, under the same conditions.
    var confirmationExpiresAtMs: UInt64? = nil
    /// Whether the notification is one the extension opened (any opened
    /// stage) and its tap proof verifies.
    var verifiedOpened = false
}

/// What the app knows about which asks are still waiting.
///
/// Kept as a type rather than a set so a failed read cannot arrive as an empty
/// one. The two are opposite facts — "nothing is waiting" and "I could not
/// find out" — and a set has no way to tell them apart.
enum PendingAsks: Equatable {
    /// The pending list was read. These ids are still waiting on an answer.
    case known(Set<String>)
    /// The read failed. Nothing may be concluded from it.
    case unavailable
}

/// When the lists the app holds were asked for, by the phone's clock.
///
/// While a computer reports changes by itself (`WatchLoop`), its list is read
/// again only when something in it changes. So the one the app holds can be
/// hours old, and right after the app comes to the front it can miss what the
/// phone was alerted to meanwhile.
struct AnsweredListTimes: Equatable, Sendable {
    /// The oldest of `byComputer`, or of computers without a key.
    let oldest: Date
    let byComputer: [String: Date]

    /// Whether the list of the computer that sent `notification` was asked for
    /// after it arrived. Only then does a missing question mean that it's
    /// over, and not that the list is older than the question.
    func areNewer(than notification: DeliveredNotification) -> Bool {
        guard let arrived = notification.arrivedAt else { return false }
        return arrived < notification.verifiedComputerID.flatMap { byComputer[$0] } ?? oldest
    }
}

/// Decides which displayed notifications are about questions that no longer
/// need an answer.
///
/// This runs when the app opens, and it is the actual guarantee behind
/// withdrawal: the retract push is the fast path, but it arrives as a silent
/// wake the system may defer or drop, so a notification can outlive its ask.
enum NotificationReconcile {
    /// The displayed notifications one withdrawal removes: every notification
    /// about that record, matched on the data key of the record's own type.
    ///
    /// An ask and a consent request may share an id string, so an ask
    /// withdrawal compares only ask ids and a consent withdrawal only consent
    /// ids; neither can clear the other's notification.
    static func notificationIDs(
        clearedBy retraction: PushRetraction,
        delivered: [DeliveredNotification],
        round: UInt64 = 0,
        computerID: String? = nil,
        notificationID: String? = nil
    ) -> [String] {
        guard let computerID else { return [] }
        return delivered.compactMap { notification in
            guard notification.verifiedComputerID == computerID else { return nil }
            switch retraction {
            case let .ask(id):
                return notification.askID == id ? notification.id : nil
            case let .elicitation(id):
                guard notification.elicitationID == id, notification.round <= round,
                      notificationID.map({ $0.utf8.elementsEqual(notification.id.utf8) }) ?? true else { return nil }
                return notification.id
            case let .agentMessage(id, agentID, stamp):
                guard let message = notification.agentMessage,
                      notification.id == id, message.collapseID == id,
                      message.agentID == agentID, message.eventAtMs < stamp else { return nil }
                return notification.id
            case let .confirmation(reference, collapseID):
                // Only the authenticated alert with this reference and collapse
                // id, and no expiry check: a withdrawal after the deadline still
                // removes it.
                guard notification.confirmationRef.map({ $0.utf8.elementsEqual(reference.utf8) }) == true,
                      notification.id.utf8.elementsEqual(collapseID.utf8) else { return nil }
                return notification.id
            }
        }
    }

    /// The waiting-confirmation notifications to remove when the app opens:
    /// an authenticated opened alert whose original expiry has passed, and
    /// anything else iOS still shows under an identifier the extension
    /// recorded for a decrypted confirmation push (a refused replay, say, or
    /// the generic text iOS shows when the extension ran out of time). A
    /// verified opened notification of another kind is never touched, and
    /// nothing is removed by its outer identifier alone.
    static func staleConfirmationIDs(
        delivered: [DeliveredNotification], recordedIdentifiers: Set<String>, now: Date
    ) -> [String] {
        delivered.compactMap { notification in
            if notification.confirmationRef != nil, let expiry = notification.confirmationExpiresAtMs {
                return Date(timeIntervalSince1970: Double(expiry) / 1000) <= now ? notification.id : nil
            }
            guard !notification.verifiedOpened, recordedIdentifiers.contains(notification.id) else { return nil }
            return notification.id
        }
    }

    /// The ids to remove from the notification centre.
    ///
    /// Works backwards from what is displayed rather than forwards from the
    /// asks, because a collapse key is minted per ASKING: a question asked,
    /// withdrawn and asked again has several, so a pass that starts from the
    /// asks can only remove keys it predicted and leaves the rest on screen.
    ///
    /// `asksRead` and `cardsRead` say when the two lists were asked for. A
    /// notification that arrived later is left alone.
    static func staleNotificationIDs(
        delivered: [DeliveredNotification],
        pending: PendingAsks,
        pendingElicitations: PendingAsks = .unavailable,
        asksRead: AnsweredListTimes? = nil,
        cardsRead: AnsweredListTimes? = nil
    ) -> [String] {
        delivered.compactMap { notification in
            // Each notification is judged only against the read for its own
            // kind, and a failed read is not evidence that anything resolved:
            // concluding otherwise would clear the lock screen on a network
            // blip, destroying questions that are still waiting.
            if let askID = notification.askID {
                guard case let .known(pendingIDs) = pending, asksRead?.areNewer(than: notification) != false
                else { return nil }
                return pendingIDs.contains(askID) ? nil : notification.id
            }
            if let elicitationID = notification.elicitationID {
                guard case let .known(pendingIDs) = pendingElicitations,
                      cardsRead?.areNewer(than: notification) != false else { return nil }
                return pendingIDs.contains(elicitationID) ? nil : notification.id
            }
            // An unreadable payload is not a resolved ask. The common cause is
            // a locked phone, where the question is live and merely unreadable
            // until unlock — removing it would discard a waiting question on
            // the strength of not being able to read it.
            return nil
        }
    }
}
