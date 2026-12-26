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
            if calendar.isDate(date, inSameDayAs: now) { return "Renewed today." }
            formatter.dateStyle = .medium
            return "Renewed on \(formatter.string(from: date))."
        case let .paused(date):
            formatter.timeStyle = .short
            if date.timeIntervalSince(now) > 24 * 60 * 60 { formatter.dateStyle = .medium }
            return "Renewal paused: try again after \(formatter.string(from: date))."
        case let .stopped(reason):
            switch reason {
            case .deviceRemoved:
                return "This phone was removed from your account. Re-enroll to reconnect."
            case .revoked:
                return "This phone's sign-in is no longer valid. Re-enroll to reconnect."
            case .authFailed:
                return "Couldn't renew: the account no longer accepts this phone's token. Re-enroll."
            case .accountNotActive:
                return "Your account is not active. Restore your account, then re-enroll this phone."
            case .signatureInvalid:
                return "Couldn't renew: the account rejected this phone's key. Re-enroll."
            }
        case .storeFailed:
            return "Couldn't save the renewed account token. We'll try again when you reopen the app."
        case .invalidReply:
            return "Couldn't renew: the account returned an unexpected reply. We'll try again when you reopen the app."
        case .failed:
            return "Couldn't renew the account token. We'll try again when you reopen the app."
        }
    }

    let renewalDate = claims.expiry.addingTimeInterval(-DeviceTokenRenewalWindow.duration)
    guard renewalDate >= now else {
        return "Renews automatically the next time the app opens."
    }
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return "Renews automatically around \(formatter.string(from: renewalDate))."
}
