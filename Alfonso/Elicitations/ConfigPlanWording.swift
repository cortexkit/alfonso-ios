import Foundation

// The words of a settings card, apart from the types that read the card.

extension ConfigPlanCard {
    /// A change's project as people know it: its name from the agents'
    /// project information, else the last part of its folder, and the bare
    /// id only when the app knows neither.
    @MainActor static func projectName(_ id: String, directory: AgentCreatureDirectory) -> String {
        // Several agents can carry the same project; it counts once.
        let known = Set(directory.projectsByAgentID.values.filter { $0.id == id })
        guard known.count == 1, let project = known.first else { return id }
        if let name = project.name?.trimmingCharacters(in: .whitespacesAndNewlines), isPlain(name, limit: idLimit) {
            return name
        }
        if let folder = project.roots?.first.flatMap({ ComputerPath($0).parts.last }).map(String.init),
           isPlain(folder, limit: idLimit) { return folder }
        return id
    }

    /// The line above the card, naming the computer it came from.
    static func fromLine(computer: String?) -> String { String(localized: .Elicitations.bellApprovalFrom(computer: computer)) }
    static func heading(computer: String?) -> String { String(localized: .Elicitations.settingsOn(computer: computer)) }
}
