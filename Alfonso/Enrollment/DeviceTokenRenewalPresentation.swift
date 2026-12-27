import Foundation

/// The renewal trigger and its Settings estimate share this lead time.
enum DeviceTokenRenewalWindow {
    static let duration: TimeInterval = 30 * 24 * 60 * 60
}

/// Renewal status stays in plain language; persisted state omits wire bodies
/// and proof material.
func deviceTokenRenewalPresentation(
    token: String?, stateData: Data, now: Date,
    locale: Locale = .autoupdatingCurrent,
    timeZone: TimeZone = .autoupdatingCurrent
) -> String? {
    guard let token, let claims = try? RenewalTokenClaims.decode(token) else { return nil }

    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    if let state = try? JSONDecoder().decode(RenewalState.self, from: stateData),
       state.tokenID == claims.tokenID,
       let outcome = state.outcome {
        switch outcome {
        case let .renewed(date):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            if calendar.isDate(date, inSameDayAs: now) { return String(localized: .Enrollment.renewedToday) }
            formatter.dateStyle = .medium
            return String(localized: .Enrollment.renewedOn(date: formatter.string(from: date)))
        case let .paused(date):
            formatter.timeStyle = .short
            if date.timeIntervalSince(now) > 24 * 60 * 60 { formatter.dateStyle = .medium }
            return String(localized: .Enrollment.renewalPaused(time: formatter.string(from: date)))
        case let .stopped(reason):
            switch reason {
            case .deviceRemoved:
                return String(localized: .Enrollment.renewalRemoved)
            case .revoked:
                return String(localized: .Enrollment.renewalRevoked)
            case .authFailed:
                return String(localized: .Enrollment.renewalTokenRefused)
            case .accountNotActive:
                return String(localized: .Enrollment.renewalNotActive)
            case .signatureInvalid:
                return String(localized: .Enrollment.renewalKeyRefused)
            }
        case .storeFailed:
            return String(localized: .Enrollment.renewalNotSaved)
        case .invalidReply:
            return String(localized: .Enrollment.renewalUnclear)
        case .failed:
            return String(localized: .Enrollment.renewalFailed)
        }
    }

    let renewalDate = claims.expiry.addingTimeInterval(-DeviceTokenRenewalWindow.duration)
    guard renewalDate >= now else {
        return String(localized: .Enrollment.renewsNextOpen)
    }
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return String(localized: .Enrollment.renewsAround(date: formatter.string(from: renewalDate)))
}
