import Foundation
import SignedKit

/// Where a button beside a reason leads. The page that shows the reason decides how it opens the place.
enum TroublePlace: Hashable, Sendable {
    /// The page with all sign-ins and keys. It can't be opened at one provider yet.
    case signIns
    case permissions
    /// The list behind the bell.
    case approvals
    /// One request in that list. `id` is the one its computer gave it.
    case approval(computerKey: String, id: String)
    case automations
    case computers
    /// The home screen with the Fonsos.
    case fonsos
    /// The folders that one computer lets Fonsos work in.
    case folderApprovals(computerKey: String)
    /// The models for a chat that was brought over from another program and can't start with its own one.
    case importedChat(computerKey: String, ImportedChat)

    var title: String {
        switch self {
        case .signIns: String(localized: .Trouble.openSignIns)
        case .permissions: String(localized: .Trouble.openPermissions)
        case .approvals, .approval: String(localized: .Trouble.openApprovals)
        case .automations: String(localized: .Trouble.openAutomations)
        case .computers: String(localized: .Trouble.openComputers)
        case .fonsos: String(localized: .Trouble.openFonsos)
        case .folderApprovals: String(localized: .FolderApprovals.folderApprovalsTitle)
        case .importedChat: String(localized: .Projects.chatChooseModelForImport)
        }
    }
}

extension CauseWords.Step {
    /// The place in this app where the person can do this step. Without one there's no button: one that ends in "do it on the
    /// computer" is worse than none, and the sentence says it already. The provider's page isn't in this app: `TroubleView` opens it.
    var place: TroublePlace? {
        switch self {
        case .signInAgain, .openSignIns, .replaceKey, .removeOneKey: .signIns
        case .openPermissions: .permissions
        case .openApprovals: .approvals
        case .openAutomations: .automations
        case .openComputers: .computers
        case .openFonsos: .fonsos
        case .unlockVault, .openSettings, .openUpdates, .restartModule, .installProgram, .chooseModel, .raiseLimit, .openProvider,
             .signInToCortexKit, .updateApp, .downloadModel, .repairRoom: nil
        }
    }
}
