import Foundation

struct AccountTokenExpiryPresentation: Equatable {
    let text: String
    let isWarning: Bool
}

/// Converts the stored token's unverified expiry claim into a settings-row label.
/// The caller supplies the clock and warning window so presentation stays testable.
func accountTokenExpiryPresentation(
    for token: String?,
    now: Date,
    warningThresholdDays: Int = 14,
    locale: Locale = .autoupdatingCurrent,
    timeZone: TimeZone = .autoupdatingCurrent
) -> AccountTokenExpiryPresentation? {
    guard let token else { return nil }

    let expiry: Date
    switch DeviceTokenExpiry.decode(token) {
    case let .expiry(date):
        expiry = date
    case .malformed:
        return AccountTokenExpiryPresentation(text: String(localized: .Enrollment.tokenExpiryUnknown), isWarning: false)
    }

    let dateText = mediumDateString(expiry, locale: locale, timeZone: timeZone)
    guard expiry > now else {
        return AccountTokenExpiryPresentation(
            text: String(localized: .Enrollment.tokenExpired(date: dateText)),
            isWarning: true)
    }

    let secondsPerDay: TimeInterval = 24 * 60 * 60
    let remaining = expiry.timeIntervalSince(now)
    let warningWindow = TimeInterval(max(0, warningThresholdDays)) * secondsPerDay
    if remaining <= warningWindow {
        let days = Int(ceil(remaining / secondsPerDay))
        return AccountTokenExpiryPresentation(
            text: String(localized: .Enrollment.tokenExpiresDays(days: days)),
            isWarning: true)
    }

    return AccountTokenExpiryPresentation(text: String(localized: .Enrollment.tokenExpires(date: dateText)), isWarning: false)
}

private func mediumDateString(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return formatter.string(from: date)
}
