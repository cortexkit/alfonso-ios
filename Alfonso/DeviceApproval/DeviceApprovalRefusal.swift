import Foundation
import SubcFed

/// A device-approval refusal from the service, named for what the phone does
/// about it.
///
/// Read from the reply's HTTP status and its `error` code together, never
/// from message text: the design fixes every route's status and code pairs
/// (§5 and §14), and the same code under another status is a different
/// answer. A pair this build doesn't know stays `other`, with both values, so
/// it is shown as an unknown refusal rather than guessed at.
enum DeviceApprovalRefusal: Equatable, Sendable {
    /// 403 `device_approval_required`: this phone has no registered action
    /// key yet. The phone registers one before it answers.
    case actionKeyRequired
    /// 409 `phone_action_key_conflict`: the account already holds a different
    /// action key for this phone, one this phone no longer has. Registering
    /// again can't fix it; only successor enrollment can (§8).
    case actionKeyConflict
    /// 403 `device_pending`: this phone is itself still waiting for approval.
    case devicePending
    /// 403 `account_not_active`: the account has been closed or merged away.
    case accountNotActive
    /// 401 `auth_failed`, `revoked` or `device_token_expired`: the device
    /// token was refused. That says nothing about the device: only a refused
    /// renewal can say that it was removed from the account.
    case notAuthenticated
    /// 401 `signature_invalid`: the service didn't accept the signature.
    case signatureInvalid
    /// 401 `approver_removed`: this phone can no longer act for the account.
    case approverRemoved
    /// 409 `approver_changed`: this phone's approval generation moved on;
    /// fetch a fresh challenge.
    case approverChanged
    /// 409 `challenge_expired`: fetch a fresh challenge.
    case challengeExpired
    /// 409 `challenge_spent`: the challenge was used for something else;
    /// fetch a fresh one.
    case challengeSpent
    /// 404 `enrollment_not_found`, `removal_not_found` or `merge_not_found`.
    case operationNotFound
    /// 409 `enrollment_conflict` or `removal_conflict`: the operation changed
    /// since the card was shown, or another device decided it; re-read it.
    /// For a signed removal it means that the removal is stored already.
    case operationChanged
    /// 409: someone already decided the operation. The code says how:
    /// `enrollment_cancelled`, `enrollment_already_active`,
    /// `removal_already_decided` or `merge_already_committed`.
    case alreadyDecided(code: String)
    /// 503 `activation_pending` on an approval: the account has no room for
    /// one more device. While a device joins, the same answer only means that
    /// it has to wait (`retryLater`).
    case accountFull
    /// 429 or 503: try again later, after the service's delay when it gave one.
    case retryLater(seconds: UInt64?)
    /// 409 `sequence_exhausted`: a counter on the service ran out; only an
    /// operator can repair it.
    case sequenceExhausted
    /// 400 `invalid_request`: the service read the request as malformed.
    case invalidRequest
    /// 413 `payload_too_large`.
    case payloadTooLarge
    /// Any other status and code pair.
    case other(status: Int, code: String)

    init(status: Int, code: String, retryAfterSeconds: UInt64?) {
        switch (status, code) {
        case (403, "device_approval_required"): self = .actionKeyRequired
        case (409, "phone_action_key_conflict"): self = .actionKeyConflict
        case (403, "device_pending"): self = .devicePending
        case (403, "account_not_active"): self = .accountNotActive
        case (401, "auth_failed"), (401, "revoked"), (401, "device_token_expired"): self = .notAuthenticated
        case (401, "signature_invalid"): self = .signatureInvalid
        case (401, "approver_removed"): self = .approverRemoved
        case (409, "approver_changed"): self = .approverChanged
        case (409, "challenge_expired"): self = .challengeExpired
        case (409, "challenge_spent"): self = .challengeSpent
        case (404, "enrollment_not_found"), (404, "removal_not_found"), (404, "merge_not_found"):
            self = .operationNotFound
        case (409, "enrollment_conflict"), (409, "removal_conflict"):
            self = .operationChanged
        case (409, "enrollment_cancelled"), (409, "enrollment_already_active"),
             (409, "removal_already_decided"), (409, "merge_already_committed"):
            self = .alreadyDecided(code: code)
        case (429, "rate_limited"), (429, "challenge_limit"), (429, "pending_limit"),
             (429, "enrollment_cooldown"), (503, "approval_unavailable"),
             (503, "account_check_unavailable"), (503, "activation_pending"):
            self = .retryLater(seconds: retryAfterSeconds)
        case (409, "sequence_exhausted"): self = .sequenceExhausted
        case (400, "invalid_request"): self = .invalidRequest
        case (413, "payload_too_large"): self = .payloadTooLarge
        default: self = .other(status: status, code: code)
        }
    }

    /// A refusal SubcFed has already checked against the route's closed list.
    init(_ refusal: DeviceApprovalServerRefusal, route: DeviceApprovalRoute? = nil) {
        if route == .approve, refusal.statusCode == 503, refusal.code.rawValue == "activation_pending" {
            self = .accountFull
            return
        }
        self.init(status: refusal.statusCode, code: refusal.code.rawValue,
                  retryAfterSeconds: refusal.retryAfterSeconds)
    }
}
