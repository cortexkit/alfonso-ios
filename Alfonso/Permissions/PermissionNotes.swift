import Foundation

/// What the page of permissions says about a list or a removal, with the reason that the computer gives for it.
///
/// What became of a removal is a fact that the app states itself. A reason only follows it: "Your saved permissions can't be read"
/// wouldn't tell anybody that the removal waits.
enum PermissionNotes {
    /// Approvals answers all calls of this page. A reason that it passes on from another part names that part itself.
    static let module = "cingulate"

    /// - Parameters:
    ///   - named: The computer's name if the page is about several, which its own sentences then say.
    ///   - computer: The computer's name in any case, for a reason that needs it.
    static func note(_ text: String, _ causes: Trouble.Causes?, after lead: String? = nil, changes: Bool = false,
                     on computer: String?) -> TroubleNote {
        TroubleNote(text, causes.map {
            .init(causes: $0, module: module, computer: computer, changes: changes, lead: lead)
        })
    }

    /// Stands before a reason that takes the whole place of a sentence, where the page is about several computers.
    static func lead(_ named: String?) -> String? { named.map { "\($0) · " } }

    /// Nil for a removal that needs no words, because its row leaves the list.
    static func removal(_ outcome: PermissionRevokeOutcome, _ causes: Trouble.Causes?, module: String?, named: String?,
                        on computer: String?) -> TroubleNote? {
        var own = PermissionsViewModel.notice(for: outcome, module: module, computerName: named)
        if case let .refused(code) = outcome, let line = PermissionRevokeWords.refusal(code, on: computer) { own = line }
        let lead: String?
        switch outcome {
        case .pending: lead = String(localized: .Permissions.permRevokePendingOn(computer: named)) + " "
        case .refused: lead = failed(named)
        case .revoked, .revokedMore:
            // The reason says what else the removal has changed. Without a readable one there is nothing to add.
            guard own != nil || note("", causes, changes: true, on: computer).trouble() != nil else { return nil }
            lead = self.lead(named)
        case .stopping, .moduleUnreachable, .unknown: lead = own.map { $0 + " " }
        case .alreadyGone: return nil
        }
        return note(own ?? "", causes, after: lead, changes: true, on: computer)
    }

    static func removal(failed error: any Error, _ causes: Trouble.Causes?, named: String?, on computer: String?) -> TroubleNote {
        note(PermissionsViewModel.notice(forRevokeError: error, computerName: computer, includeComputerName: named != nil), causes,
             after: failed(named), changes: true, on: computer)
    }

    private static func failed(_ named: String?) -> String { String(localized: .Permissions.permRevokeFailed(computer: named)) + " " }
}

/// Why a removal waits: in the module's own words, or as reasons that the app puts into words.
struct PermissionPendingAnswer: Equatable, Sendable {
    var message: String?
    var causes: Trouble.Causes?

    var isEmpty: Bool { message == nil && causes == nil }

    func note(for grant: PermissionGrant, on computer: String?) -> TroubleNote {
        let pending = PermissionRuleRemovalCopy.pending(for: grant)
        return PermissionNotes.note(message ?? pending, causes, after: pending + " ", changes: true, on: computer)
    }
}
