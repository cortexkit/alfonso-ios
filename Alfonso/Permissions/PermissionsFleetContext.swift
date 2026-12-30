import Observation
import UIKit

/// Home publishes its adopted fleet here. A missing computer is unknown, not
/// evidence that the agent moved. No permissions read resolves locations.
@MainActor
@Observable
final class PermissionsFleetContext {
    struct Agent {
        let name: String
        let computerID: String?
        let creature: UIImage?
    }
    private(set) var agents: [String: Agent] = [:]

    func publish(_ agents: [String: Agent]) {
        // Cached rasters keep their UIImage identity. Identical polls must not
        // invalidate readers, while a newly prepared image must reach them.
        guard agents.count != self.agents.count || agents.contains(where: { id, agent in
            guard let previous = self.agents[id] else { return true }
            return previous.name != agent.name || previous.computerID != agent.computerID
                || previous.creature !== agent.creature
        }) else { return }
        self.agents = agents
    }
}
