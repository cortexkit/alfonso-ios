import Foundation
import Synchronization
@testable import Alfonso

/// A watch that delivers the events it is given, in order, and otherwise
/// stays open with nothing to say, as a quiet watch does. `cancel()` ends it
/// with `unsubscribed`, as SubcFed does.
final class ScriptedWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>
    private let continuation: AsyncStream<ManagementWatchEvent>.Continuation
    private let stops = Mutex<(cancelCalled: Bool, readerStopped: Bool)>((false, false))

    init(_ scripted: [ManagementWatchEvent] = []) {
        (events, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        continuation.onTermination = { [stops] termination in
            if case .cancelled = termination { stops.withLock { $0.readerStopped = true } }
        }
        scripted.forEach(send)
    }

    /// Whether the phone called `cancel()`.
    var cancelCalled: Bool { stops.withLock { $0.cancelCalled } }
    /// Whether the reader stopped iterating before the watch ended, which
    /// cancels a real watch.
    var readerStopped: Bool { stops.withLock { $0.readerStopped } }

    func send(_ event: ManagementWatchEvent) {
        continuation.yield(event)
        if case .ended = event { continuation.finish() }
    }

    func cancel() async {
        stops.withLock { $0.cancelCalled = true }
        send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.unsubscribed)))
    }
}

enum WatchTestSupport {
    /// Waits until `condition` holds, letting the code under test run in
    /// between, and says whether it did within about two seconds.
    @MainActor
    static func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    /// Waits until `condition` holds or `seconds` of wall time pass. Use it
    /// when the condition needs a new chat screen to finish loading, such as
    /// its display watch opening after the first transcript read. That can
    /// take more than two seconds when the machine running the tests is busy.
    @MainActor
    static func eventually(seconds: Double, _ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    /// Lets every task that can run do so, before a check that nothing more
    /// happens.
    static func settle() async {
        for _ in 0..<200 { await Task.yield() }
    }

    /// A notice carrying `object` as its JSON body.
    static func notice(_ object: [String: Any]) -> ManagementWatchEvent {
        .notice((try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    static func ended(_ reason: String, code: String? = nil) -> ManagementWatchEvent {
        .ended(ManagementWatchEnd(reason: reason, moduleErrorCode: code))
    }
}
