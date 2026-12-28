import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

// The toast centre's contract: present above everything, replace sensibly,
// never queue, and treat a repeated identical toast as the same toast.

@Suite @MainActor struct ToastCenterTests {

    @Test func showingReplacesThePreviousToast() {
        let center = ToastCenter()
        center.show("First")
        center.show("Second")
        #expect(center.current?.text == "Second")
    }

    @Test func aToastExposesItsRoute() {
        let center = ToastCenter()
        let route = ToastRoute(ask: AskRoute(requestID: "ask_1"))
        center.show("New ask waiting.", route: route)
        #expect(center.current?.route == route)
    }

    @Test func anIdenticalRepeatIsTheSameToast() {
        let center = ToastCenter()
        let first = center.show("New ask waiting.")
        let second = center.show("New ask waiting.")
        // The same change arriving twice must present once: same identity, and
        // counted once.
        #expect(first == second)
        #expect(center.presentations == 1)
    }

    @Test func aRepeatIsNotTheSameToastOnceContentDiffers() {
        let center = ToastCenter()
        let first = center.show("New ask waiting.")
        let second = center.show("An ask was withdrawn.")
        #expect(first != second)
        #expect(center.presentations == 2)
    }

    @Test func dismissClearsTheScreen() {
        let center = ToastCenter()
        center.show("Anything")
        center.dismiss()
        #expect(center.current == nil)
    }

    @Test func aToastExpiresAfterItsLifetime() async throws {
        let timer = PollSleeper()
        defer { timer.release() }
        let center = ToastCenter(lifetime: .milliseconds(20), sleep: timer.sleep)
        center.show("Brief")
        try await readTestProgress { timer.durations == [.milliseconds(20)] }
        #expect(center.current != nil)
        timer.release()
        try await readTestProgress { center.current == nil }
    }

    @Test func aRepeatRestartsTheExpiry() async throws {
        let first = PollSleeper(), second = PollSleeper()
        defer { first.release(); second.release() }
        let center = ToastCenter(lifetime: .milliseconds(40)) { duration in
            let timer = first.durations.isEmpty ? first : second
            await timer.sleep(duration)
        }
        let id = center.show("Lingering")
        try await readTestProgress { first.durations == [.milliseconds(40)] }
        #expect(center.show("Lingering") == id)
        try await readTestProgress { second.durations == [.milliseconds(40)] }
        // The cancelled timer wakes after the replacement starts. The ID is
        // unchanged, so checking the ID alone would dismiss the repeat.
        first.release()
        try await readTestProgress { first.cancellations == 1 }
        #expect(center.current?.id == id)
        second.release()
        try await readTestProgress { center.current == nil }
    }

    @Test func manyToastsNeverQueue() {
        let center = ToastCenter()
        for index in 0..<50 {
            center.show("Toast \(index)")
        }
        // Bounded behaviour: only the newest is on screen. There is no backlog
        // waiting to surface after it.
        #expect(center.current?.text == "Toast 49")
    }
}
