import UIKit

/// Asks iOS for time to finish a try if the app leaves the foreground during
/// it, so a message sent just before the reader switches away still goes.
@MainActor
final class BackgroundWork {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func begin(if enabled: Bool, named name: String = "Send a message") -> BackgroundWork? {
        enabled ? BackgroundWork(name) : nil
    }

    private init(_ name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
