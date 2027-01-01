import Foundation

/// The address in the code that a new computer shows, `https://cortexkit.io/add#…`.
///
/// Somebody who scans the code with the Camera app is offered Alfonso by iOS, because our website names this app. The part after `#` is
/// the code's secret, and the app never takes it from there: otherwise a link in a message could start adding a stranger's computer. It
/// only opens its own scanner, and that reads the code from the screen that the phone is still pointed at.
enum AddComputerLink {
    static func isMeant(by activity: NSUserActivity) -> Bool {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let address = activity.webpageURL else { return false }
        return address.scheme?.lowercased() == "https" && address.host()?.lowercased() == "cortexkit.io"
            && address.port == nil && ["/add", "/add/"].contains(address.path())
    }
}
