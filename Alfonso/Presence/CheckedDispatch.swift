/// Sends one change for which the computer may ask for Face ID (see `CheckedChanges`). It registers the change there right before it leaves, and
/// removes it once the call has ended.
final class CheckedDispatch: Sendable {
    private struct State { var token: UInt64?; var ended = false }
    private let state = LockedValue(State())
    private let changes: CheckedChanges
    private let change: CheckedChanges.Change?

    init(_ change: CheckedChanges.Change?, changes: CheckedChanges = .shared) {
        self.change = change
        self.changes = changes
    }

    /// The last check before the connection writes. It can come more than once, and a no is final.
    func allows(_ permitted: Bool) -> Bool {
        guard permitted else {
            end()
            return false
        }
        return state.withLock {
            guard !$0.ended else { return false }
            if $0.token == nil, let change { $0.token = changes.begin(change) }
            return true
        }
    }

    /// `isKnown`: whether the change has an answer, or surely never left.
    func end(isKnown: Bool = true) {
        state.withLock {
            $0.ended = true
            if let token = $0.token { changes.end(token, isKnown: isKnown) }
            $0.token = nil
        }
    }

    /// Carries out the change. `call` asks ``allows(_:)`` before it writes.
    func follow<Reply>(isolation: isolated (any Actor)? = #isolation, _ call: () async throws -> Reply) async throws -> Reply {
        do {
            let reply = try await call()
            end()
            return reply
        } catch {
            end(isKnown: CallEnd(error) != .unknown)
            throw error
        }
    }
}
