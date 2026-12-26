import SubcFed
import Synchronization

/// The changes this phone has handed to a connection and that no computer has
/// answered yet. Known only while the app runs: it answers one question, what a
/// phone that leaves its account won't hear about any more.
final class CallsUnderWay: Sendable {
    struct Call: Equatable, Sendable {
        let operation: FedOperation
        /// The ask a change is about, when it names one.
        let ask: String?
        /// The transport's name for a change whose reply was lost.
        var effect: String?
    }

    private struct State {
        var next: UInt64 = 0
        var calls: [UInt64: Call] = [:]
    }

    private let state = Mutex(State())

    /// Every call without an answer, in the order they were made.
    var all: [Call] { state.withLock { state in state.calls.sorted { $0.key < $1.key }.map(\.value) } }

    /// Notes a change that is about to leave. Nil for a method that isn't one
    /// of this app's changes.
    func began(_ method: String, params: FedJSONObject) -> UInt64? {
        guard let operation = FedOperation(rawValue: method), operation.isMutation else { return nil }
        let ask: String? = if case .string(let id)? = params["requestID"] { id } else { nil }
        return state.withLock { state in
            state.next += 1
            state.calls[state.next] = Call(operation: operation, ask: ask)
            return state.next
        }
    }

    /// The call is over. With `lostReplyEffect` its outcome is still open, and it
    /// stays here until `settled(effect:)`.
    func ended(_ call: UInt64?, lostReplyEffect: String? = nil) {
        guard let call else { return }
        state.withLock { state in
            if let lostReplyEffect { state.calls[call]?.effect = lostReplyEffect } else { state.calls[call] = nil }
        }
    }

    func settled(effect: String) {
        state.withLock { state in state.calls = state.calls.filter { $0.value.effect != effect } }
    }

    func forgetAll() { state.withLock { $0.calls = [:] } }
}
