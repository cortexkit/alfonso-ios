import UIKit

enum DetailsTab: String, CaseIterable {
    case team, setup, context

    var title: String {
        switch self {
        case .team: String(localized: .SessionDiagnostics.tabTeam)
        case .setup: String(localized: .SessionDiagnostics.tabSetup)
        case .context: String(localized: .SessionDiagnostics.tabContext)
        }
    }
}

@MainActor
struct DetailsTabPreferences {
    let defaults: UserDefaults
    private let key = "details.tabByAgent"

    func opening(_ route: DetailsRoute) -> DetailsTab {
        if let tab = route.requestedTab { return tab }
        guard let id = route.agentID else { return .context }
        return (defaults.dictionary(forKey: key)?[id] as? String).flatMap(DetailsTab.init(rawValue:)) ?? .team
    }

    func remember(_ tab: DetailsTab, agentID: String) {
        var tabs = defaults.dictionary(forKey: key) ?? [:]
        tabs[agentID] = tab.rawValue
        defaults.set(tabs, forKey: key)
    }
}

/// A fleet snapshot from Home, not a second fleet poll. Reads use the computer
/// that serves each Alfonso, which need not be the computer serving this chat.
@MainActor
struct DetailsAgents {
    let source: AgentPageSource
    let fleet: [AgentFleetRow]
    let face: (String) -> UIImage?
    let read: @MainActor (String) async throws -> AgentDetailsPage?
}

struct DetailsTeam: Equatable {
    struct Member: Hashable {
        let id: String?
        let name: String
        var detail: String? = nil
    }

    var purpose: String?
    var supervisor: Member?
    var reports: [Member] = []
    var workspaceName: String?
    var isWorkspaceHead = false
    var projectHeadID: String?
    var project: [Member] = []

    init(current: AgentFleetRow, details: AgentDetailsPage?, fleet: [AgentFleetRow], purposes: [String: String]) {
        let rows = Dictionary(fleet.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let seat = details?.seat ?? current.seat
        let projectID = details?.project?.id ?? current.project?.id
        let projectName = Self.text(details?.project?.name) ?? Self.text(current.project?.name)
        let supervisorID = details?.supervisorAgentId ?? current.supervisorAgentId
        isWorkspaceHead = seat == "workspace_head"
        if isWorkspaceHead {
            let workspace = details?.workspace ?? current.workspace
            workspaceName = Self.text(workspace?.name)
                ?? (workspace?.id == current.workspace?.id ? Self.text(current.workspace?.name) : nil)
        }
        purpose = Self.text(details?.purpose)

        // A successful reply without a workspace link supersedes an older fleet
        // link. A project hire still uses the separate project supervisor ID.
        if let link = details == nil ? current.reportsTo : details?.reportsTo {
            let row = rows[link.agentId]
            let name = Self.text(link.name) ?? Self.text(row?.displayName)
            let workspace = Self.text(row?.workspace?.name)
            let role = workspace.map { String(localized: .SessionDiagnostics.setupRoleHeadOfWorkspace(workspace: $0)) }
            supervisor = name.map { Member(id: link.agentId, name: $0, detail: isWorkspaceHead ? nil : role) }
        } else if let supervisorID {
            let row = rows[supervisorID]
            if let name = Self.text(row?.displayName) {
                let role = (Self.text(row?.project?.name) ?? projectName).map { String(localized: .SessionDiagnostics.teamHeadOf(project: $0)) }
                supervisor = Member(id: supervisorID, name: name, detail: role)
            }
        } else if details != nil, isWorkspaceHead || (seat == nil && projectID != nil) {
            supervisor = Member(id: nil, name: String(localized: .SessionDiagnostics.teamReportsToYou))
        }

        if isWorkspaceHead {
            let links = details?.reports ?? fleet.compactMap { row -> AgentReportingLink? in
                guard row.reportsTo?.agentId == current.id, let name = Self.text(row.displayName) else { return nil }
                return .init(agentId: row.id, name: name)
            }
            reports = links.compactMap { link in
                guard let name = Self.text(link.name) else { return nil }
                let row = rows[link.agentId]
                let role = if row?.seat == "workspace_head" { String(localized: .SessionDiagnostics.teamWorkspaceHead) }
                else if row?.seat == nil, let project = Self.text(row?.project?.name) { String(localized: .SessionDiagnostics.teamHeadOf(project: project)) }
                else { nil as String? }
                return Member(id: link.agentId, name: name, detail: role)
            }
        } else if seat == nil, let projectID {
            let headID = supervisorID ?? current.id
            projectHeadID = headID
            let head = headID == current.id ? current : rows[headID]
            if let name = Self.text(head?.displayName) {
                project.append(.init(id: headID, name: name, detail: String(localized: .SessionDiagnostics.teamHead)))
            }
            project += fleet.compactMap { row in
                guard row.id != headID, row.seat == nil, row.project?.id == projectID,
                      (row.id == current.id ? supervisorID : row.supervisorAgentId) == headID,
                      let name = Self.text(row.displayName) else { return nil }
                return Member(id: row.id, name: name, detail: row.id == current.id ? purpose : Self.text(purposes[row.id]))
            }
            if current.id != headID, !project.contains(where: { $0.id == current.id }), let name = Self.text(current.displayName) {
                project.append(.init(id: current.id, name: name, detail: purpose))
            }
        }
    }

    static func text(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func changeSupervisorNote(computerName: String?) -> String {
        if let computerName = text(computerName) { return String(localized: .SessionDiagnostics.setupChangeOn(computer: computerName)) }
        return String(localized: .SessionDiagnostics.setupChangeOnIts)
    }
}
