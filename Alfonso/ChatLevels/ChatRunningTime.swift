import Foundation

/// How long a call has run so far, in the words that stand where its whole
/// time stands once it has ended (`ChatFold.lasted`), but in whole seconds.
/// Not rounded, so it never says more than has passed. The same words and the
/// same moments as in Alfonso (`rows/running.rs`).
enum ChatRunningTime {
    /// A call that is over sooner shows no number, so short ones don't flash one.
    private static let from: Int64 = 3_000
    private static let second: Int64 = 1_000, minute = 60 * second, hour = 60 * minute

    /// Nil in the first three seconds, and when nobody knows when the call
    /// began. Both times are Unix milliseconds.
    static func soFar(began: Int64, now: Int64) -> String? {
        guard let ms = passed(since: began, now: now), ms >= from else { return nil }
        func two(_ value: Int64) -> String { value < 10 ? "0\(value)" : "\(value)" }
        if ms < minute { return String(localized: .ChatLevels.runningSeconds(seconds: String(ms / second))) }
        if ms < hour { return String(localized: .ChatLevels.runningMinutes(minutes: String(ms / minute), seconds: two(ms % minute / second))) }
        return String(localized: .ChatLevels.runningHours(hours: String(ms / hour), minutes: two(ms % hour / minute)))
    }

    /// How long until `soFar` says something else. Nil when it never does.
    static func changes(began: Int64, now: Int64) -> Duration? {
        guard let ms = passed(since: began, now: now), ms >= 0 else { return nil }
        let left = ms < from ? from - ms : ms < hour ? second - ms % second : minute - ms % minute
        return .milliseconds(left)
    }

    /// Below zero for a computer whose clock is ahead of this phone's.
    private static func passed(since began: Int64, now: Int64) -> Int64? {
        guard began > 0 else { return nil }
        let (ms, overflow) = now.subtractingReportingOverflow(began)
        return overflow ? nil : ms
    }

    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }

    /// Calls `show` with the words now and whenever they change, until the
    /// task is cancelled or `show` answers false.
    @MainActor
    static func follow(began: Int64, now: @escaping @MainActor () -> Int64 = { ChatRunningTime.now },
                       show: @escaping @MainActor (String?) -> Bool) -> Task<Void, Never> {
        Task { @MainActor in
            while !Task.isCancelled {
                let at = now()
                guard show(soFar(began: began, now: at)) else { return }
                // The computer's clock can be a little ahead of the phone's.
                guard began > 0, (try? await Task.sleep(for: changes(began: began, now: at) ?? .seconds(1))) != nil else { return }
            }
        }
    }
}
