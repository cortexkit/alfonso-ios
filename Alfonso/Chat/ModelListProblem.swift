import Foundation

/// Why a chat can't use the computer's list of AI models: the `cause` a runner
/// sends beside the code `catalog_withdrawn`.
enum ModelListProblem: Equatable, Sendable {
    static let code = "catalog_withdrawn"

    /// CortexKit withdrew the list.
    case withdrawn
    /// The list can't be checked, or is trusted again but wasn't read yet.
    case unchecked
    /// The list is trusted, but isn't the one that a reply began with.
    case replaced

    /// Nil for a cause this phone doesn't know, which must not be worded as a
    /// withdrawn list.
    init?(cause: String?) {
        switch cause {
        case nil: self = .withdrawn
        case "trust_record_unreadable", "model_list_refresh_failed": self = .unchecked
        case "model_list_replaced": self = .replaced
        default: return nil
        }
    }

    /// Why a reply stopped between two of its steps.
    func stoppedReply(computerName: String?) -> String {
        switch self {
        case .withdrawn: String(localized: .Chat.replyModelsWithdrawn)
        case .unchecked: String(localized: .Chat.replyModelsUnchecked(computer: computerName))
        case .replaced: String(localized: .Chat.replyModelsReplaced)
        }
    }
}
