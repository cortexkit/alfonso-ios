import Foundation
import SubcFed

/// What the panel says when a model change didn't go through, in plain
/// words: never a raw code or the computer's own text.
enum HeadModelFailure {
    /// The computer refused the change, by its code and, for a refused
    /// parameter, the reason prefrontal gives in its detail.
    static func refusalSentence(code: String, reason: String? = nil, computer: String? = nil) -> String {
        switch code {
        case "operator_required":
            return String(localized: .Composer.modelNeedsOwner(computer: computer))
        case "runner_head_not_runner_head":
            return String(localized: .Composer.modelNotFromPhone)
        case "runner_head_head_selection_unadvertised", "runner_head_session_change_unadvertised":
            return String(localized: .Composer.modelRunnerCantSwitch)
        case "runner_head_scope_mismatch":
            return String(localized: .Composer.modelMoved)
        case "invalid_params" where reason == "unsupported_tier":
            return String(localized: .Composer.modelSpeedRefused)
        case "invalid_params" where reason == "unsupported_model":
            return String(localized: .Composer.modelRefused)
        default:
            return String(localized: .Composer.modelNotChangedByComputer)
        }
    }

    /// The sentence for `error`: a refusal by its code, a call that never left
    /// the phone, or one whose fate is unknown.
    static func sentence(for error: any Error, computer: String? = nil) -> String {
        if let code = error.managementCode {
            return refusalSentence(code: code, reason: detailReason(error), computer: computer)
        }
        if error.provedNotSent {
            return notSent
        }
        return String(localized: .Composer.modelUnknownDropped)
    }

    /// The change provably never reached the computer.
    static let notSent = String(localized: .Composer.modelNotSent)
    /// The lost change's outcome is final and the head runs another model.
    static let notChanged = String(localized: .Composer.modelNotChanged)
    /// The lost change hasn't settled yet and the head doesn't run it yet.
    static let notKnownYet = String(localized: .Composer.modelNotKnownYet)

    /// The `reason` prefrontal puts in a refusal's detail, such as `unsupported_model`.
    static func detailReason(_ error: any Error) -> String? {
        guard case let .object(detail)? = error.managementDetail,
              case let .string(reason)? = detail["reason"] else { return nil }
        return reason
    }

    /// Shown while a change whose reply was lost is looked up.
    static let checking = String(localized: .Composer.panelChecking)
}
