import Foundation

/// One notice from `agent.fleet_identity_watch`, with keys spelled as an
/// `agent.fleet_identity` reply's are. A `changes` notice lists the agents
/// whose identity changed and the agents that left the directory. A `resync`
/// notice says the watch can't resume from the phone's token, so the phone
/// reads `agent.fleet_identity` once in full.
struct AgentFleetIdentityNotice: Decodable, Sendable {
    /// `changes` or `resync`, kept as text so a kind a newer directory adds
    /// reads as one this build can't apply rather than failing to decode.
    let kind: String
    /// Where a later watch resumes after this notice:
    /// `<incarnation>:<generation>`.
    let token: String
    let generation: Int64?
    /// The shared identity-log position the rows reflect, as
    /// `agent.fleet_identity` reports it.
    let logPosition: Int64?
    let agents: [AgentFleetIdentityWatchRow]?
    let removed: [AgentFleetWatchRemoval]?

    static let changes = "changes"
    static let resync = "resync"
}

/// An identity row from a watch: the row `agent.fleet_identity` serves, plus
/// the version at which it changed.
struct AgentFleetIdentityWatchRow: Decodable, Sendable {
    let row: AgentFleetIdentityRow
    /// Counts within one directory run on one computer, so it is compared only
    /// with versions from the same computer's watch.
    let version: Int64

    private enum CodingKeys: String, CodingKey { case version }

    init(from decoder: Decoder) throws {
        row = try AgentFleetIdentityRow(from: decoder)
        version = try decoder.container(keyedBy: CodingKeys.self).decode(Int64.self, forKey: .version)
    }
}

/// An agent that left a watched list, and the version at which it left.
struct AgentFleetWatchRemoval: Decodable, Sendable, Equatable {
    let agentId: String
    let version: Int64
}

/// A notice from `agent.where_watch`. The hub sends only `resync` notices;
/// every notice prompts a fresh `agent.where_many` read.
struct AgentWhereNotice: Decodable, Sendable {
    let kind: String
    /// Where a later watch resumes after this notice.
    let cursor: AgentWhereCursor
    static let resync = "resync"
}

/// Where a location watch resumes: a sequence number within one directory
/// run, named by the run's incarnation.
struct AgentWhereCursor: Codable, Sendable, Equatable {
    let incarnation: String
    let seq: Int64
}
