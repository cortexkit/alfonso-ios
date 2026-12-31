import Foundation

/// The words still used by the approval lists and dedicated card pages.
enum ElicitationCardPresentation {
    /// "Expires in 3 min", or "Expired" once the deadline has passed.
    static func expiryLine(expiresAtMs: Int64?, nowMs: Int64, showsSeconds: Bool = true) -> String? {
        guard let expiresAtMs else { return nil }
        let remaining = expiresAtMs - nowMs
        guard remaining > 0 else { return String(localized: .Elicitations.approvalExpired) }
        let time = countdown(remainingMs: showsSeconds ? remaining : max(60_000, remaining))
        return String(localized: .Elicitations.approvalExpiresIn(time: time))
    }

    /// A short remaining-time phrase: seconds under a minute, whole minutes
    /// under an hour, hours and minutes beyond. Rounded up, so a window never
    /// reads as shorter than it is.
    static func countdown(remainingMs: Int64) -> String {
        let seconds = max(1, (remainingMs + 999) / 1_000)
        if seconds < 60 { return String(localized: .Elicitations.countdownSeconds(count: Int(seconds))) }
        let minutes = (seconds + 59) / 60
        if minutes < 60 { return String(localized: .Elicitations.countdownMinutes(count: Int(minutes))) }
        let hours = minutes / 60
        let rest = minutes % 60
        return String(localized: rest == 0 ? .Elicitations.countdownHours(hours: String(hours))
            : .Elicitations.countdownHoursMinutes(hours: String(hours), minutes: Int(rest)))
    }

    /// The icon for a target, by its kind. An unknown kind gets a generic mark;
    /// the label is always what names it.
    static func targetIcon(kind: String) -> String {
        switch kind {
        case "site": return "globe"
        case "app": return "app.badge"
        case "machine": return "desktopcomputer"
        case "service": return "server.rack"
        default: return "scope"
        }
    }
}
