import Foundation

/// One moment, read from both of the phone's clocks.
struct OperatorPresenceMoment: Sendable {
    /// `ContinuousClock` goes on while the phone sleeps. With `SuspendingClock`
    /// a request would get the time the phone slept as extra time to answer.
    let monotonic: ContinuousClock.Instant
    let wall: Date

    static var now: Self { .init(monotonic: .now, wall: .now) }
}

/// When a confirmation request ends. Everything that shows, answers or drops
/// a request asks this type whether the request is still open.
struct OperatorPresenceDeadline: Equatable, Sendable {
    /// Set when the computer said how much time is left. The phone counts that
    /// down from the moment the notice arrived, so a wrong date on the phone
    /// can neither close the request early nor keep it open.
    let countdown: ContinuousClock.Instant?
    /// Set when the computer sent only the date of the end, as older ones do
    /// for requests without a review. The phone's own date has to do then.
    let wall: Date?

    init(receivedAt moment: OperatorPresenceMoment, remainingMs: Int64?, expiresAtMs: UInt64) {
        if let remainingMs {
            self.init(countdown: moment.monotonic + .milliseconds(remainingMs), wall: nil)
        } else {
            self.init(countdown: nil, wall: Date(timeIntervalSince1970: Double(expiresAtMs) / 1_000))
        }
    }

    private init(countdown: ContinuousClock.Instant?, wall: Date?) {
        self.countdown = countdown
        self.wall = wall
    }

    /// Whether the computer's time left can be used: not negative, and not
    /// above the largest integer that every JSON reader reads exactly.
    static func isValid(remainingMs: Int64) -> Bool { (0...9_007_199_254_740_991).contains(remainingMs) }

    /// `grace` is extra time after the end, for waiting on the computer's last
    /// word. An answer may only be given without it.
    func isOpen(at moment: OperatorPresenceMoment = .now, grace: Duration = .zero) -> Bool {
        if let countdown, moment.monotonic >= countdown + grace { return false }
        if let wall, moment.wall >= wall.addingTimeInterval(grace / .seconds(1)) { return false }
        return true
    }

    func remaining(at moment: OperatorPresenceMoment) -> Duration {
        let left = Self.earlier(countdown.map { moment.monotonic.duration(to: $0) },
                                wall.map { .seconds($0.timeIntervalSince(moment.wall)) })
        return max(.zero, left ?? .zero)
    }

    /// The end as a date on the phone's clock, for what has to survive a
    /// restart of the phone: a countdown's own clock starts again with it.
    func wallEnd(at moment: OperatorPresenceMoment) -> Date {
        let counted = countdown.map { moment.wall.addingTimeInterval(moment.monotonic.duration(to: $0) / .seconds(1)) }
        return Self.earlier(counted, wall) ?? moment.wall
    }

    /// Keeps every limit of both and the earlier one where both have it, so
    /// the result never ends later than either of them.
    func tightened(to other: Self) -> Self {
        Self(countdown: Self.earlier(countdown, other.countdown), wall: Self.earlier(wall, other.wall))
    }

    private static func earlier<Value: Comparable>(_ first: Value?, _ second: Value?) -> Value? {
        [first, second].compactMap { $0 }.min()
    }
}

/// The earliest end the phone has learned for each request.
///
/// A computer sends its open requests again on every new watch, and each time
/// left would start a new countdown. This keeps the first one, and it keeps
/// requests that are over, so that a repeat can neither lengthen a request nor
/// bring a finished one back. It lives in memory only.
struct OperatorPresenceKnownDeadlines {
    /// For each computer by itself, so that one computer's requests never push
    /// out what is known of another's. A computer has at most 40 requests open.
    static let limit = 256

    private struct Entry {
        /// Nil once the request was answered, withdrawn or ended by the computer.
        var deadline: OperatorPresenceDeadline?
        let order: UInt64
    }

    private var computers: [String: [String: Entry]] = [:]
    private var added: UInt64 = 0

    /// The deadline that counts for a request which just arrived, or nil when
    /// the request has already ended.
    mutating func tighten(_ deadline: OperatorPresenceDeadline, request id: String, computer: String,
                          at moment: OperatorPresenceMoment) -> OperatorPresenceDeadline? {
        guard let known = computers[computer]?[id] else {
            add(deadline, request: id, computer: computer, at: moment)
            return deadline
        }
        guard let earliest = known.deadline?.tightened(to: deadline) else { return nil }
        computers[computer]?[id]?.deadline = earliest
        return earliest
    }

    /// Whether this request has come before, on whichever connection.
    func has(request id: String, computer: String) -> Bool { computers[computer]?[id] != nil }

    mutating func end(request id: String, computer: String, at moment: OperatorPresenceMoment) {
        if computers[computer]?[id] != nil { computers[computer]?[id]?.deadline = nil }
        else { add(nil, request: id, computer: computer, at: moment) }
    }

    private mutating func add(_ deadline: OperatorPresenceDeadline?, request id: String, computer: String,
                              at moment: OperatorPresenceMoment) {
        var known = computers[computer] ?? [:]
        if known.count >= Self.limit {
            // Forget a request that is over before one that is still open.
            func rank(_ entry: Entry) -> (Int, UInt64) { (entry.deadline?.isOpen(at: moment) == true ? 1 : 0, entry.order) }
            if let oldest = known.min(by: { rank($0.value) < rank($1.value) })?.key { known[oldest] = nil }
        }
        added += 1
        known[id] = Entry(deadline: deadline, order: added)
        computers[computer] = known
    }
}
