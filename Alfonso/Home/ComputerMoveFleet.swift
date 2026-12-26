import Foundation

/// The paired computers as the home screen's Fonso list knows them now, for one Fonso's move between them.
struct ComputerMoveFleet {
    struct Computer {
        let client: any ManagementClient
        /// The id by which the person's computers name each other. Nil until the phone has connected to it once.
        var member: String?
        /// Its name as the app shows it.
        var name: String?
        /// Whether it answers this phone. Nil while nothing has asked it yet.
        var isConnected: Bool?
        /// When it last answered, for a computer that isn't connected.
        var lastHeard: Date?

        func isSame(as other: Self) -> Bool {
            (client as AnyObject) === (other.client as AnyObject) && member == other.member && name == other.name
                && isConnected == other.isConnected && lastHeard == other.lastHeard
        }
    }

    var computers: [Computer] = []
    /// The computer the Fonso lives on, as an index into `computers`. Nil when none of them is known to hold it.
    var holder: Int?
    /// The member id of the computer that holds the Fonso by a fresh answer of the Fonso directory (`agent.where_many`),
    /// also when this phone isn't paired with that computer.
    var confirmedMember: String?
    /// The open move that takes the Fonso off its computer, as that computer's directory says.
    var leaving: AgentComputerMove?

    var home: Computer? { holder.flatMap { computers.indices.contains($0) ? computers[$0] : nil } }

    func computer(of client: any ManagementClient) -> Computer? {
        computers.first { ($0.client as AnyObject) === (client as AnyObject) }
    }

    /// How this phone stands to one of the person's computers.
    enum Reach: Equatable {
        case connected
        case notConnected(lastHeard: Date?)
        /// The person's other computers know it, and this phone isn't paired with it.
        case notPaired
        /// Not known, so nothing is said about it.
        case unknown
    }

    func reach(_ member: String) -> Reach {
        let matches = computers.filter { $0.member == member }
        guard let match = matches.first else {
            // A paired computer that hasn't told its id yet may be this one.
            return computers.allSatisfy { $0.member != nil } ? .notPaired : .unknown
        }
        // A computer restored from another one's backup has the same id, and then it names neither.
        guard matches.count == 1 else { return .unknown }
        return switch match.isConnected {
        case true?: .connected
        case false?: .notConnected(lastHeard: match.lastHeard)
        case nil: .unknown
        }
    }

    func isSame(as other: Self) -> Bool {
        holder == other.holder && confirmedMember == other.confirmedMember && leaving == other.leaving
            && computers.count == other.computers.count && zip(computers, other.computers).allSatisfy { $0.isSame(as: $1) }
    }
}

/// A start whose answer this phone doesn't have yet. It outlives the app, so that no second move with another key starts
/// while the first can still begin.
struct ComputerMoveStart: Codable, Equatable {
    /// The computer it was sent to, by its key.
    let computer: String?
    let target: String
    let key: String
    /// The transport's name for the call, by which its outcome can be read later.
    var effect: String? = nil
    /// When it was sent, or when the phone gave up waiting for its answer.
    var sentAt: Date
}

@MainActor
struct ComputerMoveStarts {
    var defaults: UserDefaults = StoresInUse.settings
    private static let defaultsKey = "fonso.move.unanswered-starts"

    subscript(agentID: String) -> ComputerMoveStart? {
        get { all[agentID] }
        nonmutating set {
            var starts = all
            starts[agentID] = newValue
            if starts.isEmpty { defaults.removeObject(forKey: Self.defaultsKey) } else {
                defaults.set(try? JSONEncoder().encode(starts), forKey: Self.defaultsKey)
            }
        }
    }

    /// Every move that was sent and never answered.
    var unanswered: [ComputerMoveStart] { Array(all.values) }

    private var all: [String: ComputerMoveStart] {
        defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([String: ComputerMoveStart].self, from: $0) } ?? [:]
    }
}
