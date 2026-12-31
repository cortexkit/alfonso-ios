import Observation
import UIKit

/// The fleet's agents by the session they run in, with their creatures, so
/// screens away from the home screen can show who is speaking. A room names
/// the author of each post only by harness and session, and this turns that
/// into the agent's name, creature and colours. A notice about an ask finds
/// its agent here too, by the asking session or by the lead agent's id.
///
/// The home screen fills it on every fleet poll with the same creatures its
/// dock draws and each avatar's prepared tint.
@MainActor
@Observable
package final class AgentCreatureDirectory {
    package static var shared: AgentCreatureDirectory { AppStores.current.agentCreatures }

    package struct Entry: Equatable {
        package let agentID: String
        package let name: String
        package let creature: UIImage?
        package let tint: CreatureTint
        package var projectInformation: ProjectInformation? = nil
        /// The name of the computer the agent runs on, as the person named
        /// it when pairing, when the home screen knows it.
        package var computerName: String? = nil

        package static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.agentID == rhs.agentID && lhs.name == rhs.name
                && lhs.creature === rhs.creature && lhs.tint == rhs.tint
                && lhs.projectInformation == rhs.projectInformation
                && lhs.computerName == rhs.computerName
        }

        package init(agentID: String, name: String, creature: UIImage?, tint: CreatureTint, projectInformation: ProjectInformation? = nil, computerName: String? = nil) {
            self.agentID = agentID
            self.name = name
            self.creature = creature
            self.tint = tint
            self.projectInformation = projectInformation
            self.computerName = computerName
        }
    }

    /// The Fonsos that run, by the session they run in.
    package private(set) var entries: [String: Entry] = [:]
    /// The Fonsos without a known session, by their id: those that don't run, and those whose status their computer can't report. A
    /// request or a message of theirs still names them.
    private var others: [String: Entry] = [:]
    /// Stopped agents still own notices and asks even without a session entry.
    package private(set) var projectsByAgentID: [String: ProjectInformation] = [:]
    /// The name of each workspace that has an agent, by its id.
    package private(set) var workspaceNames: [String: String] = [:]

    /// One agent as the home screen knows it.
    package struct Agent {
        package let agentID: String
        package let name: String
        package let harness: String
        package let session: String
        package let creature: UIImage?
        package var tint: CreatureTint = .neutral
        package var projectInformation: ProjectInformation? = nil
        package var computerName: String? = nil

        package init(agentID: String, name: String, harness: String, session: String, creature: UIImage?, tint: CreatureTint = .neutral, projectInformation: ProjectInformation? = nil, computerName: String? = nil) {
            self.agentID = agentID
            self.name = name
            self.harness = harness
            self.session = session
            self.creature = creature
            self.tint = tint
            self.projectInformation = projectInformation
            self.computerName = computerName
        }
    }

    /// Replaces what the directory knows with the fleet's prepared appearances. `others` have no known session.
    package func update(_ agents: [Agent], others: [Entry] = [], projects: [String: ProjectInformation] = [:], workspaceNames: [String: String] = [:]) {
        if self.workspaceNames != workspaceNames { self.workspaceNames = workspaceNames }
        let fromSessions = Dictionary(agents.compactMap { agent in
            agent.projectInformation.map { (agent.agentID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let nextProjects = fromSessions.merging(projects, uniquingKeysWith: { _, current in current })
        if projectsByAgentID != nextProjects { projectsByAgentID = nextProjects }
        var next: [String: Entry] = [:]
        for agent in agents {
            let key = Self.key(harness: agent.harness, session: agent.session)
            next[key] = Entry(
                agentID: agent.agentID, name: agent.name, creature: agent.creature,
                tint: agent.creature == nil ? .neutral : agent.tint,
                projectInformation: agent.projectInformation ?? projects[agent.agentID],
                computerName: agent.computerName)
        }
        if next != entries { entries = next }
        let nextOthers = Dictionary(others.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        if nextOthers != self.others { self.others = nextOthers }
    }

    package func entry(harness: String?, session: String?) -> Entry? {
        guard let harness, let session else { return nil }
        return entries[Self.key(harness: harness, session: session)]
    }

    /// The agent running in `session`, whatever its harness. An ask names
    /// the session that asked, but not its harness.
    package func entry(session: String?) -> Entry? {
        guard let session, !session.isEmpty else { return nil }
        let suffix = "\u{1}" + session
        return entries.first { $0.key.hasSuffix(suffix) }?.value
    }

    package func entry(agentID: String?) -> Entry? {
        guard let agentID, !agentID.isEmpty else { return nil }
        return entries.values.first { $0.agentID == agentID } ?? others[agentID]
    }

    /// The creature the phone shows for an agent, or nil when it has none.
    package static func creature(of agentID: String) -> UIImage? { shared.entry(agentID: agentID)?.creature }

    /// The running agent a message to another Alfonso names, compared
    /// without case (`peer_send`'s `agent` is the agent's fleet name).
    package func agentID(named name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        return entries.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.agentID
    }

    /// Each known Fonso's name, by its id, whether it runs or not.
    package var namesByAgentID: [String: String] {
        Dictionary(entries.values.map { ($0.agentID, $0.name) } + others.values.map { ($0.agentID, $0.name) },
                   uniquingKeysWith: { first, _ in first })
    }

    private static func key(harness: String, session: String) -> String {
        harness + "\u{1}" + session
    }

    package init() {}
}

extension AppStores {
    @MainActor package var agentCreatures: AgentCreatureDirectory { mainStore { AgentCreatureDirectory() } }
}
