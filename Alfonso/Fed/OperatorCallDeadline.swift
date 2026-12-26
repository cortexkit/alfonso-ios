import Foundation

/// Deliberately not an UndispatchedCallError or a coded daemon refusal: the
/// request may have arrived, so the existing send-failure policy holds it.
struct OperatorCallTimedOut: Error, LocalizedError {
    var errorDescription: String? {
        "The privileged action did not finish within 30 seconds. It may have arrived; check the computer before acting again."
    }
}

/// The SDK can wait in admission/reconciliation after the app hands it a call.
/// Cancellation requests that work stop, but the app must not wait indefinitely
/// for the SDK's cancellation cleanup before reporting an uncertain outcome.
enum OperatorCallDeadline {
    static func run(
        until deadline: ContinuousClock.Instant,
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void,
        operation: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        let race = Race()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                race.install(continuation)
                let call = Task {
                    do {
                        try Task.checkCancellation()
                        guard race.isPending else { return }
                        guard now() < deadline else {
                            race.finish(.failure(OperatorCallTimedOut()))
                            return
                        }
                        race.finish(.success(try await operation()))
                    }
                    catch { race.finish(.failure(error)) }
                }
                race.add(call)
                let timer = Task {
                    do {
                        try await sleepUntil(deadline)
                        race.finish(.failure(OperatorCallTimedOut()))
                    } catch {
                        // A completed call cancels its timer. A timer failure
                        // other than cancellation still leaves the result unknown.
                        if !Task.isCancelled { race.finish(.failure(error)) }
                    }
                }
                race.add(timer)
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data, Error>?
        private var result: Result<Data, Error>?
        private var tasks: [Task<Void, Never>] = []

        var isPending: Bool { lock.withLock { result == nil } }

        func install(_ continuation: CheckedContinuation<Data, Error>) {
            let completed = lock.withLock { () -> Result<Data, Error>? in
                if let result { return result }
                self.continuation = continuation
                return nil
            }
            if let completed { continuation.resume(with: completed) }
        }

        func add(_ task: Task<Void, Never>) {
            let completed = lock.withLock {
                guard result == nil else { return true }
                tasks.append(task)
                return false
            }
            if completed { task.cancel() }
        }

        func finish(_ result: Result<Data, Error>) {
            let pending = lock.withLock { () -> (CheckedContinuation<Data, Error>?, [Task<Void, Never>]) in
                guard self.result == nil else { return (nil, []) }
                self.result = result
                let pending = (continuation, tasks)
                continuation = nil
                tasks = []
                return pending
            }
            pending.1.forEach { $0.cancel() }
            pending.0?.resume(with: result)
        }
    }
}
