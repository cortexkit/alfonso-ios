import Observation
import UIKit

/// When the reader last touched the screen.
///
/// Polling exists to keep what is on screen current, so its cost is only worth
/// paying while someone is looking. Scene activation already stops the polls
/// offscreen, but an app left open and untouched keeps paying
/// the full rate for a screen nobody is reading.
///
/// Observed at the window rather than on individual screens: a gesture attached
/// in the view tree competes with the scrolling, dragging and tapping the surfaces
/// already use, and one that quietly swallows a touch is a worse defect than the
/// polling it saves. A recogniser installed on the window sees every touch, and is
/// configured to consume none of them.
@MainActor
@Observable
package final class UserActivityMonitor {
    /// Seconds since the last touch anywhere in the app.
    ///
    /// Read rather than published as a stream: a poll loop asks when it is about to
    /// decide, and a value that changed between decisions would only have caused a
    /// redraw nobody watches.
    package var idleSeconds: TimeInterval { now().timeIntervalSince(lastTouch) }

    private var lastTouch = Date()
    private let now: @MainActor () -> Date
    /// How many touches have been observed, for diagnosis.
    ///
    /// Timing alone cannot distinguish a recogniser that never fires (idle grows
    /// forever, and the app decays even while being used) from one that fires
    /// constantly (idle never grows, and nothing decays). The count separates them.
    package private(set) var touchCount = 0
    /// Whether a window was found to observe.
    package private(set) var isObserving = false
    private var recogniser: UIGestureRecognizer?
    private let proxy = TouchProxy()
    @ObservationIgnored private var pollWaits: [UUID: (Task<Void, Never>, CheckedContinuation<Void, Never>)] = [:]

    package init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
        self.lastTouch = now()
        proxy.onTouch = { [weak self] in
            self?.noteActivity()
            self?.touchCount += 1
        }
    }

    /// Begins observing, once a window exists to observe.
    ///
    /// Reusing the process monitor after a scene reconnect moves the recogniser
    /// to the new window; another appearance in the same window changes nothing.
    package func start() {
        guard let window = Self.activeWindow(), recogniser?.view !== window else { return }
        if let recogniser { recogniser.view?.removeGestureRecognizer(recogniser) }

        let gesture = UIPanGestureRecognizer(target: proxy, action: #selector(TouchProxy.touched))
        // Sees touches without taking them: without both of these a tap on a button
        // or a scroll can be consumed here and never reach the control.
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesEnded = false
        // Reports the touch as it lands rather than only once it becomes a drag, so
        // a single tap counts as interaction.
        gesture.minimumNumberOfTouches = 1
        gesture.delegate = proxy
        window.addGestureRecognizer(gesture)
        recogniser = gesture
        isObserving = true
    }

    #if DEBUG
    package var observedWindowForTesting: UIWindow? { recogniser?.view as? UIWindow }
    #endif

    /// Treats now as interaction, for events that are not touches.
    ///
    /// Returning from the background is the case that matters: the reader has
    /// deliberately come back to the app and should not wait out a decayed
    /// interval before anything refreshes.
    package func noteActivity() {
        let wasIdle = idleSeconds >= PollCadence.idleAfter
        lastTouch = now()
        if wasIdle {
            for id in Array(pollWaits.keys) { finishPollWait(id) }
        }
    }

    /// Waits for a poll deadline, interrupted only by cancellation or returning
    /// from idle. Ordinary scrolling keeps the active cadence, not a read per touch.
    package func waitForPoll(
        _ duration: Duration,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(); return }
                let timer = Task { @MainActor [weak self] in
                    await sleep(duration)
                    self?.finishPollWait(id)
                }
                pollWaits[id] = (timer, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishPollWait(id) }
        }
    }

    private func finishPollWait(_ id: UUID) {
        guard let (timer, continuation) = pollWaits.removeValue(forKey: id) else { return }
        timer.cancel()
        continuation.resume()
    }

    private static func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .keyWindow
    }

    /// Receives the recogniser's callbacks.
    ///
    /// Separate from the monitor because a gesture target is held unowned by UIKit
    /// and must be an NSObject, which an `@Observable` class cannot also be.
    private final class TouchProxy: NSObject, UIGestureRecognizerDelegate {
        var onTouch: (() -> Void)?

        @objc func touched() {
            onTouch?()
        }

        /// Runs alongside every other gesture rather than instead of any.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        /// Never blocks another recogniser from starting.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

/// How often a surface should poll, given how long the reader has been away.
///
/// Kept here as plain arithmetic so the rule is testable without a window, a
/// clock or a view. Only the two things around it need a device: the touch
/// observation that feeds it, and the poll loop that consumes it.
package enum PollCadence {
    /// While the reader is present.
    package static let active = Duration.seconds(5)
    /// While the app is open and untouched.
    package static let idle = Duration.seconds(30)
    /// How long without a touch before the slower cadence applies.
    package static let idleAfter: TimeInterval = 120

    /// The interval to use next.
    ///
    /// A threshold rather than a curve: two values are predictable to reason about
    /// and to test, and the saving is almost entirely in the first step.
    package static func interval(idleSeconds: TimeInterval) -> Duration {
        idleSeconds >= idleAfter ? idle : active
    }
}
