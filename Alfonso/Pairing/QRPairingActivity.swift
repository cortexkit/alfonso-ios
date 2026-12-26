import UIKit

/// Keeps the short computer-side decision window alive without changing the
/// phone's usual idle-timer policy after pairing ends.
@MainActor
protocol QRPairingActivity: AnyObject {
    func setAwake(_ awake: Bool)
    func beginWaiting(expiration: @escaping @MainActor @Sendable () -> Void)
    func endWaiting()
}

@MainActor
final class SystemQRPairingActivity: QRPairingActivity {
    private var previousIdleSetting: Bool?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let beginBackgroundTask: @MainActor (@escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    private let endBackgroundTask: @MainActor (UIBackgroundTaskIdentifier) -> Void

    init(
        beginBackgroundTask: @escaping @MainActor (@escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier = {
            UIApplication.shared.beginBackgroundTask(withName: "Pairing decision", expirationHandler: $0)
        },
        endBackgroundTask: @escaping @MainActor (UIBackgroundTaskIdentifier) -> Void = {
            UIApplication.shared.endBackgroundTask($0)
        }
    ) {
        self.beginBackgroundTask = beginBackgroundTask
        self.endBackgroundTask = endBackgroundTask
    }

    func setAwake(_ awake: Bool) {
        if awake {
            if previousIdleSetting == nil {
                previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
            }
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
            self.previousIdleSetting = nil
        }
    }

    func beginWaiting(expiration: @escaping @MainActor @Sendable () -> Void) {
        endWaiting()
        backgroundTask = beginBackgroundTask {
            // UIKit calls expiration on the main thread. End the background
            // task before returning to iOS, without waiting for another turn.
            MainActor.assumeIsolated {
                self.endWaiting()
                expiration()
            }
        }
    }

    func endWaiting() {
        guard backgroundTask != .invalid else { return }
        endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
