import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A management client that answers Magic Context's two reads and the usage
/// feed's reads from scripts, and records every call it gets.
final class MagicContextFakeClient: ManagementClient, @unchecked Sendable {
    struct Call {
        let method: String
        let params: [String: Any]
    }

    enum Answer {
        case reply(Data)
        case refusal(any Error)
    }

    private let lock = NSLock()
    private var scripts: [String: [Answer]] = [:]
    private var recorded: [Call] = []

    /// Answers `method` with these, in order; the last one repeats.
    func script(_ operation: FedOperation, _ answers: [Answer]) {
        lock.withLock { scripts[operation.rawValue] = answers }
    }

    var calls: [Call] { lock.withLock { recorded } }

    func calls(_ operation: FedOperation) -> [Call] {
        calls.filter { $0.method == operation.rawValue }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        guard method == FedOperation.usageStepsContext.rawValue else { return true }
        return lock.withLock { scripts[method] != nil }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let answer: Answer? = lock.withLock {
            recorded.append(Call(method: method, params: params))
            guard var queue = scripts[method], let first = queue.first else { return nil }
            if queue.count > 1 { queue.removeFirst(); scripts[method] = queue }
            return first
        }
        switch answer {
        case let .reply(data)?: return data
        case let .refusal(error)?: throw error
        case nil: throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        }
    }
}

/// A clock a test moves by hand.
final class ContextReadsClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var offset: Duration = .zero
    private var slept: [Duration] = []

    var now: ContinuousClock.Instant { lock.withLock { start + offset } }
    var sleeps: [Duration] { lock.withLock { slept } }

    func advance(_ duration: Duration) { lock.withLock { offset += duration } }

    /// Records the wait and moves the clock past it at once.
    func sleep(_ duration: Duration) {
        lock.withLock {
            slept.append(duration)
            offset += duration
        }
    }
}
