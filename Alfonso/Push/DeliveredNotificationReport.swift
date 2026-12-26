import Foundation
import UserNotifications

/// What the device can say about the notifications currently on its screen.
///
/// The extension records how far it got in each notification's hidden data, and on
/// a physical device there is no other way to read it: the stored payload is only
/// reachable through the system's own API, from inside the app. Without this the
/// marker exists and cannot be read on the one device that matters.
enum DeliveredNotificationReport {

    /// One line per delivered notification, newest first.
    ///
    /// Reports the stage as the extension left it, and whether an ask id came
    /// through. `no marker` is itself the answer to the first question worth
    /// asking: the extension never ran, so the fault is the notification's shape,
    /// the entitlement, or the registration rather than anything about keys.
    /// The three fields this report reads from one delivered notification.
    ///
    /// The formatting below is written over this rather than over `UNNotification`,
    /// which cannot be constructed outside the system — so expressing it this way
    /// is what makes the report's wording testable at all.
    typealias Entry = (stage: String?, askID: String?, title: String)

    static func lines(from notifications: [UNNotification]) -> [String] {
        lines(entries: notifications.map { notification in
            let info = notification.request.content.userInfo
            return Entry(
                stage: info[PushPayloadKeys.extensionStage] as? String,
                askID: info[PushPayloadKeys.askID] as? String,
                title: notification.request.content.title)
        })
    }

    static func lines(entries: [Entry]) -> [String] {
        guard !entries.isEmpty else {
            return ["nothing on screen (a dismissed notification cannot be read back)"]
        }
        return entries.map { entry in
            // An absent marker is NAMED rather than left out. It is the most
            // informative value here — it means the extension never ran, which
            // points at the notification's shape or the registration rather than at
            // anything about keys — and an omitted field reads as nothing to say.
            let stage = entry.stage ?? "no marker"
            // The ask id is described rather than printed: it identifies a question,
            // this screen gets screenshotted, and presence is the whole diagnostic
            // value.
            let ask = entry.askID == nil ? "absent" : "present"
            return "\(stage) · ask \(ask) · \(entry.title)"
        }
    }

    /// Reads what is currently displayed.
    static func current() async -> [String] {
        let notifications = await UNUserNotificationCenter.current().deliveredNotifications()
        return lines(from: notifications)
    }
}
