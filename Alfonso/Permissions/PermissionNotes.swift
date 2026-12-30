import Foundation

/// What the page of permissions says about a list or a removal, with the reason that the computer gives for it.
///
/// What became of a removal is a fact that the app states itself. A reason only follows it: "Your saved permissions can't be read"
/// wouldn't tell anybody that the removal waits.
enum PermissionNotes {
    /// Approvals answers all calls of this page. A reason that it passes on from another part names that part itself.
    static let module = "cingulate"
    static let unconfirmedRevoke = String(localized: .Permissions.permRevokeUnconfirmedNoComputer)
    /// Approvals answers a declined or failed device check with the same code, and nothing was removed.
    static let deviceCheckIncomplete = String(localized: .Permissions.permRemoveNotVerified)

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

    /// `module` is the grant's module, named when the revoke is pending: a
    /// module that is off may not be listed at all, and then this line is the
    /// only thing on the page that says the revoke was saved.
    static func notice(for outcome: PermissionRevokeOutcome, module: String? = nil,
                                   computerName: String? = nil) -> String? {
        switch outcome {
        case .revoked, .alreadyGone:
            // The reload removes the row; that is the confirmation.
            return nil
        case .stopping:
            return String(localized: .Permissions.permRevokeStopping(computer: computerName))
        case .revokedMore(let message): return message
        case .pending(let message):
            if let message { return message }
            return [String(localized: .Permissions.permRevokePendingOn(computer: computerName)),
                    String(localized: .Permissions.permRevokePendingWhen(module: module.map(ModuleNames.name(for:))))].joined(separator: " ")
        case .moduleUnreachable, .unknown:
            return String(localized: .Permissions.permRevokeUnconfirmed(computer: computerName))
        case .refused(code: "operator_confirmation_declined"?):
            return deviceCheckIncomplete
        case let .refused(code):
            return refused(code, on: computerName)
        }
    }

    static func notice(forRevokeError error: Error, computerName: String? = nil,
                                   includeComputerName: Bool = false) -> String {
        let presentedName = includeComputerName ? computerName : nil
        if let code = error.managementCode {
            // A coded error frame means cingulate refused the whole request.
            // With `permissions_unavailable` it called no provider, so trying
            // again is safe.
            if code == "permissions_unavailable" {
                return String(localized: .Permissions.permServiceUnreachable(computer: presentedName))
            }
            return refused(code, on: presentedName)
        }
        switch SendFailureDisposition(error) {
        case .notEnqueued:
            return String(localized: .Permissions.permRevokeNotSent(computer: computerName))
        case .unknown:
            return notice(for: .unknown(nil), computerName: presentedName) ?? unconfirmedRevoke
        }
    }

    private static func refused(_ code: String?, on computerName: String?) -> String {
        switch code {
        case "not_a_provider":
            return String(localized: .Permissions.permRevokeFailedNotProvider(computer: computerName))
        case "permissions_operator_required":
            return String(localized: .Permissions.permRevokeFailedNotAllowed(computer: computerName))
        default:
            return String(localized: .Permissions.permRevokeFailedRefused(computer: computerName))
        }
    }

    /// Refusals that only a removal on several computers can get.
    static func refusal(_ code: String?, on computer: String?) -> String? {
        switch code {
        case "row_changed": String(localized: .Permissions.permRevokeChanged)
        case "grant_id_required": String(localized: .Permissions.makeupPluginUnclearRevokeTarget(computer: computer))
        case "scope_unsupported": String(localized: .Permissions.makeupPluginCannotRevokeAll(computer: computer))
        default: nil
        }
    }
}
