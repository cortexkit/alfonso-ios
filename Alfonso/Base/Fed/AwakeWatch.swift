import Foundation

/// Tells whether the app was suspended while one connection attempt was in
/// flight.
///
/// iOS freezes a backgrounded app without notice and thaws it minutes later.
/// A transport deadline that passed while the app was frozen fires the moment
/// it thaws, so the attempt ends in a timeout that measured frozen time rather
/// than the network. Counting that as a relay failure parked a computer behind
/// the relay backoff for half a minute after every return to the foreground.
///
/// While the attempt runs, the watch ticks about once a second. A frozen app
/// cannot tick, so a gap between ticks far longer than one second, or a tick
/// that is overdue when the attempt ends, means the attempt spanned a
/// suspension. The tick is checked when the attempt ends as well as recorded
/// when it runs: on thaw, the transport's expired deadline and the overdue
/// tick fire together, in no fixed order.
package final class AwakeWatch: Sendable {
    /// Where the watch reads time and how it waits between ticks. Only tests
    /// replace `live`, to stand in for a suspension without freezing anything.
    package struct Clock: Sendable {
        /// Monotonic nanoseconds that keep counting while the app is frozen
        /// and while the device sleeps.
        package var nowNanos: @Sendable () -> UInt64
        package var sleep: @Sendable (Duration) async throws -> Void

        package static let live: Clock = {
            let origin = ContinuousClock.now
            return Clock(
                nowNanos: {
                    let elapsed = ContinuousClock.now - origin
                    let (seconds, attoseconds) = elapsed.components
                    return UInt64(max(0, seconds)) &* 1_000_000_000 &+ UInt64(max(0, attoseconds) / 1_000_000_000)
                },
                sleep: { try await Task.sleep(for: $0, clock: .continuous) })
        }()

        package init(nowNanos: @escaping @Sendable () -> UInt64, sleep: @escaping @Sendable (Duration) async throws -> Void) {
            self.nowNanos = nowNanos
            self.sleep = sleep
        }
    }

    package static let tick: Duration = .seconds(1)
    /// Five ticks. An awake app under load can run a tick late, but not by
    /// seconds; a frozen app misses ticks for as long as it stays frozen.
    package static let gapNanos: UInt64 = 5_000_000_000

    private struct State {
        var lastTickNanos: UInt64
        var sawGap = false
    }

    private let clock: Clock
    private let state: LockedValue<State>
    private let ticker = LockedValue<Task<Void, Never>?>(nil)

    /// Starts watching at once; `stop()` ends the ticks when the attempt ends.
    package init(clock: Clock = .live) {
        self.clock = clock
        state = LockedValue(State(lastTickNanos: clock.nowNanos()))
        let task = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(Self.tick) } catch { return }
                guard let self else { return }
                self.recordTick()
            }
        }
        ticker.withLock { $0 = task }
    }

    deinit { stop() }

    package func stop() {
        ticker.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    /// Whether the app has been frozen at any point since the watch started.
    package var spannedSuspension: Bool {
        let now = clock.nowNanos()
        return state.withLock { $0.sawGap || now &- $0.lastTickNanos > Self.gapNanos }
    }

    private func recordTick() {
        let now = clock.nowNanos()
        state.withLock { state in
            if now &- state.lastTickNanos > Self.gapNanos { state.sawGap = true }
            state.lastTickNanos = now
        }
    }
}
