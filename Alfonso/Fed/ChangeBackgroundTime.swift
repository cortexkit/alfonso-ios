import UIKit

/// Asks iOS for time for a change that is still under way when the person
/// leaves the app.
///
/// iOS stops an app a few seconds after it leaves the screen. An answer tapped
/// while its computer is still being dialled, as after opening a notification
/// on mobile data, would then stay on the phone until the app is opened again.
struct ChangeBackgroundTime: Sendable {
    /// Starts the time and returns what ends it.
    let begin: @MainActor @Sendable () -> @MainActor @Sendable () -> Void

    static let live = Self {
        let time = BackgroundWork.begin(if: true, named: "Send a change")
        return { time?.end() }
    }

    /// Runs `change` with the time held. Asking for it happens beside the
    /// change, so a busy main thread never delays what the person sent.
    func during<Reply: Sendable>(
        isolation: isolated (any Actor)? = #isolation, _ change: () async throws -> Reply
    ) async rethrows -> Reply {
        let held = Task { @MainActor in begin() }
        defer { Task { @MainActor in await held.value() } }
        return try await change()
    }
}
