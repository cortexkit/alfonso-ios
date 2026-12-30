import Foundation
import SubcFed

/// The sentence the Flows screens show for each of basal's refusal codes.
///
/// The code alone decides (`Error.managementCode`); the refusal's message is
/// basal's wording for its own logs and may change without notice.
enum FlowRefusal {
    /// Refusals of a read that the phone can't fix by asking again: basal
    /// serves flows only to the person's own paired phone, through a route
    /// the computer vouches for.
    static let unavailableCodes: Set<String> = ["not_permitted", "operator_carrier_required"]

    /// Refusal of a resume while the choice after a restore is still open.
    static let restorePending = "restore_pending"

    /// Refusal of a resume that needs the person's approval first.
    static let waitingForCard = "waiting_for_card"

    /// Refusals of a pause or resume. A code this build doesn't know, or one
    /// that only an uninstall should get, reads as a plain refusal.
    static func switchSentence(for code: String, computerName: String? = nil) -> String {
        switch code {
        case "persona_off":
            String(localized: .Flows.flowSwitchPersonaOff)
        case "agent_retired":
            String(localized: .Flows.flowSwitchRetired)
        case "flow_removed":
            String(localized: .Flows.flowSwitchRemoved)
        case "not_found":
            String(localized: .Flows.flowSwitchGone(computer: computerName))
        case "not_permitted", "operator_carrier_required":
            sentence(for: code, computerName: computerName)
        case "consent_unavailable":
            String(localized: .Flows.flowSwitchTryAgain)
        default:
            String(localized: .Flows.flowRefusedOther(computer: computerName))
        }
    }

    static func sentence(for code: String, computerName: String? = nil) -> String {
        switch code {
        case "managed_by_core":
            String(localized: .Flows.flowUninstallManaged(computer: computerName))
        case "not_found":
            String(localized: .Flows.flowUninstallGone(computer: computerName))
        case "not_permitted":
            String(localized: .Flows.flowRefusedOwner(computer: computerName))
        case "operator_carrier_required":
            String(localized: .Flows.flowRefusedUnconfirmed(computer: computerName))
        case "invalid_params":
            String(localized: .Flows.flowRefusedParams(computer: computerName))
        case "flow_removed":
            String(localized: .Flows.flowUninstallRemoved)
        default:
            String(localized: .Flows.flowRefusedOther(computer: computerName))
        }
    }

    /// Whether basal refused a request because it holds a member that this
    /// basal doesn't know. A refused watch ends with the module's error.
    static func isUnknownParameter(_ error: any Error) -> Bool {
        ((error as? ManagementWatchEnd)?.moduleErrorCode ?? error.managementCode) == "invalid_params"
    }

    /// Whether a read was refused with one of `unavailableCodes`, which the
    /// screens show as the computer offering no flows to this device, rather
    /// than as a read that failed just now.
    static func isUnavailable(_ error: any Error) -> Bool {
        guard let code = error.managementCode else { return false }
        return unavailableCodes.contains(code)
    }
}

/// Why a pause, resume or uninstall has no usable answer.
enum FlowCallFailure: Equatable, Sendable {
    /// basal refused, with its code. The causes only say why.
    case refused(code: String, causes: Trouble.Causes? = nil)
    /// The automation stays paused until the person has approved it. `id` is the computer's id of the request for that.
    case waitsForCard(id: String)
    /// The request never reached the computer, so nothing changed.
    case notSent
    /// The reply was lost or couldn't be read: the request may have gone through.
    case unknown

    /// Sorts a failed call by its error's type and code, never its wording.
    /// Only a refusal carries a code: a failure without one may have lost a
    /// reply to a request that went through.
    init(_ error: any Error) {
        if let code = error.managementCode {
            // Only a request that basal has seen filed can be opened.
            if code == FlowRefusal.waitingForCard, case let .object(detail)? = error.managementDetail,
               detail["card_filed"] == .boolean(true), case let .string(id)? = detail["elicitation_id"], !id.isEmpty {
                self = .waitsForCard(id: id)
            } else {
                self = .refused(code: code, causes: Trouble.Causes(refusal: error))
            }
        } else if SendFailureDisposition(error) == .notEnqueued {
            self = .notSent
        } else {
            self = .unknown
        }
    }
}

extension FlowActionLedger.Notice {
    func message(computerName: String?) -> String {
        switch self {
        case let .refused(code, _): FlowRefusal.switchSentence(for: code, computerName: computerName)
        case .waitsForCard: FlowRefusal.switchSentence(for: FlowRefusal.waitingForCard, computerName: computerName)
        case .notSent: String(localized: .Flows.flowSwitchNotSent(computer: computerName))
        case .unsure: String(localized: .Flows.flowSwitchUnsure)
        }
    }
}

/// What tapping Uninstall on a flow came to.
///
/// basal's `flow.uninstall` is idempotent: a flow already removed answers
/// `changed: false`. So when a reply is lost, tapping again is safe and
/// finds out what happened.
enum FlowUninstallOutcome: Equatable, Sendable {
    /// The flow is removed now.
    case uninstalled
    /// The flow was already removed, as it is when an earlier tap's reply was
    /// lost after it went through.
    case alreadyUninstalled
    /// basal refused, with its code. The causes only say why.
    case refused(code: String, causes: Trouble.Causes? = nil)
    /// The request never reached the computer, so nothing changed.
    case notSent
    /// The reply was lost or couldn't be read: the flow may be removed.
    case unknown
    /// Another uninstall, or a pause of the same flow, was still waiting for
    /// its reply, so this one wasn't sent.
    case busy

    init(reply: FlowUninstallReply) {
        if !reply.removed {
            // basal always answers removed:true; anything else is a reply this
            // build can't vouch for, and a repeat is safe.
            self = .unknown
        } else {
            self = reply.changed ? .uninstalled : .alreadyUninstalled
        }
    }

    init(failure error: any Error) {
        self = switch FlowCallFailure(error) {
        case let .refused(code, causes): .refused(code: code, causes: causes)
        case .waitsForCard: .refused(code: FlowRefusal.waitingForCard)
        case .notSent: .notSent
        case .unknown: .unknown
        }
    }

    /// Sends one uninstall through `client` and reads what came back.
    static func sending(_ flowID: String, through client: any ManagementClient) async -> FlowUninstallOutcome {
        do {
            return FlowUninstallOutcome(reply: try await client.uninstallFlow(flowID: flowID))
        } catch {
            return FlowUninstallOutcome(failure: error)
        }
    }

    /// Whether the flow is gone now, whether or not this request removed it,
    /// so the list is read again.
    var changedTheList: Bool {
        self == .uninstalled || self == .alreadyUninstalled
    }

    /// The sentence the flow's page shows for the outcome.
    var message: String {
        message(computerName: nil)
    }

    func message(computerName: String?) -> String {
        switch self {
        case .uninstalled:
            String(localized: .Flows.flowUninstalled(computer: computerName))
        case .alreadyUninstalled:
            String(localized: .Flows.flowUninstalledBefore)
        case let .refused(code, _):
            FlowRefusal.sentence(for: code, computerName: computerName)
        case .notSent:
            String(localized: .Flows.flowUninstallNotSent(computer: computerName))
        case .unknown:
            String(localized: .Flows.flowUninstallUnsure)
        case .busy:
            String(localized: .Flows.flowUninstallBusy)
        }
    }
}
