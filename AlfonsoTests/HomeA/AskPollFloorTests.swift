import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

// The poll floor's defining property: it stops when its screen goes away.
// The screen's structured task is what cancels it, so these drive the loop
// through a task and prove the cancellation ends the polling — and that a
// floor without a focused ask polls nothing at all.

@Suite @MainActor struct AskPollFloorTests {

    /// A gate the test releases by hand: each floor tick waits on it instead of
    /// a real sleep, so the sequence below is ordered by the test, not by a
    /// clock.
    private actor Gate {
        private var credits = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func release() {
            if waiters.isEmpty {
                credits += 1
            } else {
                waiters.removeFirst().resume()
            }
        }

        func wait() async {
            if credits > 0 {
                credits -= 1
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// Waits until the client has served at least `count` reads, or gives up
    /// and records an issue.
    private func waitUntilFetches(_ count: Int, on client: LiveUpdateTestClient) async {
        for _ in 0..<200 {
            if await client.getCalls >= count { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("expected \(count) fetch(es), got fewer")
    }

    @Test func theFloorStopsWhenItsTaskIsCancelled() async {
        let client = LiveUpdateTestClient(
            recordJSON: LiveUpdateTestRecords.pending(id: "ask_a"))
        let hub = LiveUpdateHub(
            toasts: ToastCenter(lifetime: .seconds(600)))
        // Held for the whole test: the hub keeps its store weakly and reads
        // asks through it, so a store nobody holds would read nothing.
        let store = AskListViewModel(client: client)
        hub.attach(store: store)
        hub.focus("ask_a")

        let gate = Gate()
        let task = Task { @MainActor in
            await AskPollFloor.run(
                hub: hub,
                requestID: "ask_a",
                idleSeconds: { 0 },
                sleep: { _ in await gate.wait() })
        }

        // One deadline sleep is one tick at the active cadence.
        await gate.release()
        await waitUntilFetches(1, on: client)

        // The screen goes away: its task is cancelled.
        task.cancel()
        // Drain whatever waits the cancelled loop still holds so it can run
        // out; a correctly stopped floor fetches nothing more.
        for _ in 0..<10 { await gate.release() }
        try? await Task.sleep(for: .milliseconds(50))

        let fetches = await client.getCalls
        #expect(fetches == 1, "the floor kept polling after its task was cancelled")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await client.getCalls == fetches)
        withExtendedLifetime(store) {}
    }

    @Test func anUnfocusedAskIsNotPolled() async {
        let client = LiveUpdateTestClient(
            recordJSON: LiveUpdateTestRecords.pending(id: "ask_a"))
        let hub = LiveUpdateHub(
            toasts: ToastCenter(lifetime: .seconds(600)))
        // Held for the whole test, so the zero reads below come from the focus
        // rule rather than from a store that has already gone.
        let store = AskListViewModel(client: client)
        hub.attach(store: store)

        // Nothing is focused, so a tick — however it happens — reads nothing.
        await hub.pollFocusedAsk("ask_a")
        #expect(await client.getCalls == 0)

        // A different ask focused does not authorise polling this one either.
        hub.focus("ask_b")
        await hub.pollFocusedAsk("ask_a")
        #expect(await client.getCalls == 0)
        withExtendedLifetime(store) {}
    }

    @Test func aFocusedAskIsPolled() async {
        let client = LiveUpdateTestClient(
            recordJSON: LiveUpdateTestRecords.pending(id: "ask_a"))
        let hub = LiveUpdateHub(
            toasts: ToastCenter(lifetime: .seconds(600)))
        let store = AskListViewModel(client: client)
        hub.attach(store: store)
        hub.focus("ask_a")

        await hub.pollFocusedAsk("ask_a")

        #expect(await client.getCalls == 1)
        // The fetched record landed in the store: the poll floor and the push
        // path apply through the same door.
        #expect(store.liveRecord(for: "ask_a") != nil)
    }
}
