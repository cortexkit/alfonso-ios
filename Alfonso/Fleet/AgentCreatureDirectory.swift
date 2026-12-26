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
final class AgentCreatureDirectory {
    static var shared: AgentCreatureDirectory { AppStores.current.agentCreatures }

    struct Entry: Equatable {
        let agentID: String
        let name: String
        let creature: UIImage?
        let tint: CreatureTint
        var projectInformation: ProjectInformation? = nil
        /// The name of the computer the agent runs on, as the person named
        /// it when pairing, when the home screen knows it.
        var computerName: String? = nil

        static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.agentID == rhs.agentID && lhs.name == rhs.name
                && lhs.creature === rhs.creature && lhs.tint == rhs.tint
                && lhs.projectInformation == rhs.projectInformation
                && lhs.computerName == rhs.computerName
        }
    }

    private(set) var entries: [String: Entry] = [:]
    /// Each known Fonso's name, by its id.
    var names: [String: String] {
        Dictionary(entries.values.map { ($0.agentID, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
    /// Stopped agents still own notices and asks even without a session entry.
    private(set) var projectsByAgentID: [String: ProjectInformation] = [:]
    /// The name of each workspace that has an agent, by its id.
    private(set) var workspaceNames: [String: String] = [:]

    /// One agent as the home screen knows it.
    struct Agent {
        let agentID: String
        let name: String
        let harness: String
        let session: String
        let creature: UIImage?
        var tint: CreatureTint = .neutral
        var projectInformation: ProjectInformation? = nil
        var computerName: String? = nil
    }

    /// Replaces what the directory knows with the fleet's prepared appearances.
    func update(_ agents: [Agent], projects: [String: ProjectInformation] = [:], workspaceNames: [String: String] = [:]) {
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
    }

    func entry(harness: String?, session: String?) -> Entry? {
        guard let harness, let session else { return nil }
        return entries[Self.key(harness: harness, session: session)]
    }

    /// The agent running in `session`, whatever its harness. An ask names
    /// the session that asked, but not its harness.
    func entry(session: String?) -> Entry? {
        guard let session, !session.isEmpty else { return nil }
        let suffix = "\u{1}" + session
        return entries.first { $0.key.hasSuffix(suffix) }?.value
    }

    func entry(agentID: String?) -> Entry? {
        guard let agentID, !agentID.isEmpty else { return nil }
        return entries.values.first { $0.agentID == agentID }
    }

    /// The creature the phone shows for an agent, or nil when it has none.
    static func creature(of agentID: String) -> UIImage? { shared.entry(agentID: agentID)?.creature }

    /// The running agent a message to another Alfonso names, compared
    /// without case (`peer_send`'s `agent` is the agent's fleet name).
    func agentID(named name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        return entries.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.agentID
    }

    /// Each running agent's name, by its agent id.
    var namesByAgentID: [String: String] {
        Dictionary(entries.values.map { ($0.agentID, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// The agent a notice is about: a worker's ask belongs to the lead agent
    /// it names, any other ask to the agent whose session asked.
    func entry(for subject: ToastSubject) -> Entry? {
        if let head = subject.headAgentID, !head.isEmpty { return entry(agentID: head) }
        return entry(session: subject.askerSessionID)
    }

    private static func key(harness: String, session: String) -> String {
        harness + "\u{1}" + session
    }
}
