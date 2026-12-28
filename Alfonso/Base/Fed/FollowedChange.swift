import Foundation
import SubcFed

/// Follows a change to its end, also when the task that asked for it is
/// cancelled, as when the person leaves the page.
///
/// Whoever asked for the change may have to know how it ended, and iOS gives
/// the app time in the background only while somebody waits for it. So
/// cancelling only stops a change that hasn't left the phone yet; one that has
/// is waited for.
package enum FollowedChange {
    package static func run<Reply: Sendable>(
        allowed: (@Sendable () -> Bool)? = nil,
        _ change: @escaping @Sendable (_ maySend: @escaping @Sendable () -> Bool) async throws -> Reply
    ) async throws -> Reply {
        let cancelled = Flag()
        return try await withTaskCancellationHandler {
            try await Task {
                try await change { !cancelled.isSet && (allowed?() ?? true) }
            }.value
        } onCancel: { cancelled.set() }
    }

    /// Whether SubcFed refused a change, unsent, because it doesn't know what
    /// became of an earlier one.
    package static func isBlockedByAnEarlierOne(_ error: any Error) -> Bool {
        let failure = (error as? FedTrackedCallError)?.underlying ?? error
        if case .mutationNotSent("fenced_by_unknown_effect", _, _)? = failure as? FedFailure { return true }
        return false
    }

    /// Whether a change waited for an earlier one and never left, because the
    /// connection was replaced meanwhile. SubcFed replaces it to ask what
    /// became of an earlier change that got no answer.
    package static func lostItsConnectionUnsent(_ error: any Error) -> Bool {
        let failure = (error as? FedTrackedCallError)?.underlying ?? error
        if case .mutationNotSent("session_lost_before_write", _, _)? = failure as? FedFailure { return true }
        return false
    }

    private final class Flag: Sendable {
        private let value = LockedValue(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }
}
