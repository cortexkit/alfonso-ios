import Foundation

/// When something was last read or happened, as a page says it.
enum CheckedTime {
    /// A list that was read more recently is the usual case, and a page doesn't say it.
    static let saysItsAge: TimeInterval = 10 * 60

    static func checked(_ date: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes == 0 { return String(localized: .Permissions.permCheckedNow) }
        if minutes < 60 { return String(localized: .Permissions.permCheckedMinutes(minutes: minutes)) }
        if minutes < 1_440 { return String(localized: .Permissions.permCheckedHours(hours: minutes / 60)) }
        let days = minutes / 1_440
        return String(localized: .Permissions.permCheckedDays(count: days))
    }

    static func clock(_ date: Date, locale: Locale = .current) -> String { SentenceValues(locale: locale).time(date) }

    /// The day of a time that isn't today's, with the year only if it's another one.
    static func otherDay(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard !calendar.isDate(date, inSameDayAs: now) else { return nil }
        var format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { format = format.year() }
        return date.formatted(format)
    }
}
