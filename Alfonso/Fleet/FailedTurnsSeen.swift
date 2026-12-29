import Foundation

/// Which failed replies the person has seen on this phone. A Fonso whose last
/// reply ended in an error says so until its chat was opened here
/// (`AgentFleetRow.lastTurnFailure`). Its computer doesn't record that, and
/// each of the person's devices counts for itself.
///
/// It keeps the failure's own time instead of the time the chat was opened, so
/// it doesn't matter whether the phone's clock agrees with the computer's.
@MainActor
final class FailedTurnsSeen {
    private static let key = "fleet.failedTurnsSeen"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func hasSeen(_ failure: AgentTurnFailure, of agentID: String) -> Bool {
        (table[agentID] as? NSNumber).map { failure.atMs <= $0.int64Value } ?? false
    }

    func see(_ failure: AgentTurnFailure, of agentID: String) {
        guard !hasSeen(failure, of: agentID) else { return }
        var all = table
        all[agentID] = NSNumber(value: failure.atMs)
        defaults.set(all, forKey: Self.key)
    }

    private var table: [String: Any] { defaults.dictionary(forKey: Self.key) ?? [:] }
}
