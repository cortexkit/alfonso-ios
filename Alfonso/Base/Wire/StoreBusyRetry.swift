import Foundation
import SubcFed

extension Error {
    /// Only Prefrontal guarantees that this refusal means no writes committed.
    /// The code alone says nothing about what another module may have written.
    package var storeBusyRetryDelay: Duration? {
        guard managementModuleSource?.isPrefrontal == true, managementCode == "store_busy" else { return nil }
        guard case let .object(detail)? = managementDetail,
              case let .integer(milliseconds)? = detail["retry_after_ms"] else { return .seconds(2) }
        return .milliseconds(min(30_000, max(1_000, milliseconds)))
    }

    /// Whether prefrontal refused the call because the Fonso it concerns is
    /// moving to another computer. Nothing was saved, and the same call works
    /// again once the move ends, usually well under a minute later. Only
    /// callers that wait for the end of a move may treat it as retryable, so
    /// it isn't part of `storeBusyRetryDelay`.
    package var isFonsoMoving: Bool {
        managementModuleSource?.isPrefrontal == true && managementCode == "agent_move_frozen"
    }

    /// A shared-room create sent before the computer's link to the hub is
    /// ready is refused `invalid_state` with a positive whole-number
    /// `detail.retry_after_ms`, and no other refusal pairs that code with that
    /// detail. Nothing was created or saved under the request's sendId, so the
    /// same request may be sent again once the delay has passed. The other
    /// `invalid_state` refusal carries no detail and returns nil here. Like
    /// `storeBusyRetryDelay`, the wait is capped at 30 seconds.
    package var hubNotReadyRetryDelay: Duration? {
        guard managementCode == "invalid_state", case let .object(detail)? = managementDetail,
              case let .integer(milliseconds)? = detail["retry_after_ms"], milliseconds > 0 else { return nil }
        return .milliseconds(min(30_000, milliseconds))
    }
}

/// Retries only a proved-uncommitted refusal, retaining the caller's request
/// and identities. Other errors, including store_error, leave immediately.
package enum StoreBusyRetry {
    /// How long to wait before the first retry for a moving Fonso: that
    /// refusal carries no hint of its own.
    package static let moveRetryDelay: Duration = .seconds(2)

    /// Stops retrying once the waits total about a minute.
    ///
    /// `throughMove` also retries a refusal because the Fonso is moving. It
    /// is the caller's choice: a review round has an outbox of its own that
    /// waits for the move and must hear of the refusal at once.
    package static func run<T>(
        isolation: isolated (any Actor)? = #isolation,
        cadence: Duration = .seconds(1),
        throughMove: Bool = false,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        operation: () async throws -> T
    ) async throws -> T {
        var previous: Duration = .zero
        var waited: Duration = .zero
        let waitingLimit = Duration.seconds(60)
        while true {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                let underlying = (error as? ManagementTrackedCallError)?.underlying ?? error
                let moving = throughMove && underlying.isFonsoMoving
                guard let hint = underlying.storeBusyRetryDelay ?? (moving ? moveRetryDelay : nil) else { throw error }
                let delay = max(cadence, min(.seconds(30), max(hint, previous * 2)))
                previous = delay
                do { try await sleep(delay) }
                catch { throw UndispatchedCallError(error) }
                waited += delay
                guard waited < waitingLimit else { throw error }
            }
        }
    }
}

extension ManagementClient {
    package func callRetryingStoreBusy(method: String, params: [String: any Sendable], cadence: Duration = .seconds(1)) async throws -> Data {
        try await StoreBusyRetry.run(cadence: cadence) { try await call(method: method, params: params) }
    }

    package func callTrackedRetryingStoreBusy(method: String, params: [String: any Sendable], cadence: Duration = .seconds(1),
                                     dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> ManagementTrackedReply {
        try await StoreBusyRetry.run(cadence: cadence) {
            if let dispatchAllowed {
                return try await callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
            }
            return try await callTracked(method: method, params: params)
        }
    }

    /// Sends a change of a question, retried while the computer is busy and
    /// while the Fonso that asked moves to another computer.
    package func callAskChange(method: String, params: [String: any Sendable],
                       sleep: (Duration) async throws -> Void) async throws -> ManagementTrackedReply {
        try await StoreBusyRetry.run(throughMove: true, sleep: sleep) { try await callTracked(method: method, params: params) }
    }

    package func callJSONRetryingStoreBusy(method: String, params: [String: any Sendable], cadence: Duration = .seconds(1)) async throws -> [String: Any] {
        let data = try await callRetryingStoreBusy(method: method, params: params, cadence: cadence)
        return (try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? [String: Any]) ?? [:]
    }
}
