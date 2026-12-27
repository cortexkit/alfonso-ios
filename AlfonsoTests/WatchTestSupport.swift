import Foundation
import Synchronization
import UIKit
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
    /// between, and says whether it did. A condition that holds soon costs no
    /// more for the long limit, which a busy computer and GitHub's small
    /// machines need. Give a shorter one only where the condition may not hold.
    @MainActor
    static func eventually(seconds: Double = 15, _ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    /// Waits until what VoiceOver finds in the window, and where, hasn't changed for a third of a second: a page that still
    /// moves isn't the page that a reference shows.
    @MainActor
    static func stands(_ window: UIWindow, seconds: Double = 15) async -> Bool {
        var last: [UIKitComparison.Element] = []
        var since = ContinuousClock.now
        return await eventually(seconds: seconds) {
            let now = UIKitComparison.accessibility(in: window)
            if now != last { (last, since) = (now, .now) }
            try? await Task.sleep(for: .milliseconds(30))
            return !last.isEmpty && ContinuousClock.now - since > .milliseconds(330)
        }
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
