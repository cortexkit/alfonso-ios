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
        /// none has. `absence` is what the phone found out about the reason.
        case notAnswering(lastAnswered: Date?, absence: ComputerAbsence = .silent)
        /// The computer answers, but hasn't confirmed that this phone runs the
        /// genuine Alfonso app, so it doesn't offer its agent list.
        case unconfirmed
        /// The computer answers. It takes over from a lost one, and what it has to say about its Fonsos is still on its way
        /// from the backup.
        case comingBack
        /// The computer has ended the pairing, so it closes every connection of
        /// this phone until the two are paired again (`EndedPairings`).
        case unpaired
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

    /// Nobody has pressed “Continue” on it yet, so it has no Fonsos to show and nothing is wrong with it.
    var awaitsContinue: Bool { if case .notAnswering(_, .awaitsContinue) = state { true } else { false } }

    /// The computer's name, or "The computer" when it has none.
    var title: String { name ?? String(localized: .Computers.theComputerFirst) }

    /// Every paired computer, in the saved order. `computers` are their keys
    /// and names. `unpaired` holds the indexes of those that have ended the
    /// pairing, which is known without a poll. Until a poll has finished
    /// (`polled` false), each other one is still being checked. After one,
    /// `unheard` holds the indexes of those that are being checked still,
    /// `unreachable` those of the
    /// computers the latest poll couldn't read, `unconfirmed` those that
    /// answer but offer this phone nothing, `comingBack` those that are being
    /// brought back from a backup, and `lastAnswered` maps an index
    /// to when that computer last answered. `holders` maps each
    /// agent to the index of the computer running it, and `absences` say why
    /// an unreachable one is, where the phone knows more than that.
    static func statuses(
        computers: [(key: String?, name: String)], polled: Bool, unheard: Set<Int> = [], unreachable: Set<Int>,
        unconfirmed: Set<Int> = [], comingBack: Set<Int> = [], unpaired: Set<Int> = [], lastAnswered: [Int: Date], holders: [String: Int], absences: [Int: ComputerAbsence] = [:],
        displayNames: ComputerDisplayNames? = nil
    ) -> [ComputerStatus] {
        let displayNames = displayNames ?? ComputerDisplayNames(names: Dictionary(computers.compactMap { computer in
            computer.key.map { ($0, computer.name) }
        }, uniquingKeysWith: { first, _ in first }))
        return computers.indices.map { index in
            let computer = computers[index]
            let name = computer.key.flatMap { displayNames.label(for: $0) }
                ?? computer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let state: State = if unpaired.contains(index) {
                .unpaired
            } else if !polled || unheard.contains(index) {
                .checking
            } else if comingBack.contains(index) {
                .comingBack
            } else if unreachable.contains(index) {
                .notAnswering(lastAnswered: lastAnswered[index], absence: absences[index] ?? .silent)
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
            parts = [String(localized: .Computers.foldersChecking)]
        case .answering:
            parts = [String(localized: .Computers.stateConnected)]
        case .notAnswering(_, .notInAccount):
            parts = [ComputerAbsenceWords.notInAccount]
        case .notAnswering(_, .awaitsContinue):
            parts = [ComputerAbsenceWords.awaitsContinue]
        case let .notAnswering(lastAnswered, _):
            parts = [AgentPagePresentation.notAnsweringText(lastAnswered: lastAnswered, now: now)]
        case .unconfirmed:
            parts = [UnconfirmedAppWords.state]
        case .comingBack:
            parts = [String(localized: .Computers.stateComingBack)]
        case .unpaired:
            parts = [EndedPairingWords.computerState]
        }
        // An unconfirmed computer hasn't said how many it runs, nor has one
        // that is being brought back, and one that ended the pairing no longer
        // does. Only the ones the phone still holds from before are counted,
        // never "0 Fonsos".
        let saysHowMany = ![.unconfirmed, .comingBack, .unpaired].contains(state) && !awaitsContinue
        if state != .checking, saysHowMany || agentCount > 0 {
            parts.append(String(localized: .Computers.catUsedFonsos(count: agentCount)))
        }
        if alertsOff { parts.append(String(localized: .Computers.computersAlertsOff)) }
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
