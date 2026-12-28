import Foundation

/// The computers, by index, whose watch for one reader is open now. Opens are
/// counted rather than recorded once, because a newer run's watch can open
/// before an older run's watch for the same computer has closed, and that
/// close must not mark the computer unwatched.
package struct OpenWatches {
    private var counts: [Int: Int] = [:]

    package func contains(_ computer: Int) -> Bool { counts[computer, default: 0] > 0 }

    /// Records a watch on `computer` opening or closing, as `WatchLoop`
    /// reports it: every open is followed by exactly one close.
    package mutating func changed(_ computer: Int, open: Bool) {
        let count = counts[computer, default: 0] + (open ? 1 : -1)
        counts[computer] = count > 0 ? count : nil
    }

    package init() {}
}

/// An open watch can replace polling only after a successful read. A read
/// that started before the latest hint cannot pay off that hint.
package struct WatchReadCoverage<Key: Hashable & Sendable>: Sendable {
    private var baselines: Set<Key> = []
    private var owed: [Key: UInt64] = [:]
    private var sequence: UInt64 = 0

    package func pendingHint(_ key: Key) -> UInt64? { owed[key] }
    package func needsRead(_ key: Key) -> Bool { !baselines.contains(key) || owed[key] != nil }

    package mutating func noticed(_ key: Key) {
        sequence &+= 1
        owed[key] = sequence
    }

    package mutating func answered(_ key: Key, through hint: UInt64?) {
        baselines.insert(key)
        if owed[key] == hint { owed[key] = nil }
    }

    package mutating func forget(_ key: Key) {
        baselines.remove(key)
        owed[key] = nil
    }

    package init() {}
}

/// The watch loops one reader keeps, one per computer, while `run` runs, and
/// which of their watches are open now.
///
/// A loop stays listed while its watch is open or waiting to retry, so a retry
/// or its computer answering a read can reach it. A newer run can start while
/// an older one is still ending, as when the home screen is rebuilt, so an
/// ending run forgets only its own loops, and a computer counts as open while
/// any run's watch on it is open.
@MainActor package final class ComputerWatchLoops {
    private var loops: [Int: WatchLoop] = [:]
    private var open = OpenWatches()
    package var coverage = WatchReadCoverage<Int>()

    /// Whether a watch on `computer` is open now. The reader's poll skips such
    /// a computer, because the watch's notices start its reads.
    package func isOpen(_ computer: Int) -> Bool { open.contains(computer) }

    /// Runs one loop per computer in `computers` until the calling task ends,
    /// which cancels their watches. `make` builds a computer's loop and must
    /// hand the loop the open-and-close callback it is given.
    package func run(_ computers: [Int], make: @MainActor (Int, @escaping WatchLoop.OpenChanged) -> WatchLoop) async {
        let made = computers.map { computer in
            (computer, make(computer) { [weak self] isOpen in self?.open.changed(computer, open: isOpen) })
        }
        for (computer, loop) in made { loops[computer] = loop }
        await withDiscardingTaskGroup { group in
            for (_, loop) in made { group.addTask { await loop.run() } }
        }
        for (computer, loop) in made where loops[computer] === loop { loops[computer] = nil }
    }

    /// Lets every loop that has gone back to polling try again.
    package func retry() {
        for loop in loops.values { loop.retry() }
    }

    /// Tells `computer`'s loop that the computer answered a read, which may
    /// let a loop that found no usable session try again.
    package func computerAnswered(_ computer: Int) {
        loops[computer]?.retryAfterReconnect()
    }

    package nonisolated init() {}
}

/// Keeps one watch open on one computer for a reader that otherwise polls,
/// by these rules:
/// - A refused open, or an end that means the computer won't serve the watch
///   now (`not_exposed`, `revoked`, or a module refusal: `module_error` from a
///   watch open under a minute with no notice), sends the reader back to its
///   poll until the next `retry()`. The loop never tries again on a timer, so a
///   computer that keeps refusing costs nothing.
/// - A lost session, a refusal the phone made itself from the session
///   (`sessionDecidedReasons`), or a refusal because the module was briefly
///   unavailable (`moduleRestartReasons`), is also tried again when the
///   computer answers a read, since that read may come over a new session or
///   from the restarted module.
/// - Any other end resubscribes at once. A watch that stayed open at least a
///   minute earns the next resubscribe; two watches in a row that end sooner
///   send the reader back to polling, so a computer that keeps ending watches
///   can't make the phone resubscribe in a loop.
/// - A notice the reader can't apply closes the watch, and the reader polls
///   until the next `retry()`; part of a notice is never applied.
/// - A reader that applies notices on top of each other and finds one missing
///   throws `OpenAnew`. Its watch is closed and opened again like one that ended.
/// - Cancelling the task running `run()` cancels the watch.
///
/// The reader is told when the watch opens and closes, and skips its poll
/// only in between.
@MainActor package final class WatchLoop {
    /// The operation and its body, built from what the reader has applied.
    package typealias Request = @MainActor () async throws -> (method: String, params: [String: any Sendable])
    /// Applies one notice; throws when the notice can't be read, and
    /// `OpenAnew` when it can be read but builds on one that never came.
    package typealias Apply = @MainActor (Data) throws -> Void
    /// Called with true when the watch opens and false when it closes.
    package typealias OpenChanged = @MainActor (Bool) -> Void

    /// Asks for a new watch, which starts from the whole state again.
    package struct OpenAnew: Error {
        package init() {}
    }

    /// What the loop does after a watch ends.
    package enum Next: Equatable, Sendable {
        case resubscribe
        case waitForRetry
    }

    /// How long a watch must stay open to earn the next resubscribe.
    package static let healthyOpenTime: TimeInterval = 60

    /// End and refusal reasons that mean only that no session was available.
    /// A loop that stopped for one of these tries again as soon as the computer
    /// answers a read, since that shows the session is back.
    package nonisolated static let connectionReasons: Set<String> = [
        ManagementWatchEnd.sessionLost,
        // The connection library (SubcFed) refuses or ends a watch with this
        // reason (`FedSubscriptionReason.catalogUnavailable`) while the
        // session's operation list is still loading.
        "catalog_unavailable",
    ]

    /// Refusals the phone makes itself from the current session, without
    /// sending anything: the session didn't negotiate watches
    /// (`unsupported`), or its catalog doesn't list the operation as a watch
    /// (`not_watch`). A new session, after the computer restarts or updates,
    /// can change either answer, and asking again costs the computer nothing,
    /// so a loop stopped for one of these also tries again when the computer
    /// answers a read.
    package static let sessionDecidedReasons: Set<String> = [ManagementWatchEnd.unsupported, ManagementWatchEnd.notWatch]

    /// Refusals the computer sends while the module serving the watch is
    /// restarting or not yet started. They pass on their own, so a loop
    /// stopped for one tries again when the computer answers a read. Waiting
    /// for the app to return to the foreground instead left the asks, boards
    /// and agent list without live updates for minutes after a prefrontal restart.
    package nonisolated static let moduleRestartReasons: Set<String> = ["fed_target_unavailable", "fed_busy"]

    private let client: any ManagementClient
    private let request: Request
    private let apply: Apply
    private let openChanged: OpenChanged
    private let now: @MainActor () -> Date
    private let onError: @MainActor (any Error) -> Void
    private let retryRefused: @MainActor (any Error, [String: any Sendable]) -> Bool
    private var waiter: CheckedContinuation<Void, Never>?
    /// The reason the loop is waiting for a retry, or nil when it isn't
    /// waiting.
    private var waitingFor: String?

    /// Whether the loop has gone back to polling: a watch was refused or ended
    /// in a way that waits for a retry. A loop that isn't open and isn't
    /// waiting is subscribing.
    package var isWaitingToRetry: Bool { waitingFor != nil }

    package init(client: any ManagementClient, request: @escaping Request,
         apply: @escaping Apply, openChanged: @escaping OpenChanged,
         now: @escaping @MainActor () -> Date = { Date() },
         onError: @escaping @MainActor (any Error) -> Void = { _ in },
         retryRefused: @escaping @MainActor (any Error, [String: any Sendable]) -> Bool = { _, _ in false }) {
        self.client = client
        self.request = request
        self.apply = apply
        self.openChanged = openChanged
        self.now = now
        self.onError = onError
        self.retryRefused = retryRefused
    }

    /// Lets a loop that has gone back to polling try the watch again. Sent
    /// when the home section changes or the app returns to the foreground. A
    /// loop that is open or opening ignores it.
    package func retry() {
        let waiter = self.waiter
        self.waiter = nil
        waiter?.resume()
    }

    /// Retries only a loop that is waiting because there was no usable
    /// session, or because the session itself ruled the watch out. Sent when
    /// the computer answers a read, which shows the session is back and may
    /// be a new one. A watch the computer refused is left alone until a
    /// `retry()`.
    package func retryAfterReconnect() {
        guard let waitingFor,
              Self.connectionReasons.contains(waitingFor) || Self.sessionDecidedReasons.contains(waitingFor)
                  || Self.moduleRestartReasons.contains(waitingFor)
        else { return }
        retry()
    }

    /// Runs until the calling task is cancelled.
    package func run() async {
        var quickEnds = 0
        var waitReason: String?
        // The reason of the last refusal logged since the watch was last open.
        // A computer that keeps refusing is asked again after every read it
        // answers, and its refusal is logged once, not on every poll.
        var loggedRefusal: String?
        while !Task.isCancelled {
            if let reason = waitReason {
                await nextRetry(reason)
                if Task.isCancelled { return }
                waitReason = nil
                quickEnds = 0
            }
            var method = "watch catalog"
            var params: [String: any Sendable] = [:]
            let watch: any ManagementWatch
            do {
                let request = try await ManagementReadPriority.withBackground { try await request() }
                method = request.method
                params = request.params
                watch = try await client.watch(method: method, params: params)
            } catch is CancellationError where Task.isCancelled {
                return
            } catch {
                if retryRefused(error, params) { continue }
                ManagementReadPriority.withBackground { onError(error) }
                // A cancellation this loop's task didn't ask for, like any
                // other failure to open, sends the reader back to polling:
                // returning would leave a loop neither open nor waiting, and a
                // reader that skips its reads while subscribing would stop.
                let refusal = (error as? ManagementWatchEnd) ?? ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
                if refusal.reason != loggedRefusal { Self.log("refused", method, refusal) }
                loggedRefusal = refusal.reason
                waitReason = refusal.reason
                continue
            }
            ManagementReadPriority.withBackground { openChanged(true) }
            loggedRefusal = nil
            let openedAt = now()
            var noticed = false
            // A stream that finishes without an end lost its session.
            var end = ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
            receiving: for await event in watch.events {
                switch event {
                case let .notice(body):
                    noticed = true
                    do {
                        try ManagementReadPriority.withBackground { try apply(body) }
                    } catch {
                        await watch.cancel()
                        end = ManagementWatchEnd(reason: error is OpenAnew
                            ? ManagementWatchEnd.unsubscribed : ManagementWatchEnd.undecodable)
                        break receiving
                    }
                case let .ended(reason):
                    end = reason
                    break receiving
                }
            }
            ManagementReadPriority.withBackground { openChanged(false) }
            if Task.isCancelled { return }
            if !noticed, retryRefused(end, params) { continue }
            ManagementReadPriority.withBackground { onError(end) }
            let openFor = now().timeIntervalSince(openedAt)
            Self.log("ended", method, end, after: openFor)
            let healthy = openFor >= Self.healthyOpenTime
            quickEnds = healthy ? 0 : quickEnds + 1
            if Self.next(after: end, noticed: noticed, healthy: healthy, quickEnds: quickEnds) == .waitForRetry {
                waitReason = end.reason
            }
        }
    }

    /// One console line per refused open or ended watch, naming the operation,
    /// the reason and the module's error, so a watch that keeps going back to
    /// polling can be diagnosed from the phone's console. A watch the phone
    /// cancels itself is not logged.
    private static func log(_ outcome: String, _ method: String, _ end: ManagementWatchEnd, after seconds: TimeInterval? = nil) {
        var line = "watch \(method) \(outcome): \(end.reason)"
        if let code = end.moduleErrorCode { line += " \(code)" }
        if let message = end.moduleErrorMessage { line += " (\(message))" }
        if let seconds { line += String(format: " after %.1f s", seconds) }
        NSLog("%@", line)
    }

    /// What follows an end. `noticed` says whether the watch that ended
    /// delivered a notice, `healthy` whether it stayed open long enough to
    /// earn a resubscribe, and `quickEnds` how many watches in a row, this one
    /// included, ended sooner than that.
    package nonisolated static func next(
        after end: ManagementWatchEnd, noticed: Bool, healthy: Bool, quickEnds: Int
    ) -> Next {
        switch end.reason {
        case ManagementWatchEnd.notExposed, ManagementWatchEnd.revoked, ManagementWatchEnd.undecodable:
            return .waitForRetry
        case ManagementWatchEnd.moduleError where !noticed && !healthy:
            // The computer opens a watch before the module's handler runs, so a
            // module that refuses it, such as one at its watch limit, ends it
            // at once, before any notice.
            return .waitForRetry
        default:
            return quickEnds >= 2 ? .waitForRetry : .resubscribe
        }
    }

    private func nextRetry(_ reason: String) async {
        waitingFor = reason
        defer { waitingFor = nil }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiter = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.retry() }
        }
    }
}
