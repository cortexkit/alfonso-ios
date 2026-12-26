import Foundation
import Observation

/// One paired computer as the Computers page shows it.
struct ComputerStatus: Equatable, Identifiable {
    enum State: Equatable {
        /// No poll of the agent list has finished since the home screen
        /// started, so whether the computer answers isn't known yet.
        case checking
        case answering
        /// The latest poll couldn't read the computer's agent list.
        /// `lastAnswered` is when a poll last could since launch, or nil when
        /// none has.
        case notAnswering(lastAnswered: Date?)
        /// The computer answers, but hasn't confirmed that this phone runs the
        /// genuine Alfonso app, so it doesn't offer its agent list.
        case unconfirmed
    }

    /// The computer's key, the same one its problems behind the bell are
    /// filed under (`ComputerProblem.key(_:index:)`).
    let key: String
    /// The computer's name, or nil when it has none.
    let name: String?
    let state: State
    /// How many agents it runs, as of the latest poll.
    let agentCount: Int

    var id: String { key }

    /// The computer's name, or "The computer" when it has none.
    var title: String { name ?? "The computer" }

    /// Every paired computer, in the saved order. `computers` are their keys
    /// and names. Until a poll has finished (`polled` false), each is still
    /// being checked. After one, `unreachable` holds the indexes of the
    /// computers the latest poll couldn't read, `unconfirmed` those that
    /// answer but offer this phone nothing, and `lastAnswered` maps an index
    /// to when that computer last answered. `holders` maps each
    /// agent to the index of the computer running it.
    static func statuses(
        computers: [(key: String?, name: String)], polled: Bool, unreachable: Set<Int>,
        unconfirmed: Set<Int> = [], lastAnswered: [Int: Date], holders: [String: Int], displayNames: ComputerDisplayNames? = nil
    ) -> [ComputerStatus] {
        let displayNames = displayNames ?? ComputerDisplayNames(names: Dictionary(computers.compactMap { computer in
            computer.key.map { ($0, computer.name) }
        }, uniquingKeysWith: { first, _ in first }))
        return computers.indices.map { index in
            let computer = computers[index]
            let name = computer.key.flatMap { displayNames.label(for: $0) }
                ?? computer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let state: State = if !polled {
                .checking
            } else if unreachable.contains(index) {
                .notAnswering(lastAnswered: lastAnswered[index])
            } else if unconfirmed.contains(index) {
                .unconfirmed
            } else {
                .answering
            }
            return ComputerStatus(
                key: ComputerProblem.key(computer.key, index: index), name: name.isEmpty ? nil : name,
                state: state, agentCount: holders.values.filter { $0 == index }.count)
        }
    }

    /// The second line of the computer's card: whether it answers, how many
    /// agents it runs once a poll has said, and "Alerts off" when `alertsOff`
    /// is set, which means the attention list behind the home screen's bell
    /// is told never to list this computer (`AttentionModel.muted`).
    func line(alertsOff: Bool, now: Date) -> String {
        var parts: [String]
        switch state {
        case .checking:
            parts = ["Checking…"]
        case .answering:
            parts = ["Connected"]
        case let .notAnswering(lastAnswered):
            parts = [AgentPagePresentation.notAnsweringText(lastAnswered: lastAnswered, now: now)]
        case .unconfirmed:
            parts = [UnconfirmedAppWords.state]
        }
        // An unconfirmed computer hasn't said how many it runs. Only the ones
        // the phone still holds from before are counted, never "0 Fonsos".
        if state != .checking, state != .unconfirmed || agentCount > 0 {
            parts.append(agentCount == 1 ? "1 Fonso" : "\(agentCount) Fonsos")
        }
        if alertsOff { parts.append("Alerts off") }
        return parts.joined(separator: " · ")
    }
}

/// The paired computers and how each is doing, for the Computers page. The
/// home screen's poll of the agent list fills it, since that poll finds which
/// computers answer and which computer runs each agent, and it goes on while
/// the Computers page is shown.
@MainActor
@Observable
final class ComputersModel {
    /// Every paired computer, in the saved order.
    private(set) var computers: [ComputerStatus] = []

    /// Takes one poll's statuses. They are assigned only when they changed,
    /// so an unchanged poll doesn't redraw the page.
    func update(_ computers: [ComputerStatus]) {
        if self.computers != computers { self.computers = computers }
    }

    func relabel(_ names: ComputerDisplayNames) {
        update(computers.map { status in
            guard let name = names.label(for: status.key) else { return status }
            return ComputerStatus(key: status.key, name: name, state: status.state, agentCount: status.agentCount)
        })
    }
}
