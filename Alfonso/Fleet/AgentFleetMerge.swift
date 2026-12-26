import Foundation

/// What one paired computer last served about its agents, as input to
/// `AgentFleetMerge`, which combines one of these per computer into the
/// phone's agent list. A part is nil when its read has never succeeded.
struct ComputerFleetRead: Sendable {
    /// Each agent's name, avatar and labels, from the computer's agent
    /// directory (the Entorhinal module's `agent.fleet_identity`).
    var identity: AgentFleetIdentityRead?
    /// Where each agent the computer's prefrontal knows is running, if anywhere
    /// (`fleet.status`, the prefrontal service's record of where each agent runs).
    var residence: [AgentFleetCoreRow]?
    /// The directory's answer, per agent, to whether this computer holds it:
    /// it runs the agent now (`held_here`), knows another computer does
    /// (`held_elsewhere`), or knows nobody does (`unclaimed`). Read with
    /// `agent.where_many`.
    var locations: [AgentLocation]?
    /// The computer's machine ID, by which another computer's directory names
    /// it as an agent's holder. Nil until the phone has connected to it once.
    var machineID: String?
}

/// The identity rows one computer's directory served, with how up to date
/// they are.
struct AgentFleetIdentityRead: Sendable {
    let rows: [AgentFleetIdentityRow]
    /// Computers that share their agent directory record identity changes in
    /// one shared log. This is the last position in it that this computer's
    /// directory has applied, so when computers describe an agent differently,
    /// the higher position has the newer identity. 0 when the computer doesn't
    /// share its directory, or runs a directory that reports no position
    /// (older than Entorhinal 0.1.26).
    let logPosition: Int64
}

/// A published holder backed by a directory's fresh answer, its own or another
/// computer's, or carried forward from one. A residence-only fallback never establishes this confirmation.
struct AgentFleetConfirmedHolder: Equatable, Sendable {
    let computer: Int
    let epoch: Int64
}

/// The agent list from every paired computer, merged into one row per agent.
struct MergedAgentFleet: Sendable {
    /// One row per agent any computer lists: first the agents of the directory
    /// with the highest log position, in its order, then agents that only
    /// directories with lower positions list, in theirs.
    let rows: [AgentFleetRow]
    /// The computer holding each agent, as an index into the reads that were
    /// merged. An agent missing here is one whose location is unknown, or one
    /// no computer runs (see `location(of:claims:residences:computers:previousHolder:)`).
    let holders: [String: Int]
    /// The computer whose directory supplied each agent's identity row, as an
    /// index into the reads that were merged. That computer holds the genome
    /// the row's avatar names, so the agent's creature is read from it.
    let identitySources: [String: Int]
    /// Claim-backed holders to use when a later directory reply is stale.
    var confirmedHolders: [String: AgentFleetConfirmedHolder] = [:]
}

/// How the phone merges the agent list from several paired computers.
///
/// Identity and residence are merged by different rules, because they come
/// from different places. An agent's name, avatar and labels come from the
/// computer whose directory has the highest `logPosition`: the one that has
/// applied the most of the identity log the computers share. A directory's
/// `generation` and poll `token` count only that computer's own journal and
/// must never be compared across computers, so `AgentFleetIdentityRead`
/// carries only the rows and the position.
///
/// Where an agent runs comes first from what the directories say at epoch 1 or
/// more on a record they are sure of (`known` and not `stale`): `held_here`
/// names the computer that answers, and `held_elsewhere` names the computer
/// whose machine ID it carries, also when that one is off. A later stale
/// `held_here` keeps a confirmed holder at the same or a higher epoch, but
/// cannot establish one on its own.
///
/// Each move, and putting the agent in an archive, raises the claim's `epoch`,
/// so the answer with the highest one wins, whatever it says: it also ends an
/// older claim of a computer that has been off since. Two computers named at
/// that epoch leave the location unknown, and so does an answer that names
/// none the phone is paired with. Another computer's prefrontal may still
/// report the agent from before a move, so residence is taken only from the
/// holder.
///
/// Older directories may not have claimed an agent. Only when every
/// directory that answered for it says
/// `unclaimed` (a directory that doesn't know the agent leaves it out) does
/// its location come from the prefrontal instances instead: the one computer whose prefrontal
/// reports it running holds it, and two running it leave its location
/// unknown. Any other answer, such as a `held_elsewhere` that doesn't say
/// where, means a move touched the agent, possibly onto a computer
/// the phone can't read, so its location stays unknown. When none runs it, it is not running, attributed to
/// no computer: identity rows are copied to every computer, so the one whose
/// identity row won says nothing about where the agent lives. These rules
/// are set by Entorhinal, the module that keeps the agent directory and its
/// claims.
///
/// With one computer, that computer holds every agent it lists, and no
/// location read is needed.
enum AgentFleetMerge {
    static func merge(
        _ reads: [ComputerFleetRead], previousHolders: [String: AgentFleetConfirmedHolder] = [:]
    ) -> MergedAgentFleet {
        // Directories with higher log positions first; equal positions keep
        // the order the reads were given in.
        let newestFirst = reads.indices
            .compactMap { index in reads[index].identity.map { (index, $0) } }
            .sorted { left, right in
                left.1.logPosition != right.1.logPosition
                    ? left.1.logPosition > right.1.logPosition
                    : left.0 < right.0
            }
        var identities: [String: AgentFleetIdentityRow] = [:]
        var identitySources: [String: Int] = [:]
        var order: [String] = []
        for (index, identity) in newestFirst {
            for row in identity.rows where identities[row.agentId] == nil {
                identities[row.agentId] = row
                identitySources[row.agentId] = index
                order.append(row.agentId)
            }
        }
        // Index each computer's residence rows and location answers by agent
        // id, so merging takes time linear in the number of agents. A reply
        // lists each agent at most once; were one to repeat an agent, its
        // first entry would be kept.
        let residences = reads.map { read in
            Dictionary((read.residence ?? []).map { ($0.agentId, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let locations = reads.map { read in
            Dictionary((read.locations ?? []).map { ($0.agentId, $0) }, uniquingKeysWith: { first, _ in first })
        }
        // After a backup is restored on a second computer, both can have one
        // machine ID, and then it names neither.
        var computers: [String: Int] = [:]
        for (box, indices) in Dictionary(grouping: reads.indices, by: { reads[$0].machineID }) {
            if let box, indices.count == 1 { computers[box] = indices[0] }
        }
        var holders: [String: Int] = [:]
        var confirmedHolders: [String: AgentFleetConfirmedHolder] = [:]
        let rows = order.compactMap { agentID -> AgentFleetRow? in
            guard let identity = identities[agentID] else { return nil }
            switch location(of: agentID, claims: locations, residences: residences, computers: computers,
                            previousHolder: previousHolders[agentID]) {
            case let .heldBy(computer, epoch):
                holders[agentID] = computer
                if let epoch {
                    confirmedHolders[agentID] = AgentFleetConfirmedHolder(computer: computer, epoch: epoch)
                }
                var row = AgentFleetRow(identity: identity, core: residences[computer][agentID])
                row.computerMove = locations[computer][agentID]?.leaving
                return row
            case let .notRunning(stopped):
                return AgentFleetRow(identity: identity, core: stopped)
            case .unknown:
                return AgentFleetRow(identity: identity, core: nil)
            }
        }
        return MergedAgentFleet(rows: rows, holders: holders, identitySources: identitySources,
                                confirmedHolders: confirmedHolders)
    }

    /// The member id of the computer that holds an agent by the directories' newest sure answers, whether or not the phone
    /// is paired with it. Nil when no directory is sure, or two name different computers at that epoch. `answers` holds each
    /// computer's own member id and what its directory last said.
    static func confirmedMember(of agentID: String, in answers: [(member: String?, locations: [AgentLocation]?)]) -> String? {
        let sure = answers.compactMap { answer -> (epoch: Int64, member: String?)? in
            guard let location = answer.locations?.first(where: { $0.agentId == agentID }),
                  location.known, !location.stale, location.epoch >= 1 else { return nil }
            switch location.status {
            case AgentLocation.heldHere: return (location.epoch, location.holderBox ?? answer.member)
            case AgentLocation.heldElsewhere: return (location.epoch, location.holderBox)
            default: return (location.epoch, nil)
            }
        }
        guard let newest = sure.map(\.epoch).max() else { return nil }
        let members = Set(sure.filter { $0.epoch == newest }.compactMap(\.member))
        return members.count == 1 ? members.first : nil
    }

    /// Where the merge places one agent.
    private enum Location {
        /// The computer at this index holds the agent, so its prefrontal's row says
        /// where the agent runs.
        case heldBy(Int, epoch: Int64? = nil)
        /// No computer runs the agent. The row is a prefrontal's row saying it is
        /// stopped, and no computer holds it.
        case notRunning(AgentFleetCoreRow)
        /// The phone can't tell where the agent runs.
        case unknown
    }

    /// Where an agent runs, by the rules above. `claims` and `residences`
    /// hold each computer's location answers and prefrontal rows by agent id, in
    /// the order the reads were given, and `computers` each computer's place in
    /// that order by its machine ID. With one computer, that computer holds
    /// every agent it lists.
    private static func location(
        of agentID: String, claims: [[String: AgentLocation]], residences: [[String: AgentFleetCoreRow]],
        computers: [String: Int], previousHolder: AgentFleetConfirmedHolder?
    ) -> Location {
        if claims.count == 1 { return .heldBy(0) }
        var named: [(computer: Int, epoch: Int64)] = []
        var newest: Int64 = 0
        for index in claims.indices {
            guard let answer = claims[index][agentID], answer.known, answer.epoch >= 1 else { continue }
            if answer.stale {
                // Only the last claim-backed holder can survive a stale reply.
                // A fresh answer from this computer replaces its old answer, so
                // held_elsewhere or moving cannot retain the previous claim.
                guard answer.status == AgentLocation.heldHere, let previousHolder, previousHolder.computer == index,
                      answer.epoch >= previousHolder.epoch else { continue }
                named.append((index, answer.epoch))
                continue
            }
            newest = max(newest, answer.epoch)
            switch answer.status {
            case AgentLocation.heldHere:
                named.append((index, answer.epoch))
            case AgentLocation.heldElsewhere:
                guard let box = answer.holderBox, let holder = computers[box], holder != index else { continue }
                named.append((holder, answer.epoch))
            default:
                continue
            }
        }
        if let top = named.map(\.epoch).max(), top >= newest {
            let holders = Set(named.filter { $0.epoch == top }.map(\.computer))
            return holders.count == 1 ? .heldBy(holders.first!, epoch: top) : .unknown
        }
        // An unconfirmed stale or epoch-0 claim, or a `held_elsewhere` that
        // names no paired computer, cannot locate the agent; only one every
        // directory calls unclaimed falls back to the prefrontal instances.
        let answers = claims.compactMap { $0[agentID] }
        guard answers.allSatisfy({ $0.status == AgentLocation.unclaimed }) else { return .unknown }
        // No directory claims the agent, so where it runs is taken from the
        // prefrontal instances: a computer runs it when its prefrontal reports a residence object
        // for it, which means running even with no host session.
        let running = residences.indices.filter { residences[$0][agentID]?.residence != nil }
        if running.count == 1 { return .heldBy(running[0]) }
        if running.count > 1 { return .unknown }
        if let stopped = residences.lazy.compactMap({ $0[agentID] }).first {
            return .notRunning(stopped)
        }
        return .unknown
    }
}
