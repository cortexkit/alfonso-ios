import Foundation
import SubcFed

/// What the phone has found out about a computer that it can't reach. Each one needs something else from the person.
enum ComputerAbsence: Equatable, Sendable {
    /// Nothing answers: it's off, asleep or without a network.
    case silent
    /// The account lists its devices, and this computer was one of them and isn't any more.
    case notInAccount
    /// No address of its own answers, and the account can't be asked for another way.
    case accountUnreachable
    /// It takes each connection and closes it without a word, as a computer does that doesn't know this phone.
    case closesUnanswered
}

/// Gathers what one computer's failed dials say, until a session with it is up again.
struct ComputerAbsenceEvidence: Sendable {
    enum Account: Sendable { case unknown, listsIt, lostIt, unreachable }

    /// One close can come from a computer that is just restarting.
    static let closesBeforeSaying = 3

    var account = Account.unknown
    private(set) var closesInARow = 0

    var absence: ComputerAbsence {
        if account == .lostIt { return .notInAccount }
        if closesInARow >= Self.closesBeforeSaying { return .closesUnanswered }
        return account == .unreachable ? .accountUnreachable : .silent
    }

    /// Counts a dial of the computer's own addresses. The relay stays out of it: it also closes when the computer
    /// never came.
    mutating func ownAddressesFailed(_ candidates: [FedPeerCandidate], with error: any Error) {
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
}

/// The words for a computer that can't be reached, where "Not answering" alone wouldn't help.
enum ComputerAbsenceWords {
    /// In place of the computer's connection state.
    static let notInAccount = "Isn't in your account any more"

    static func explanation(_ absence: ComputerAbsence, computer: String) -> String? {
        switch absence {
        case .silent: nil
        case .notInAccount: "If you don't use it any more, remove it below."
        case .accountUnreachable: "Couldn't ask for the way to \(computer). Your account can't be reached right now."
        case .closesUnanswered: "This phone may have been unpaired there."
        }
    }
}
