#if DEBUG
import CoreFoundation
import QuartzCore
import UIKit

/// Measures time spent awake on the main run loop, not time waiting for work.
@MainActor
package final class MainRunLoopWork {
    private var observer: CFRunLoopObserver?
    private var awake: CFTimeInterval?
    package private(set) var longest: CFTimeInterval = 0
    package private(set) var total: CFTimeInterval = 0

    package func start(afterLayoutCommit: ((_ duration: CFTimeInterval, _ end: CFTimeInterval) -> Void)? = nil) {
        stop()
        var activities: CFRunLoopActivity = [.afterWaiting, .beforeWaiting]
        if afterLayoutCommit != nil {
            activities.formUnion([.beforeTimers, .beforeSources, .exit])
        }
        // Run after Core Animation's beforeWaiting and exit commits when a
        // caller needs to inspect layout. AgentBoardFixture measures the work
        // between wake and sleep with a normal-priority observer.
        let order = afterLayoutCommit == nil ? 0 : CFIndex.max
        observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, order) { [weak self] _, activity in
            MainActor.assumeIsolated {
                self?.record(activity, afterLayoutCommit: afterLayoutCommit)
            }
        }
        if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        reset()
    }

    package func stop() {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }

    package func reset() {
        awake = CACurrentMediaTime()
        longest = 0
        total = 0
    }

    private func record(_ activity: CFRunLoopActivity, afterLayoutCommit: ((CFTimeInterval, CFTimeInterval) -> Void)?) {
        let now = CACurrentMediaTime()
        switch activity {
        case .afterWaiting:
            awake = now
        case .beforeTimers, .beforeSources:
            // A pass may process a source without first waiting for one.
            if awake == nil { awake = now }
        case .beforeWaiting, .exit:
            if let awake {
                let elapsed = now - awake
                longest = max(longest, elapsed)
                total += elapsed
                self.awake = nil
                afterLayoutCommit?(elapsed, now)
            }
        default: break
        }
    }

    package init() {}
}

@MainActor
package final class ScreenOpenProbe {
    package struct Measurement {
        package let contentShows: CFTimeInterval
        package let iterationDurations: [CFTimeInterval]

        package var longestIteration: CFTimeInterval { iterationDurations.max() ?? 0 }

        package init(contentShows: CFTimeInterval, iterationDurations: [CFTimeInterval]) {
            self.contentShows = contentShows
            self.iterationDurations = iterationDurations
        }
    }

    package enum Failure: Error {
        case contentDidNotShow(label: String)
    }

    /// The fixture supplies a label unique to the loaded body or first row,
    /// never a title shared with the loading or empty screen.
    package static func measure(
        in window: UIWindow, contentLabel: String, timeout: Duration = .seconds(10),
        open: () -> Void
    ) async throws -> Measurement {
        let probe = ScreenOpenProbe(window: window, contentLabel: contentLabel)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                probe.start(continuation, timeout: timeout, open: open)
            }
        } onCancel: {
            Task { @MainActor in probe.finish(.failure(CancellationError())) }
        }
    }

    private let window: UIWindow
    private let contentLabel: String
    private let work = MainRunLoopWork()
    private var continuation: CheckedContinuation<Measurement, any Error>?
    private var wake: Task<Void, Never>?
    private var startTime: CFTimeInterval = 0
    private var contentTime: CFTimeInterval?
    private var iterations: [CFTimeInterval] = []

    private init(window: UIWindow, contentLabel: String) {
        self.window = window
        self.contentLabel = contentLabel
    }

    private func start(
        _ continuation: CheckedContinuation<Measurement, any Error>, timeout: Duration, open: () -> Void
    ) {
        self.continuation = continuation
        wake = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self else { return }
            finish(.failure(Failure.contentDidNotShow(label: contentLabel)))
        }
        work.start { [weak self] elapsed, end in self?.sample(elapsed, end: end) }
        startTime = CACurrentMediaTime()
        work.reset()
        open()
    }

    private func sample(_ duration: CFTimeInterval, end: CFTimeInterval) {
        iterations.append(duration)
        if let contentTime {
            if end - contentTime >= 1 {
                finish(.success(Measurement(contentShows: contentTime - startTime, iterationDurations: iterations)))
            }
        } else if WindowAccessibilityTree.contains(label: contentLabel, in: window) {
            contentTime = end
            wake?.cancel()
            // Wake an idle loop once at the deadline so its observer can take
            // the final sample even when the screen has nothing more to do.
            let deadline = ContinuousClock.now + .seconds(1)
            wake = Task { try? await Task.sleep(until: deadline, clock: .continuous) }
        }
    }

    private func finish(_ result: Result<Measurement, any Error>) {
        work.stop()
        wake?.cancel()
        wake = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume(with: result)
    }
}
#endif
