import Foundation
import SignedKit

/// Where a button beside a reason leads. The page that shows the reason decides how it opens the place.
enum TroublePlace: Hashable, Sendable {
    /// The page with all sign-ins and keys. It can't be opened at one provider yet.
    case signIns
    case permissions
    /// The list behind the bell.
    case approvals

    var title: String {
        switch self {
        case .signIns: String(localized: .Trouble.openSignIns)
        case .permissions: String(localized: .Trouble.openPermissions)
        case .approvals: String(localized: .Trouble.openApprovals)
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
        case .unlockVault, .openSettings, .openUpdates, .restartModule, .installProgram, .chooseModel, .raiseLimit, .openProvider,
             .signInToCortexKit, .updateApp, .downloadModel, .openFonsos, .repairRoom, .openAutomations: nil
        }
    }
}
