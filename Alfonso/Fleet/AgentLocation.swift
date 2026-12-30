import Foundation

/// Where one computer's agent directory (Entorhinal) says an agent runs, as
/// `agent.where_many` serves it for each agent it knows.
///
/// A computer answers `held_here` for an agent it runs now. With several
/// computers paired, the agent runs on the computer that answered `held_here`
/// with the highest `epoch`; a lower epoch is a claim a move has since
/// replaced. `holder` is an id from the directory's own log, not a computer's
/// key, and `holderName` is a name a computer chose for itself, which two
/// computers may share, so both are for display only. The phone knows the
/// holder by which of its computers answered `held_here`.
struct AgentLocation: Codable, Equatable, Sendable {
    let agentId: String
    /// Whether this computer's directory has a claim record for the agent.
    let known: Bool
    /// `held_here`, `held_elsewhere` or `unclaimed`. Kept as text, so a status
    /// a newer directory adds reads as one this build doesn't know rather
    /// than failing the whole reply.
    let status: String
    /// The claim's move count: each move to another computer raises it.
    let epoch: Int64
    let holder: String?
    let holderName: String?
    /// The machine ID of the computer that holds the agent, the one that
    /// computer gives when the phone connects to it. Entorhinal sends it only
    /// for a computer it knows to be a current member of the fleet.
    var holderBox: String?
    /// The directory's own flag for a record it can't vouch is current, such
    /// as one it has never read.
    let stale: Bool
    /// When the directory last read the claim, in milliseconds since 1970.
    let readAtMs: Int64?
    /// The move of the agent that this computer takes part in and that hasn't ended.
    var moving: OpenMove?

    static let heldHere = "held_here"
    static let heldElsewhere = "held_elsewhere"
    /// No computer has claimed the agent: it has never moved, and may run on
    /// any computer.
    static let unclaimed = "unclaimed"
    /// It rests in an archive, from which it can be brought back.
    static let archived = "archived"

    /// An open move as the directory describes it. A member of a form this build doesn't know counts as missing, so it can't hide
    /// where the agents are.
    struct OpenMove: Codable, Equatable, Sendable {
        /// `source` on the computer that the agent leaves.
        var side: String?
        /// `waiting_for_target` from the moment the other computer could take the agent until it does.
        var status: String?
        /// The other computer's name.
        var peerName: String?
        /// How long that state had lasted when the directory answered.
        var waitingMs: Int64?

        private enum CodingKeys: CodingKey { case side, status, peerName, waitingMs }

        init(from decoder: any Decoder) {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            side = try? values?.decodeIfPresent(String.self, forKey: .side)
            status = try? values?.decodeIfPresent(String.self, forKey: .status)
            peerName = try? values?.decodeIfPresent(String.self, forKey: .peerName)
            waitingMs = try? values?.decodeIfPresent(Int64.self, forKey: .waitingMs)
        }
    }

    /// What is kept over the end of the app: by the next start, its move can be over.
    var withoutItsMove: AgentLocation {
        var kept = self
        kept.moving = nil
        return kept
    }

    /// The open move that takes the agent off this computer.
    var leaving: AgentComputerMove? {
        guard known, status == Self.heldHere, let moving, moving.side == "source" else { return nil }
        // Every move passes through this state for a second or two.
        let waits = moving.status == "waiting_for_target" && (moving.waitingMs ?? 0) >= 20_000
        return AgentComputerMove(computer: moving.peerName.flatMap { $0.isEmpty ? nil : $0 }, waits: waits)
    }
}

extension AgentLocation {
    /// The member id of the computer that holds an agent by the directories' newest sure answers, whether or not the phone
    /// is paired with it. Nil when no directory is sure, or two name different computers at that epoch. `answers` holds each
    /// computer's own member id and what its directory last said.
    static func confirmedMember(of agentID: String, in answers: [(member: String?, locations: [AgentLocation]?)]) -> String? {
        let sure = answers.compactMap { answer -> (epoch: Int64, member: String?)? in
            guard let location = answer.locations?.first(where: { $0.agentId == agentID }),
                  location.known, !location.stale, location.epoch >= 1 else { return nil }
            switch location.status {
            case heldHere: return (location.epoch, location.holderBox ?? answer.member)
            case heldElsewhere: return (location.epoch, location.holderBox)
            default: return (location.epoch, nil)
            }
        }
        guard let newest = sure.map(\.epoch).max() else { return nil }
        let members = Set(sure.filter { $0.epoch == newest }.compactMap(\.member))
        return members.count == 1 ? members.first : nil
    }
}

/// Why an agent is on none of the paired computers.
enum AgentAbsence: Equatable, Sendable { case archived, onUnpairedComputer }

/// A Fonso's move to another computer that hasn't ended. The Fonso takes no message until it has.
struct AgentComputerMove: Equatable, Sendable {
    /// The name of the computer it goes to, where that is known.
    let computer: String?
    /// Whether that computer hasn't taken the Fonso for a while, because it is off, for example. The move then waits, for hours if
    /// need be, until the computer takes it or a person stops it.
    let waits: Bool
}

/// The reply to `agent.where_many`: an entry per requested agent the directory
/// knows, in request order, with unknown agents left out.
struct AgentLocationsReply: Decodable, Sendable {
    let agents: [AgentLocation]
}

extension ManagementClient {
    /// Where this computer's agent directory says each of `agentIDs` runs.
    /// The directory answers 1 to 64 distinct agents a call, so a longer
    /// list is asked in parts, each agent once; agents it doesn't know are
    /// left out of the answer.
    func agentLocations(_ agentIDs: [String]) async throws -> [AgentLocation] {
        var seen = Set<String>()
        let unique = agentIDs.filter { seen.insert($0).inserted }
        var locations: [AgentLocation] = []
        var start = 0
        while start < unique.count {
            let part = Array(unique[start..<min(start + 64, unique.count)])
            let data = try await call(method: FedOperation.agentWhereMany.rawValue, params: ["agentIds": part])
            locations += try JSONDecoder().decode(AgentLocationsReply.self, from: data).agents
            start += 64
        }
        return locations
    }
}
