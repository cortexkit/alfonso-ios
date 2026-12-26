import Foundation

/// The poll floor for an open ask detail.
///
/// Independent of any push: while an ask detail is open, the ask is polled.
/// That alone covers the case the push misses — pushes are throttleable and a
/// silent settle push is exactly the kind iOS drops under budget pressure —
/// so the floor is what correctness rests on, and pushes only make it faster.
///
/// The loop lives in the DETAIL SCREEN's structured task rather than here:
/// SwiftUI cancels that task when the screen goes away, which is what bounds
/// the floor to the screen's lifetime. A poll that outlives its screen is a
/// defect this app has shipped twice. What lives here is the loop body,
/// factored out so the stopping behaviour is testable without a view.
enum AskPollFloor {
    /// Runs poll-floor ticks until the calling task is cancelled.
    ///
    /// `idleSeconds` and `sleep` are injected so a test can drive the cadence
    /// without a clock or a window, the same way the surface poll is driven.
    @MainActor
    static func run(
        hub: LiveUpdateHub,
        requestID: String,
        idleSeconds: @escaping @MainActor () -> TimeInterval,
        sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async {
        while !Task.isCancelled {
            await ProjectsViewModel.waitForNextPoll(idleSeconds: idleSeconds, sleep: sleep)
            // The wait returns early when its task is cancelled; without this
            // check a cancelled screen would issue one final fetch, and the
            // floor would outlive the screen by exactly that fetch.
            guard !Task.isCancelled else { return }
            await hub.pollFocusedAsk(requestID)
        }
    }
}
