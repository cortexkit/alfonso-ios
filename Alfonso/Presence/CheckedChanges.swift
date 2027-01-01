import Foundation

/// The changes that a page of this phone has just sent and that have no answer yet.
///
/// Before it makes such a change, the computer can ask for proof that the phone's owner wants it (`operator.confirm`). The phone then shows the
/// sheet "Verify it's you", where the owner presses a button and Face ID checks them.
///
/// Such a page shows all of what its change does, and the person has pressed its button. So Face ID can begin as soon as the question stands
/// on the screen, without another press. A page that doesn't show that much leaves it to the sheet's own button.
final class CheckedChanges: Sendable {
    static let shared = CheckedChanges()

    struct Change: Equatable {
        /// The computer's public key in hex.
        let computer: String
        /// The connection on which the change goes out. A question on another one isn't about it.
        let session: UInt64
        /// The part of CortexKit that makes the change, and so the one that asks.
        let module: String
        /// What it can ask about this change, and about no other.
        let codes: Set<String>
        /// Whether the page has shown all of the change. If it hasn't, Face ID waits for the button on the sheet.
        var isShown = true
    }

    private struct State {
        /// Those under way, and whether their question has come.
        var open: [UInt64: (change: Change, isAsked: Bool)] = [:]
        /// Those whose answer never came, until the app starts anew. Their computer may still be at work on them.
        var lost: [Change] = []
        var last: UInt64 = 0
    }
    private let state = LockedValue(State())

    /// Begin right before the change leaves, so that a question from before isn't taken for its own.
    func begin(_ change: Change) -> UInt64 {
        state.withLock {
            $0.last += 1
            $0.open[$0.last] = (change, false)
            return $0.last
        }
    }

    /// `isKnown`: whether the change has an answer, or surely never left.
    func end(_ id: UInt64, isKnown: Bool = true) {
        state.withLock {
            guard let change = $0.open.removeValue(forKey: id)?.change, !isKnown, !$0.lost.contains(change) else { return }
            $0.lost.append(change)
        }
    }

    /// Whether this question is surely about the one change under way that can have it. Each change has one. With two such changes, or after one
    /// whose answer never came, nobody can tell which one it's about. Then Face ID waits for the button on the sheet. The computer asks the
    /// phone and not its connection, so a change from an earlier connection can have the question, too.
    func take(computer: String, session: UInt64, kind: OperatorPresenceRequest.Kind?) -> Bool {
        guard let kind else { return false }
        func canAsk(_ change: Change) -> Bool {
            change.computer == computer && change.module == kind.module && change.codes.contains(kind.code)
        }
        return state.withLock {
            let open = $0.open.filter { canAsk($0.value.change) }
            guard open.count == 1, let (id, one) = open.first, one.change.session == session, one.change.isShown, !one.isAsked,
                  !$0.lost.contains(where: canAsk) else { return false }
            $0.open[id]?.isAsked = true
            return true
        }
    }
}
