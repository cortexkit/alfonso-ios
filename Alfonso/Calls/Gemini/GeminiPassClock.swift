import Foundation

/// Maps the computer's pass expiry onto the phone's monotonic clock.
///
/// A pass carries `expires_at_ms` in epoch milliseconds. The phone reads the
/// wall clock exactly once, when the attempt's first token query is sent, and
/// pairs it with the monotonic instant of that moment. Every expiry is then
/// placed on the monotonic clock through that one pair, so a later change to
/// the phone's wall clock never moves a deadline. The provider's and the
/// phone's epoch clocks are assumed to agree; there is no skew correction.
///
/// The effective cutoff is the deadline of the newest accepted pass: a later
/// expiry moves it later, an earlier one shortens it, an equal one changes
/// nothing. A failed or missing renewal never moves it.
struct GeminiPassClock: Sendable {
    /// The earliest gap between a successful token reply and the next query.
    static let minimumRenewalGap: Duration = .seconds(10)

    let anchor: ContinuousClock.Instant
    let anchorEpochMs: UInt64
    private(set) var cutoff: ContinuousClock.Instant?

    init(anchor: ContinuousClock.Instant, anchorEpochMs: UInt64) {
        self.anchor = anchor
        self.anchorEpochMs = anchorEpochMs
    }

    /// Where an epoch-millisecond time falls on the monotonic clock.
    func instant(forEpochMs epochMs: UInt64) -> ContinuousClock.Instant {
        if epochMs >= anchorEpochMs {
            return anchor + .milliseconds(Int64(clamping: epochMs - anchorEpochMs))
        }
        return anchor - .milliseconds(Int64(clamping: anchorEpochMs - epochMs))
    }

    /// The epoch time the anchor projects for `instant`. Pass validation uses
    /// this rather than reading the wall clock again.
    func epochMs(at instant: ContinuousClock.Instant) -> UInt64 {
        let components = (instant - anchor).components
        let milliseconds = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        if milliseconds >= 0 { return anchorEpochMs &+ UInt64(milliseconds) }
        let back = UInt64(-milliseconds)
        return back > anchorEpochMs ? 0 : anchorEpochMs - back
    }

    /// Whether a pass expiring at `expiresAtMs` is still valid at `now`.
    func isUnexpired(_ expiresAtMs: UInt64, at now: ContinuousClock.Instant) -> Bool {
        instant(forEpochMs: expiresAtMs) > now
    }

    /// Makes `expiresAtMs` the effective cutoff. Refuses, and changes
    /// nothing, when that deadline has already passed at `now`.
    mutating func accept(expiresAtMs: UInt64, at now: ContinuousClock.Instant) -> Bool {
        let deadline = instant(forEpochMs: expiresAtMs)
        guard deadline > now else { return false }
        cutoff = deadline
        return true
    }

    /// When to ask for the next pass after a successful token reply at
    /// `reply`: half the time then remaining to the effective cutoff, but no
    /// sooner than ten seconds after the reply. Nil once the cutoff has
    /// passed.
    func nextRenewal(after reply: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard let cutoff, reply < cutoff else { return nil }
        let half = reply + (cutoff - reply) / 2
        return max(half, reply + Self.minimumRenewalGap)
    }
}
