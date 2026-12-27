import Observation
import UIKit

/// Display metadata only. The ids key the lookups; they are never labels.
@MainActor @Observable
final class BudgetNames {
    struct Agent {
        let name: String
        let creature: UIImage?
    }

    struct Project {
        let name: String
        var workspace: String? = nil
    }

    struct SignIn {
        let provider: String
        let name: String
        let label: String?

        var detail: String { label.map { String(localized: .Budgets.budgetApiKeyNamed(label: $0)) } ?? String(localized: .Budgets.budgetApiKey) }
        var cardTitle: String { label.map { "\(name) · \($0)" } ?? name }
    }

    var agents: [String: Agent] = [:]
    var staffedProjects: [String: Project] = [:]
    var inventoriedProjects: [String: Project] = [:]
    var projects: [String: Project] { inventoriedProjects.merging(staffedProjects) { _, staffed in staffed } }
    var signIns: [String: SignIn] = [:]
    /// Workspace display names keyed by workspace id, from the fleet rows.
    var workspaces: [String: String] = [:]

    static func displayName(_ name: String?, id: String) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name != id else {
            return nil
        }
        return name
    }

    static func provider(of credentialID: String) -> SignIn? {
        let parts = credentialID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "apikey", let name = ProviderNames.byID[String(parts[1])] else { return nil }
        return SignIn(provider: String(parts[1]), name: name, label: nil)
    }

    /// Gets the same metadata-only list as Secrets, from the home vault, not
    /// from whichever computer answered the Spending Tracker read.
    func readSignIns(home: SecretsHomeModel) async {
        if home.home == nil { await home.check() }
        guard !Task.isCancelled else { return }
        let entries = try? await home.session?.list()
        guard !Task.isCancelled else { return }
        signIns = Dictionary((entries ?? []).compactMap { entry in
            guard let provider = Self.provider(of: entry.id) else { return nil }
            let parts = entry.id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            let label = parts.count == 3 ? Self.displayName(String(parts[2]), id: entry.id) : nil
            return (entry.id, SignIn(provider: provider.provider, name: provider.name, label: label))
        }, uniquingKeysWith: { first, _ in first })
    }

    func readProjects(from clients: [any ManagementClient]) async {
        let inventories = await withTaskGroup(of: (Int, HiringWire.Inventory?).self) { group in
            for (index, client) in clients.enumerated() {
                group.addTask { (index, await HiringConnection(client: client).inventory()) }
            }
            var inventories: [(Int, HiringWire.Inventory)] = []
            for await (index, result) in group {
                if let result { inventories.append((index, result)) }
            }
            return inventories.sorted { $0.0 < $1.0 }
        }
        guard !Task.isCancelled, !inventories.isEmpty else { return }
        inventoriedProjects = Dictionary(inventories.flatMap { $0.1.projects }.compactMap { project in
            Self.displayName(project.name, id: project.projectId).map { (project.projectId, Project(name: $0)) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
