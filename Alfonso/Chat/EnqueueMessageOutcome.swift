import Foundation
import SubcFed

/// What the daemon did with a message sent to an alfonso.
///
/// The failure shapes are kept apart because they need different
/// treatment (`SendProblem.forOutcome`): one is safe to send again, one must
/// not be sent again unchanged, and one is an authorization state the user can
/// have fixed. Collapsing them would either lose a message or duplicate one.
enum EnqueueMessageOutcome: Equatable {
    /// Recorded for delivery. Also covers an uncertain dispatch: the turn is
    /// written once under an idempotency key before dispatch, so an ambiguous
    /// send reconciles against that key and cannot produce a duplicate turn.
    /// A repeat of a message the computer already holds reads as delivered
    /// too: the computer answers with the first receipt, `duplicate: true`.
    case delivered

    /// Settled and final. Retrying cannot change the result — for a missing or
    /// deleted session, sending again would fail identically.
    /// `told` is the computer's own reason. It's only for the message's card and decides nothing.
    case terminalFailure(code: String, message: String?, told: RefusalReason? = nil)

    /// Provably never left the daemon, so sending again is safe and is the only
    /// way the message gets through.
    case notSent

    /// The runner proved nothing reached the agent's host and nothing will run.
    /// The old id is finished; only a new message may carry the words again.
    case notDelivered

    /// The host refused these words and files for good, even under a new id.
    case hostRefused(cause: String?, told: RefusalReason? = nil)

    /// This computer did not pass the message to the agent.
    case agentMoving
    case agentMoved
    case agentHeldElsewhere(holder: String)
    case agentArchived

    /// This device is not on the operator's allowlist for sending. Not a
    /// transport problem and not something retrying fixes.
    case notAuthorized

    /// Parses the documented reply. An unrecognized shape is treated as
    /// terminal rather than delivered: claiming delivery on a reply this client
    /// does not understand is the one failure that loses a message silently.
    init(reply: Any) {
        guard let object = reply as? [String: Any] else {
            self = .terminalFailure(code: "unreadable_reply", message: nil)
            return
        }
        let code = object["code"] as? String
        if let moved = Self.moveRefusal(code: code, detail: object["detail"] as? [String: Any]) {
            self = moved
            return
        }
        if code == "enqueue_not_authorized" {
            self = .notAuthorized
            return
        }
        if object["ok"] as? Bool == true {
            self = .delivered
            return
        }
        let told = Trouble.Causes(in: object["detail"] as? [String: Any], message: object["error"] as? String)
            .map { RefusalReason(causes: $0, module: ChatRouting.readerModule) }
        if code == "not_delivered" {
            self = object["reason"] as? String == "host_refused"
                ? .hostRefused(cause: object["cause"] as? String, told: told) : .notDelivered
            return
        }
        if code == "not_sent" || object["terminal"] as? Bool == false {
            self = .notSent
            return
        }
        self = .terminalFailure(
            code: code ?? "unknown",
            message: object["error"] as? String, told: told)
    }

    static func moveRefusal(_ error: any Error) -> Self? {
        var archive = false
        var holder: String?
        if case let .object(fields)? = error.managementDetail {
            if case let .string(value)? = fields["holder"] { holder = value }
            switch fields["archive"] {
            case nil, .null?, .bool(false)?: break
            default: archive = true
            }
        }
        return moveRefusal(code: error.managementCode, holder: holder, archive: archive)
    }

    private static func moveRefusal(code: String?, detail: [String: Any]?) -> Self? {
        let archive = detail?["archive"]
        return moveRefusal(code: code, holder: detail?["holder"] as? String,
                           archive: archive != nil && !(archive is NSNull) && (archive as? Bool) != false)
    }

    private static func moveRefusal(code: String?, holder: String?, archive: Bool) -> Self? {
        switch code {
        case "session_moving": return .agentMoving
        case "session_held_elsewhere":
            if archive { return .agentArchived }
            if let holder, !holder.isEmpty { return .agentHeldElsewhere(holder: holder) }
            return .agentMoved
        default: return nil
        }
    }

    var isMoveRefusal: Bool {
        switch self {
        case .agentMoving, .agentMoved, .agentHeldElsewhere, .agentArchived: return true
        default: return false
        }
    }
}
