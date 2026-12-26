import UIKit

struct PairingBatchBackgroundTime {
    let begin: @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)?

    static let live = Self { expire in
        let id = UIApplication.shared.beginBackgroundTask(withName: "Pair computers") {
            MainActor.assumeIsolated { expire() }
        }
        guard id != .invalid else { return nil }
        return { UIApplication.shared.endBackgroundTask(id) }
    }
}
