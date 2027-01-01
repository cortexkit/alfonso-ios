import Foundation
import SignedKit

enum HiringWords {
    static let formUnavailable = String(localized: .Hiring.hireFormUnavailable)
    static let folderSetup = String(localized: .Hiring.hireWhyWorkspaceUnset)
    static let unknown = String(localized: .Hiring.hireWhyOther)
    static let lost = String(localized: .Hiring.hireLostAnswer)
    static let unnamedComputer = String(localized: .Hiring.hireUnnamedComputer)

    static var languages: [String] { Bundle.main.preferredLocalizations }

    static func ownProject(of name: String) -> String? {
        NewFonsoPlaces.ownProject(name, languages: languages).map { CauseText(now: .now).string($0) }
    }

    static func placeProblem(_ problem: NewFonsoPlaces.Problem, name: String) -> String {
        NewFonsoPlaces.says(problem, name: name, languages: languages).map { CauseText(now: .now).string($0) } ?? unknown
    }

    // Neither label needs live place data. The shared picker shows “No project” in a new workspace without reading any projects.
    static let noProject = standaloneTitle(.project(chosen: .new(name: "")), workspaces: nil) {
        if case .noProject = $0 { true } else { false }
    }
    static let noWorkspace = standaloneTitle(.workspace(chosen: .unassigned), workspaces: [.init(id: nil, name: "", projects: 1)]) {
        $0 == .space(.unassigned)
    }
    static let pickWorkspace = NewFonsoPlaces.list(.init(languages: languages, workspaces: [], projects: nil, workspaceHead: false,
        canMakeProject: false, canMakeWorkspace: false, step: .workspace(chosen: nil), typed: ""))
        .map { CauseText(now: .now).string($0.search) }

    private static func standaloneTitle(_ step: NewFonsoPlaces.Step, workspaces: [NewFonsoPlaces.Workspace]?,
                                        where matches: (NewFonsoPlaces.Pick) -> Bool) -> String? {
        NewFonsoPlaces.list(.init(languages: languages, workspaces: workspaces, projects: nil, workspaceHead: false,
            canMakeProject: true, canMakeWorkspace: false, step: step, typed: ""))?
            .sections.lazy.flatMap(\.rows).first { matches($0.pick) }
            .map { CauseText(now: .now).string($0.title) }
    }

    struct Context {
        let name: String
        let harness: String
        let model: String
        let head: String?
        var computerName: String? = nil

        var computer: String {
            guard let computerName, !computerName.isEmpty else { return HiringWords.unnamedComputer }
            return computerName
        }
    }

    /// The app's own sentence for a refusal. Two codes cover causes that only
    /// the computer can tell apart, such as which Fonso already has the place.
    /// It then sends a sentence along, and the person gets that one.
    static func refusal(_ code: String?, detail: String? = nil, in hire: Context) -> String {
        if code == "placement_taken" || code == "start_failed", let detail, detail.contains(" "),
           let sentence = PushPayloadReader.displayText(detail, limit: 500) { return sentence }
        return switch code {
        case "caller_not_admitted": String(localized: .Hiring.hireNotOffered(computer: hire.computer))
        case "folder_missing": String(localized: .Hiring.hireWhyFolderMissing(computer: hire.computer))
        case "folder_not_on_this_computer":
            String(localized: .Hiring.hireWhyFolderElsewhere(computer: hire.computer))
        case "folder_not_approved": String(localized: .Hiring.hireWhyFolderNotApproved)
        case "harness_not_supported": String(localized: .Hiring.hireWhyHarness(program: hire.harness))
        case "hire_catalog_activation_pending": String(localized: .Hiring.hireWhyPersonaInactive(computer: hire.computer))
        case "hire_catalog_pick_required": String(localized: .Hiring.hireHasChoices)
        case "install_review_pending": String(localized: .Hiring.hireWhyOtherInstall(computer: hire.computer))
        case "identity_key_conflict": String(localized: .Hiring.hireWhyClash)
        case "identity_pending": String(localized: .Hiring.hireWhyNamePending(name: hire.name))
        case "identity_refused" where detail == "name_taken", "name_conflict": String(localized: .Hiring.hireWhyNameTaken)
        case "identity_refused": String(localized: .Hiring.hireWhyNameRefused(name: hire.name))
        case "invalid_params": String(localized: .Hiring.hireWhyUnreadable)
        case "invalid_supervisor": String(localized: .Hiring.hireWhySupervisor)
        case "model_not_offered": String(localized: .Hiring.hireWhyModel(program: hire.harness, model: hire.model))
        case "persona_failed": String(localized: .Hiring.hireWhyPersona)
        case "persona_not_head_persona": String(localized: .Hiring.hireWhyPersonaUnfit)
        case "placement_taken": String(localized: .Hiring.hireWhyTaken)
        case "project_has_no_head": String(localized: .Hiring.hireWhyNoHead)
        case "proposal_not_open": String(localized: .Hiring.hireWhyNotOpen)
        case "purpose_required": String(localized: .Hiring.hireWhyPurpose)
        case "request_key_conflict", "request_key_reserved": String(localized: .Hiring.hireWhyAgain)
        case "runner_unsupported": String(localized: .Hiring.hireWhyCantRun(program: hire.harness, model: hire.model))
        case "start_failed": String(localized: .Hiring.hireWhyChat)
        case "rootless_workspace_unavailable": String(localized: .Hiring.hireWhyOwnFolder(computer: hire.computer))
        case "store_error": String(localized: .Hiring.hireWhyStore)
        case "note_failed": String(localized: .Hiring.hireWhyNote)
        case "notice_failed": String(localized: .Hiring.hireWhyNotice(name: hire.head))
        case "unknown_op": String(localized: .Hiring.hireWhyReports(computer: hire.computer))
        case "placement_root_changed": String(localized: .Hiring.hireWhyFoldersChanged)
        case "supervisor_cycle": String(localized: .Hiring.hireWhyLoop)
        case "workspace_head_hierarchy_unavailable": String(localized: .Hiring.hireWhyHierarchy)
        case "workspace_root_not_approved": String(localized: .Hiring.hireWhyWorkspaceNotApproved)
        case "workspace_root_not_on_this_computer": String(localized: .Hiring.hireWhyWorkspaceElsewhere)
        case "workspace_root_unset": folderSetup
        case "hire_abandoned": String(localized: .Hiring.hireWhyAbandoned)
        default: unknown
        }
    }

    static func failedRow(_ step: String?) -> Int? {
        switch step {
        case "a", "b": 0
        case "c": 1
        case "d": 2
        case "e", "f": 3
        default: nil
        }
    }

    static func remainingState(_ reply: HiringWire.Reply, name: String) -> String? {
        guard reply.agentId != nil else { return nil }
        switch failedRow(reply.step) {
        case 0, 1, 2: return String(localized: .Hiring.hireExistsNoChat(name: name))
        case 3: return String(localized: .Hiring.hireExistsChat(name: name))
        default: return String(localized: .Hiring.hireExists(name: name))
        }
    }
}

extension HiringWire.Personas.Choice {
    /// Where the persona comes from, unless its title says so already.
    var sourceLine: String? {
        if source?.kind == "builtin" { return String(localized: .Hiring.hirePersonaBuiltin) }
        guard source?.kind == "catalog", let package = source?.package, title != package else { return nil }
        let parts = package.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        let scope = parts[0]
        guard scope.hasPrefix("@"), scope.count > 1, scope != "@cortexkit" else { return nil }
        return String(localized: .Hiring.hireFromPublisher(publisher: String(scope)))
    }
}
