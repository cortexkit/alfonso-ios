import Foundation

/// The expiry claim decoded from a stored device token, or a malformed-token result.
enum DeviceTokenExpiry: Equatable {
    case expiry(Date)
    case malformed

    /// Reads the token's expiry for display and scheduling only; this unverified
    /// claim must never be used to authorize a request or treat a bearer as valid.
    static func decode(_ token: String) -> DeviceTokenExpiry {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let body = decodeBase64URL(parts[0]),
              decodeBase64URL(parts[1]) != nil,
              String(data: body, encoding: .utf8) != nil,
              let object = try? JSONSerialization.jsonObject(with: body),
              let claims = object as? [String: Any],
              let millisecondsText = claims["expires_at_ms"] as? String,
              !millisecondsText.isEmpty,
              millisecondsText.utf8.allSatisfy({ (48...57).contains($0) }),
              let milliseconds = UInt64(millisecondsText)
        else {
            return .malformed
        }

        return .expiry(Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }

    private static func decodeBase64URL(_ value: Substring) -> Data? {
        let bytes = value.utf8
        guard !bytes.isEmpty,
              bytes.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 95
              })
        else {
            return nil
        }

        let remainder = bytes.count % 4
        guard remainder != 1 else { return nil }

        let standardBase64 = String(value)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddedBase64 = standardBase64 + String(repeating: "=", count: (4 - remainder) % 4)
        guard let data = Data(base64Encoded: paddedBase64), base64URLString(data) == value else {
            return nil
        }
        return data
    }

    private static func base64URLString(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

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
        return AccountTokenExpiryPresentation(text: "Account token expiry unknown.", isWarning: false)
    }

    let dateText = mediumDateString(expiry, locale: locale, timeZone: timeZone)
    guard expiry > now else {
        return AccountTokenExpiryPresentation(
            text: "Account token expired on \(dateText). Re-enroll to reconnect.",
            isWarning: true)
    }

    let secondsPerDay: TimeInterval = 24 * 60 * 60
    let remaining = expiry.timeIntervalSince(now)
    let warningWindow = TimeInterval(max(0, warningThresholdDays)) * secondsPerDay
    if remaining <= warningWindow {
        let days = Int(ceil(remaining / secondsPerDay))
        let span = days == 1 ? "1 day" : "\(days) days"
        return AccountTokenExpiryPresentation(
            text: "Account token expires in \(span). Re-enroll from this screen to keep connecting away from home.",
            isWarning: true)
    }

    return AccountTokenExpiryPresentation(text: "Account token expires \(dateText)", isWarning: false)
}

private func mediumDateString(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return formatter.string(from: date)
}
