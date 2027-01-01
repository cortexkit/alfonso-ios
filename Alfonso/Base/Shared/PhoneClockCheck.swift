import Foundation

/// Whether this phone's clock runs ahead, judged by the time that CortexKit's
/// services put into the `Date` header of their replies.
///
/// A pairing code is good for a few minutes only. On a phone that is ahead of
/// the time every code looks expired, and a new one doesn't help.
package final class PhoneClockCheck: Sendable {
    package static let shared = PhoneClockCheck()

    /// A reply takes time, and nobody's clock is exact.
    package static let tolerance: TimeInterval = 120

    private struct Reading {
        let serviceTime: Date
        /// Runs on while the phone sleeps, and doesn't follow when somebody
        /// sets the time.
        let at: ContinuousClock.Instant
    }

    private let last = LockedValue<Reading?>(nil)

    package func note(_ response: URLResponse, at instant: ContinuousClock.Instant = .now) {
        guard let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date"),
              let time = Self.time(in: header) else { return }
        last.withLock { $0 = Reading(serviceTime: time, at: instant) }
    }

    /// False as long as no service has answered.
    package func runsAhead(phoneTime: Date, at instant: ContinuousClock.Instant = .now) -> Bool {
        guard let last = last.withLock({ $0 }) else { return false }
        let passed = last.at.duration(to: instant) / .seconds(1)
        return phoneTime.timeIntervalSince(last.serviceTime) - passed > Self.tolerance
    }

    /// By how many milliseconds the right time is ahead of this phone's, and nil as long as no service has answered.
    package func aheadOfPhone(phoneTime: Date = Date(), at instant: ContinuousClock.Instant = .now) -> Int64? {
        guard let last = last.withLock({ $0 }) else { return nil }
        let right = last.serviceTime.addingTimeInterval(last.at.duration(to: instant) / .seconds(1))
        return Int64((right.timeIntervalSince(phoneTime) * 1_000).rounded())
    }

    package static func time(in header: String) -> Date? { format.date(from: header) }

    /// RFC 9110's date, as in "Thu, 24 Dec 2026 15:10:06 GMT".
    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format
    }()

    package init() {}
}
