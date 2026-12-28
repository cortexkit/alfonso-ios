import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Which displayed notifications get removed when the app opens.
///
/// The rule decides what disappears from a lock screen, so both directions of
/// error are real: removing a live question loses it silently, and keeping a
/// dead one is the failure the whole retraction path exists to prevent.
struct NotificationReconcileTests {
    private func note(_ id: String, _ askID: String?) -> DeliveredNotification {
        DeliveredNotification(id: id, askID: askID)
    }

    /// A notification whose ask is still waiting stays on screen.
    @Test func aRetractionCannotClearACardWithNoVerifiedOrigin() {
        let banner = DeliveredNotification(id: "card-banner", askID: nil, elicitationID: "card-1", round: 1)
        #expect(NotificationReconcile.notificationIDs(clearedBy: .elicitation("card-1"),
                                                       delivered: [banner], round: 1).isEmpty)
        let originA = DeliveredNotification(id: "a", askID: nil, elicitationID: "card-1", round: 1, verifiedComputerID: "a")
        let originB = DeliveredNotification(id: "b", askID: nil, elicitationID: "card-1", round: 1, verifiedComputerID: "b")
        #expect(NotificationReconcile.notificationIDs(clearedBy: .elicitation("card-1"),
            delivered: [banner, originA, originB], round: 1, computerID: "a") == ["a"])
    }

    @Test func aPendingAskKeepsItsNotification() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", "ask_a")],
            pending: .known(["ask_a"]))

        #expect(stale.isEmpty)
    }

    /// A notification whose ask has resolved is removed.
    @Test func aResolvedAskLosesItsNotification() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", "ask_a")],
            pending: .known(["ask_b"]))

        #expect(stale == ["n1"])
    }

    /// The case a forward pass gets wrong: a question asked, withdrawn and asked
    /// again carries a different collapse key each time, so an older delivered
    /// notification for the same ask id is still on screen. Both must go when
    /// the ask resolves, and a pass that starts from the asks removes only the
    /// key it knows about.
    @Test func everyNotificationForOneResolvedAskIsRemoved() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("asking_1", "ask_a"), note("asking_2", "ask_a")],
            pending: .known([]))

        #expect(Set(stale) == ["asking_1", "asking_2"])
    }

    /// A failed read of the pending list must remove nothing. Treating it as an
    /// empty list would clear every notification on a network blip, discarding
    /// questions that are still waiting for an answer.
    @Test func anUnavailablePendingListRemovesNothing() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", "ask_a"), note("n2", "ask_b")],
            pending: .unavailable)

        #expect(stale.isEmpty, "a failed read is not evidence that anything resolved")
    }

    /// An empty pending list is a genuine answer and does resolve everything —
    /// the counterpart to the test above, so the two states cannot be conflated
    /// by an implementation that ignores the distinction.
    @Test func agenuinelyEmptyPendingListResolvesEverything() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", "ask_a"), note("n2", "ask_b")],
            pending: .known([]))

        #expect(Set(stale) == ["n1", "n2"])
    }

    /// A notification the app could not read is left alone. The usual cause is a
    /// locked phone, where the question is live and merely unreadable until
    /// unlock; removing it would discard a waiting question on the strength of
    /// not being able to read it.
    @Test func anUnreadableNotificationIsKept() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", nil)],
            pending: .known([]))

        #expect(stale.isEmpty)
    }

    /// Studio's list was asked for at 12:00:10. A question that reached the
    /// phone after that isn't in it, though it's still waiting. The VM's list
    /// was asked for an hour earlier, because nothing in it has changed since.
    @Test func anAlertNewerThanItsComputersListStays() {
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        func alert(_ id: String, after seconds: TimeInterval, from computer: String?, card: Bool = false) -> DeliveredNotification {
            .init(id: id, askID: card ? nil : id, arrivedAt: noon + seconds, elicitationID: card ? id : nil,
                  verifiedComputerID: computer)
        }
        let read = AnsweredListTimes(oldest: noon - 3_600, byComputer: ["studio": noon + 10, "vm": noon - 3_600])
        for card in [false, true] {
            let stale = NotificationReconcile.staleNotificationIDs(
                delivered: [alert("before", after: 9, from: "studio", card: card), alert("after", after: 11, from: "studio", card: card),
                            alert("vm", after: 9, from: "vm", card: card), alert("vm-old", after: -3_601, from: "vm", card: card),
                            alert("unknown", after: 9, from: nil, card: card), alert("unknown-old", after: -3_601, from: nil, card: card)],
                pending: .known([]), pendingElicitations: .known([]), asksRead: read, cardsRead: read)
            #expect(stale == ["before", "vm-old", "unknown-old"])
        }
        #expect(NotificationReconcile.staleNotificationIDs(
            delivered: [note("no arrival time", "ask_a")], pending: .known([]), asksRead: read).isEmpty)
    }

    /// Unreadable notifications do not mask readable ones in the same pass.
    @Test func anUnreadableNotificationDoesNotBlockOthers() {
        let stale = NotificationReconcile.staleNotificationIDs(
            delivered: [note("n1", nil), note("n2", "ask_a")],
            pending: .known([]))

        #expect(stale == ["n2"])
    }
}
