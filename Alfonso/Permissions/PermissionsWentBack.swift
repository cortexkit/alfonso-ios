import Foundation

/// Somebody has put back an older copy of a computer's CortexKit folder, and its permissions with it. What was removed since that day
/// may count again, which nobody would notice from the list alone. The computer keeps this note until one of the person's devices ends it.
struct PermissionsWentBack: Codable, Equatable, Sendable {
    static let feature = "permissions-went-back"

    /// The day that the permissions are from. After several restores it's the oldest one that nobody has seen yet.
    let toMs: Int64
    /// Names this note. Ending it leaves a newer one open.
    let noticedAtMs: Int64

    init?(_ value: Any?) {
        guard let object = value as? [String: Any], let to = PermissionsReplyParser.integer(object["to_ms"]), to >= 0,
              let noticed = PermissionsReplyParser.integer(object["noticed_at_ms"]), noticed >= 0 else { return nil }
        (toMs, noticedAtMs) = (to, noticed)
    }

    /// "The permissions on home-pc were restored from 20 December. …", with the year when it's another one.
    func line(on computer: String, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(toMs) / 1_000)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        var day = style.day().month(.wide)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
        return String(localized: .Permissions.permWentBack(computer: computer, day: date.formatted(day)))
    }

    static let dismissTitle = String(localized: .Permissions.noticesDismiss)
    static let notDismissed = String(localized: .Permissions.permWentBackNotDismissed)
}

extension ManagementClient {
    /// Ends the note on every device. It changes no permission, and the computer asks the person for nothing. Ending it twice does no harm.
    func permissionsWentBackSeen(_ note: PermissionsWentBack) async throws {
        _ = try await callTracked(method: FedOperation.permissionsWentBackSeen.rawValue, params: ["noticed_at_ms": note.noticedAtMs])
    }
}
