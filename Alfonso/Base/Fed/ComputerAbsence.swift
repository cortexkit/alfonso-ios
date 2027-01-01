import Foundation
import SubcFed

/// What the phone has found out about a computer that it can't reach. Each one needs something else from the person.
package enum ComputerAbsence: Equatable, Sendable {
    /// Nothing answers: it's off, asleep or without a network.
    case silent
    /// The account lists its devices, and this computer was one of them and isn't any more.
    case notInAccount
    /// No address of its own answers, and the account can't be asked for another way.
    case accountUnreachable
    /// It takes each connection and closes it without a word, as a computer does that doesn't know this phone.
    case closesUnanswered
    /// This phone added it, and it connects with nobody before somebody has pressed “Continue” on it.
    case awaitsContinue
}

/// Gathers what one computer's failed dials say, until a session with it is up again.
package struct ComputerAbsenceEvidence: Sendable {
    package enum Account: Sendable { case unknown, listsIt, lostIt, unreachable }

    /// One close can come from a computer that is just restarting.
    package static let closesBeforeSaying = 3

    package var account = Account.unknown
    package private(set) var closesInARow = 0

    package var absence: ComputerAbsence {
        if account == .lostIt { return .notInAccount }
        if closesInARow >= Self.closesBeforeSaying { return .closesUnanswered }
        return account == .unreachable ? .accountUnreachable : .silent
    }

    /// Counts a dial of the computer's own addresses. The relay stays out of it: it also closes when the computer
    /// never came.
    package mutating func ownAddressesFailed(_ candidates: [FedPeerCandidate], with error: any Error) {
        let own = Set(candidates.compactMap { candidate -> String? in
            if case .relay = candidate { return nil }
            return candidate.candidateID
        })
        guard !own.isEmpty, !(error is CancellationError) else { return }
        let failures: [CandidateFailure] = switch error as? FedFailure {
        case let .allCandidatesFailed(failures)?, let .noEligibleCandidates(failures)?: failures
        default: []
        }
        let isClosed = failures.contains { own.contains($0.candidateID) && $0.reason == .transport(.eof) }
        closesInARow = isClosed ? closesInARow + 1 : 0
    }

    package init(account: Account = Account.unknown, closesInARow: Int = 0) {
        self.account = account
        self.closesInARow = closesInARow
    }
}
