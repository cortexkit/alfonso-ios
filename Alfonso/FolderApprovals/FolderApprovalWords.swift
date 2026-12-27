import Foundation

extension FolderApprovalKind {
    /// Opens the spoken description of a folder's row.
    var title: String {
        switch self {
        case .project: String(localized: .FolderApprovals.foldersProject)
        case .workspace: String(localized: .FolderApprovals.foldersWorkspace)
        }
    }
}

extension FolderApprovalRow {
    /// Display copy: a title that is the folder path marks the spaces at the
    /// edges of its folder names (see `VisibleCodes.folderPath(_:)`).
    var displayTitle: String {
        if let displayName { return displayName }
        return displayPath.map(VisibleCodes.folderPath) ?? FolderApprovalRow.unverifiedMessage
    }

    var accessibilityDescription: String {
        var parts = [kind.title]
        if let displayName { parts.append(displayName) }
        if let displayPath, displayPath != displayName { parts.append(VisibleCodes.spokenFolderPath(displayPath)) }
        if status == .unverified { parts.append(Self.unverifiedMessage) }
        return parts.joined(separator: ", ")
    }

    var verificationMessage: String? { status == .unverified ? Self.unverifiedMessage : nil }

    static let unverifiedMessage = String(localized: .FolderApprovals.foldersCantVerify)
}

/// Fixed, content-free presentation for the outcome of a confirmed approval.
enum FolderApprovalRefusal {
    static let stale = String(localized: .FolderApprovals.foldersChanged)
    static let declined = String(localized: .FolderApprovals.foldersDeclinedOrExpired)
    static let confirmationUnavailable = String(localized: .FolderApprovals.foldersNoCheck)
    static let refused = String(localized: .FolderApprovals.foldersRefusedByComputer)
    static let outdated = String(localized: .FolderApprovals.foldersComputerOutdated)
    static let unconfirmed = String(localized: .FolderApprovals.foldersUnconfirmed)

    static func message(for error: any Error) -> String {
        let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
        guard let code = cause.managementCode else { return unconfirmed }
        return switch code {
        case "operator_approval_stale": stale
        case "operator_declined": declined
        case "operator_presence_unavailable", "operator_confirmation_busy": confirmationUnavailable
        case "invalid_params": outdated
        default: refused
        }
    }
}
