import Foundation
import Testing
@testable import Alfonso

/// The rules every paired computer's client relies on for the one rendezvous
/// control socket (`SharedSocket`), run with stand-in sockets.
struct SharedSocketTests {
    final class Socket: @unchecked Sendable {
        let number: Int
        init(number: Int) { self.number = number }
    }

    /// What happened to the stand-in sockets, in order, and which are usable.
    actor Log {
        private(set) var events: [String] = []
        private(set) var opens = 0
        private var usable: Set<Int> = []

        func record(_ event: String) { events.append(event) }
        func nextOpen() -> Int {
            opens += 1
            return opens
        }
        func setUsable(_ number: Int, _ isUsable: Bool) {
            if isUsable { usable.insert(number) } else { usable.remove(number) }
        }
        func isUsable(_ number: Int) -> Bool { usable.contains(number) }
    }

    /// Holds an open in progress until released.
    actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var released = false

        var isWaiting: Bool { !waiters.isEmpty }

        func wait() async {
            if released { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            released = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    private static func holder(_ log: Log) -> SharedSocket<Socket> {
        SharedSocket(
            isUsable: { await log.isUsable($0.number) },
            close: { await log.record("close \($0.number)") })
    }

    /// Opens a usable stand-in socket, waiting at `gate` first when given.
    private static func opener(_ log: Log, gate: Gate? = nil) -> @Sendable () async throws -> Socket {
        {
            let number = await log.nextOpen()
            await log.record("open \(number)")
            if let gate { await gate.wait() }
            await log.setUsable(number, true)
            return Socket(number: number)
        }
    }

    /// A usable socket is reused: one open serves every later caller.
    @Test func aUsableSocketIsReused() async throws {
        let log = Log()
        let shared = Self.holder(log)
        let first = try await shared.socket(open: Self.opener(log))
        let second = try await shared.socket(open: Self.opener(log))
        #expect(!first.reused && second.reused)
        #expect(first.socket === second.socket)
        #expect(await log.opens == 1)
    }

    /// A caller arriving while a socket opens waits for that open. For the
    /// rendezvous socket, a second open would evict the first.
    @Test func callersDuringAnOpenShareIt() async throws {
        let log = Log()
        let gate = Gate()
        let shared = Self.holder(log)
        let opener = Self.opener(log, gate: gate)
        let first = Task { try await shared.socket(open: opener) }
        while await log.events.contains("open 1") == false { await Task.yield() }
        let second = Task { try await shared.socket(open: opener) }
        // Gives the second caller time to reach the holder while the first
        // open is still held at the gate.
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        let (a, b) = try await (first.value, second.value)
        #expect(a.socket === b.socket)
        #expect(await log.opens == 1, "a second caller opened its own socket")
    }

    /// A socket that can't be used is closed before another opens.
    @Test func anUnusableSocketIsClosedBeforeTheNextOpens() async throws {
        let log = Log()
        let shared = Self.holder(log)
        let first = try await shared.socket(open: Self.opener(log))
        await log.setUsable(first.socket.number, false)
        let second = try await shared.socket(open: Self.opener(log))
        #expect(second.socket !== first.socket && !second.reused)
        #expect(await log.events == ["open 1", "close 1", "open 2"])
    }

    /// A caller closes only the socket it used, so a caller holding an older
    /// socket can't close the one another caller has just opened.
    @Test func invalidatingAnOlderSocketLeavesTheNewOneOpen() async throws {
        let log = Log()
        let shared = Self.holder(log)
        let old = try await shared.socket(open: Self.opener(log)).socket
        await shared.invalidate(old)
        let new = try await shared.socket(open: Self.opener(log)).socket
        await shared.invalidate(old)
        let again = try await shared.socket(open: Self.opener(log))
        #expect(again.reused && again.socket === new, "a stale caller closed the newer socket")
        #expect(await log.events == ["open 1", "close 1", "open 2"])
    }

    @Test func callersDuringASlowCloseOpenOnlyOneReplacement() async throws {
        let log = Log()
        let gate = Gate()
        let shared = SharedSocket<Socket>(isUsable: { await log.isUsable($0.number) }, close: {
            await log.record("close \($0.number)")
            await gate.wait()
        })
        let first = try await shared.socket(open: Self.opener(log)).socket
        await log.setUsable(first.number, false)
        let a = Task { try await shared.socket(open: Self.opener(log)) }
        while await gate.isWaiting == false { await Task.yield() }
        let b = Task { try await shared.socket(open: Self.opener(log)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await log.opens == 1, "opened before closing the previous socket")
        await gate.release()
        let (one, two) = try await (a.value, b.value)
        #expect(one.socket === two.socket)
        #expect(await log.opens == 2)
    }

    @Test func invalidationDuringValidationRetriesWithoutCancellingOtherCallers() async throws {
        let log = Log()
        let gate = Gate()
        let shared = SharedSocket<Socket>(isUsable: { _ in await gate.wait(); return true },
                                          close: { await log.record("close \($0.number)") })
        let old = try await shared.socket(open: Self.opener(log)).socket
        let first = Task { try await shared.socket(open: Self.opener(log)) }
        while await gate.isWaiting == false { await Task.yield() }
        let second = Task { try await shared.socket(open: Self.opener(log)) }
        let invalidating = Task { await shared.invalidate(old) }
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        await invalidating.value
        let (one, two) = try await (first.value, second.value)
        #expect(one.socket !== old && two.socket !== old)
        #expect(one.socket === two.socket, "concurrent retries opened competing sockets")
        #expect(await log.events == ["open 1", "close 1", "open 2"])
        let again = try await shared.socket(open: Self.opener(log))
        #expect(again.reused && again.socket === one.socket)
    }

    @Test func aDropDuringValidationNeverReturnsTheDroppedSocket() async throws {
        let log = Log()
        let gate = Gate()
        let shared = SharedSocket<Socket>(isUsable: { _ in await gate.wait(); return true },
                                          close: { await log.record("close \($0.number)") })
        let old = try await shared.socket(open: Self.opener(log)).socket
        let pending = Task { try await shared.socket(open: Self.opener(log)) }
        while await gate.isWaiting == false { await Task.yield() }
        let dropping = Task { await shared.drop() }
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        await dropping.value
        await #expect(throws: CancellationError.self) { try await pending.value }
        let new = try await shared.socket(open: Self.opener(log)).socket
        #expect(new !== old)
        #expect(await log.events == ["open 1", "close 1", "open 2"])
    }

    /// A drop closes the held socket, and a socket whose open began before
    /// the drop is closed rather than kept: it belongs to the old network or
    /// credential.
    @Test func aDropDiscardsAnOpenInProgress() async throws {
        let log = Log()
        let gate = Gate()
        let shared = Self.holder(log)
        let held = try await shared.socket(open: Self.opener(log)).socket
        await log.setUsable(held.number, false)
        let pending = Task { try await shared.socket(open: Self.opener(log, gate: gate)) }
        while await log.events.contains("open 2") == false { await Task.yield() }

        let dropping = Task { await shared.drop() }
        // Drop now waits for the abandoned open to finish closing, so release
        // the stand-in open before awaiting the serialized lifecycle.
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        await dropping.value
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(await log.events == ["open 1", "close 1", "open 2", "close 2"])

        let next = try await shared.socket(open: Self.opener(log))
        #expect(!next.reused && next.socket.number == 3, "a socket from before the drop was kept")
    }
}
