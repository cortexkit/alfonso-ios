import Foundation
import CryptoKit
import Testing
import SubcFed
@testable import Alfonso

/// Stands in for the wait after a hub-not-ready refusal: it records each
/// delay asked for and returns only when the test releases it.
@MainActor
final class RoomCreateSleepGate {
    private(set) var requested: [Duration] = []
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(_ delay: Duration) async {
        requested.append(delay)
        guard !released else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    /// Holds every delay asked for from now on until the next `release()`.
    /// Without it a released gate lets each later delay pass at once, so a
    /// test can't watch a second wait while it is still running.
    func hold() {
        released = false
    }

    /// Lets the wait task start; it asks for its delay on a later main-actor turn.
    func untilAsked() async { await Self.until { !self.requested.isEmpty } }

    /// Polls briefly while main-actor work catches up; never waits out a real delay.
    static func until(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
