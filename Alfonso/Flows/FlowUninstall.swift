import Foundation

/// The sentence the Flows screens show for each of basal's refusal codes.
///
/// The code alone decides (`Error.managementCode`); the refusal's message is
/// basal's wording for its own logs and may change without notice.
enum FlowRefusal {
    /// Refusals of a read that the phone can't fix by asking again: basal
    /// serves flows only to the person's own paired phone, through a route
    /// the computer vouches for.
    static let unavailableCodes: Set<String> = ["not_permitted", "operator_carrier_required"]

    /// Refusals of a pause or resume. A code this build doesn't know, or one
    /// that only an uninstall should get, reads as a plain refusal.
    static func switchSentence(for code: String, computerName: String? = nil) -> String {
        switch code {
        case "persona_off":
            "It's switched off for all Fonsos with this persona. Switch it on there first."
        case "agent_retired":
            "Its Fonso has retired, so it can't run again."
        case "flow_removed":
            "It was uninstalled, so it can't be turned back on."
        case "not_found":
            "\(computerName ?? "The computer") no longer has it."
        case "not_permitted", "operator_carrier_required":
            sentence(for: code, computerName: computerName)
        default:
            "\(computerName ?? "The computer") refused the request."
        }
    }

    static func sentence(for code: String, computerName: String? = nil) -> String {
        switch code {
        case "managed_by_core":
            "Agent Coordination manages this flow as part of a Fonso's persona or a package, so it can't be uninstalled here. Change that configuration on \(computerName ?? "the computer") instead."
        case "not_found":
            "\(computerName ?? "The computer") no longer has this flow."
        case "not_permitted":
            "\(computerName ?? "The computer") lets only its owner manage flows, and didn't accept this request as theirs."
        case "operator_carrier_required":
            "\(computerName ?? "The computer") couldn't confirm this request came from your paired phone, so it refused it."
        case "invalid_params":
            "\(computerName ?? "The computer") didn't accept the request. This version of Alfonso may not match the computer's version."
        case "flow_removed":
            "This flow was uninstalled, so it can't be turned back on."
        default:
            "\(computerName ?? "The computer") refused the request."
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
    /// basal refused, with its code.
    case refused(code: String)
    /// The request never reached the computer, so nothing changed.
    case notSent
    /// The reply was lost or couldn't be read: the request may have gone through.
    case unknown

    /// Sorts a failed call by its error's type and code, never its wording.
    /// Only a refusal carries a code: a failure without one may have lost a
    /// reply to a request that went through.
    init(_ error: any Error) {
        if let code = error.managementCode {
            self = .refused(code: code)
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
        case let .refused(code): FlowRefusal.switchSentence(for: code, computerName: computerName)
        case .notSent: "Couldn't reach \(computerName ?? "the computer"). Nothing was changed."
        case .unsure: "Couldn't tell whether that worked. Try again."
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
    /// basal refused, with its code.
    case refused(code: String)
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
        case let .refused(code): .refused(code: code)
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
            "Uninstalled. The flow won't run again, and \(computerName ?? "the computer") keeps its history."
        case .alreadyUninstalled:
            "This flow was already uninstalled."
        case let .refused(code):
            FlowRefusal.sentence(for: code, computerName: computerName)
        case .notSent:
            "Couldn't reach \(computerName ?? "the computer"). Nothing was uninstalled."
        case .unknown:
            "The reply was lost, so the flow may already be uninstalled. Tap Uninstall again to find out: repeating it is safe."
        case .busy:
            "Another flow is still being uninstalled. Try again once it finishes."
        }
    }
}
