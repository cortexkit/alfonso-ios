import Foundation

/// The handshake budget the computer's federation listener allows one source address,
/// kept on this side so the phone never exceeds it.
///
/// The computer limits handshakes per source address: 12 back to back, then one every
/// 10 seconds, charged when the first Noise handshake message arrives. (It also
/// allows at most 8 connections mid-handshake at once; nothing here needs to
/// count those, because dials are single-flighted and each carries at most one
/// direct address, so this device never has more than one handshake open.) A
/// connection that closes without sending that first message costs nothing, so
/// the TCP probes that race addresses are free.
///
/// Past the limit the computer closes the connection without a word: nothing may be
/// sent to a peer that has not yet proved who it is. From this side that is
/// indistinguishable from a computer that cannot be reached, and a phone that reacts
/// by redialling keeps itself over the limit indefinitely while the user reads
/// "can't reach the computer" about a computer that is fine. Keeping the same budget here
/// turns that silent lockout into a short, named wait.
///
/// A pure value: every method takes the current time, so the arithmetic can be
/// tested without waiting.
package struct HandshakeTokenBucket: Equatable, Sendable {
    /// Handshakes that may start back to back from a full bucket.
    package static let capacity = 12
    /// The computer earns one handshake back every 10 seconds.
    package static let macRefillIntervalNanos: UInt64 = 10_000_000_000
    /// This side earns one back a second later than the computer does. The phone
    /// counts a handshake when it starts dialling, and the computer when the first
    /// message arrives. If one handshake reaches the computer faster than the one
    /// before it, two starts exactly 10 seconds apart arrive less than 10 seconds
    /// apart, and the computer drops the second without a word. The margin absorbs
    /// that difference in network delay.
    package static let refillIntervalNanos: UInt64 = macRefillIntervalNanos + 1_000_000_000

    package private(set) var tokens: Int
    /// The monotonic instant the next token is counted from.
    private var refilledAt: UInt64

    /// A bucket starts full, so the first connection is never delayed.
    package init(now: UInt64) {
        tokens = Self.capacity
        refilledAt = now
    }

    /// Credits the tokens earned since the last refill, never beyond capacity.
    package mutating func refill(now: UInt64) {
        // A full bucket earns nothing, so the clock for the next token starts
        // from the moment one is spent, not from whenever it last filled up.
        // Counting from the older instant would hand out tokens for time the
        // bucket spent full, which the computer does not.
        guard tokens < Self.capacity else {
            refilledAt = max(refilledAt, now)
            return
        }
        guard now > refilledAt else { return }
        let earned = (now - refilledAt) / Self.refillIntervalNanos
        guard earned > 0 else { return }
        let room = UInt64(Self.capacity - tokens)
        if earned >= room {
            tokens = Self.capacity
            refilledAt = now
        } else {
            tokens += Int(earned)
            // Advances by whole intervals only, keeping the partial progress
            // toward the next token rather than discarding it.
            refilledAt += earned * Self.refillIntervalNanos
        }
    }

    /// Spends `count` tokens when all of them are available, and none otherwise.
    package mutating func take(_ count: Int, now: UInt64) -> Bool {
        refill(now: now)
        guard count <= tokens else { return false }
        tokens -= count
        return true
    }

    /// Tokens available at `now`, without spending any.
    package func available(now: UInt64) -> Int {
        var copy = self
        copy.refill(now: now)
        return copy.tokens
    }

    /// How long until one more token is available: 0 when one already is.
    package func nanosUntilNextToken(now: UInt64) -> UInt64 {
        var copy = self
        copy.refill(now: now)
        guard copy.tokens == 0 else { return 0 }
        let elapsed = now > copy.refilledAt ? now - copy.refilledAt : 0
        return Self.refillIntervalNanos - min(elapsed, Self.refillIntervalNanos)
    }
}

/// One handshake budget per computer, shared by every transport client in the process.
///
/// Keyed by the computer's static public key rather than held by a client, because the
/// client is rebuilt whenever the connection settings change while the computer's
/// count of this device's handshakes carries on regardless.
package final class HandshakePacer: Sendable {
    package static let shared = HandshakePacer()

    /// The outcome of asking to start handshakes, with what the trace reports.
    package struct Admission: Equatable, Sendable {
        package let admitted: Bool
        /// Tokens left after this request.
        package let remaining: Int
        /// When refused: how long until the next token.
        package let nanosUntilNextToken: UInt64

        /// The dial trace line naming the decision and what is left.
        package var traceNote: String {
            let left = "\(remaining) of \(HandshakeTokenBucket.capacity) handshake tokens left"
            guard admitted == false else { return "handshake pacing: \(left)" }
            let seconds = (nanosUntilNextToken + 999_999_999) / 1_000_000_000
            return "handshake pacing: direct dial skipped, \(left), next in \(seconds)s"
        }

        package init(admitted: Bool, remaining: Int, nanosUntilNextToken: UInt64) {
            self.admitted = admitted
            self.remaining = remaining
            self.nanosUntilNextToken = nanosUntilNextToken
        }
    }

    private let buckets = LockedValue<[String: HandshakeTokenBucket]>([:])
    private let now: @Sendable () -> UInt64

    /// - Parameter now: monotonic nanoseconds. The default keeps counting while
    ///   the device sleeps, so a phone that wakes after an hour finds its bucket
    ///   refilled, as the computer's is; a clock that paused during sleep would make
    ///   the first connection after waking wait for tokens the computer already
    ///   gave back.
    package init(now: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_MONOTONIC) }) {
        self.now = now
    }

    /// Spends one token per handshake about to start against the computer's listener,
    /// all or none.
    package func admit(handshakes: Int, macKey: String) -> Admission {
        let instant = now()
        let key = Self.normalized(macKey)
        return buckets.withLock { buckets in
            var bucket = buckets[key] ?? HandshakeTokenBucket(now: instant)
            let admitted = bucket.take(handshakes, now: instant)
            buckets[key] = bucket
            return Admission(
                admitted: admitted,
                remaining: bucket.tokens,
                nanosUntilNextToken: admitted ? 0 : bucket.nanosUntilNextToken(now: instant))
        }
    }

    /// Tokens available now for one computer, without spending any.
    package func remaining(macKey: String) -> Int {
        let instant = now()
        let key = Self.normalized(macKey)
        return buckets.withLock { buckets in
            buckets[key]?.available(now: instant) ?? HandshakeTokenBucket.capacity
        }
    }

    /// Forgets every computer's count, so each starts full again.
    ///
    /// Called when the network path changes. The computer counts per source address,
    /// and joining another network almost always gives this device a new one,
    /// which the computer has never charged. Carrying the old count across would make
    /// the first connection on the new network wait for a limit that does not
    /// apply to it.
    package func reset() {
        buckets.withLock { $0.removeAll() }
    }

    private static func normalized(_ macKey: String) -> String {
        macKey.trimmingCharacters(in: .whitespaces).lowercased()
    }
}

/// A dial refused locally because the computer's handshake budget is spent.
///
/// Nothing went on the network, and the wait is short: the next poll tries again
/// and a token comes back every 11 seconds. It must not read as the computer being
/// unreachable, because it is not, and it must not read as permanent, because
/// it ends by itself.
package struct HandshakePacingError: LocalizedError, Equatable {
    package let nanosUntilNextToken: UInt64

    package var errorDescription: String? { Self.readerMessage }

    package init(nanosUntilNextToken: UInt64) {
        self.nanosUntilNextToken = nanosUntilNextToken
    }
}
