import Foundation
import SubcFed

struct ManifestBindingResult: Equatable, Sendable {
    let proposalID: String
    let version: Int64
    let manifestSHA256: String

    init(body: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { throw ManifestBindingFault.notAnObject }
        try ManifestBindingReading.keys(root, ["status", "proposal_id", "version", "manifest_sha256"])
        guard root["status"] as? String == "approved",
              let id = root["proposal_id"] as? String, CrockfordULID.isCanonical(id)
        else { throw ManifestBindingFault.invalid("approval") }
        proposalID = id
        version = try ManifestBindingReading.integer(root, "version", positive: true)
        manifestSHA256 = try ManifestBindingReading.hash(root, "manifest_sha256")
    }
}

struct ManifestBindingRefusal: Equatable, Sendable {
    let code: String
    let remedyMemberID: String?

    init(code: String, remedyMemberID: String? = nil) {
        self.code = code
        self.remedyMemberID = remedyMemberID
    }

    init?(body: Data) {
        guard let refusal = SecretRefusal(reply: body) else { return nil }
        self.init(code: refusal.code, remedyMemberID: refusal.remedyMemberID)
    }

    /// Only refusals that cannot be repaired for this request remove Allow.
    /// Unrecognized codes stay retryable rather than closing off a valid request.
    var preventsApproval: Bool {
        switch code {
        case "superseded", "expired", "already_bound", "bound_to_other_agent", "unknown_version", "stale_base": true
        default: false
        }
    }

    /// Server messages and codes never appear in copy. The name comes from the
    /// paired-computer directory, not from a refusal body.
    func sentence(computerName: String? = nil) -> String {
        let computer = computerName.flatMap { $0.isEmpty ? nil : $0 } ?? "The computer"
        switch code {
        case "approval_invalid": return "\(computer) didn't accept this approval."
        case "expired": return "This request has expired."
        case "superseded": return "A newer request has replaced this one."
        case "phone_not_registered": return "\(computer) doesn't have this phone's approval key yet."
        case "pairing_unavailable": return "\(computer) couldn't check this phone's pairing."
        case "secret_home_elsewhere": return "This repository approval belongs on another computer."
        case "remote_setup_incomplete": return "\(computer) can't find the computer that handles repository approvals."
        case "manifest_setup_incomplete", "secret_setup_incomplete":
            return "\(computer) isn't set up for repository approvals yet."
        case "store_error": return "\(computer) couldn't save this repository approval."
        case "not_found": return "\(computer) can't serve this request."
        case "invalid_params": return "This version of Alfonso may not match \(computerName ?? "the computer")."
        case "one_tap_disabled": return "One-tap repository approval is turned off."
        case "identity_mismatch": return "The Fonso's bot doesn't match this request."
        case "identity_unavailable": return "\(computer) couldn't check the Fonso's bot."
        case "github_unavailable": return "GitHub couldn't confirm the bot's access."
        case "not_installed": return "The bot isn't installed on this repository."
        case "installation_all": return "The bot has access to all repositories, so one-tap approval isn't available."
        case "installation_unusable": return "The bot's installation can't be used for this request."
        case "installation_too_large": return "The bot has access to too many repositories for one-tap approval."
        case "already_bound": return "The bot is already approved for this Fonso on this repository."
        case "bound_to_other_agent": return "This repository is already assigned to another Fonso."
        case "not_reproducible": return "\(computer) couldn't safely prepare this repository approval."
        case "stale_base": return "Repository access changed while this request was being prepared."
        case "home_unavailable": return "Couldn't reach \(computerName ?? "the computer")."
        case "unknown_version": return "\(computer) doesn't have that repository approval."
        default: return "\(computer) refused this approval."
        }
    }
}

struct ManifestBindingTrackedFailure: Error, Sendable {
    let refusal: ManifestBindingRefusal?
    let effect: String?
    let provedNotSent: Bool
}

enum ManifestBindingSettledApproval: Equatable, Sendable {
    case approved(ManifestBindingResult)
    case refused(ManifestBindingRefusal)
    case notSent
    case unknown

    init(failure: any Error) {
        if failure is FedSettledOutcomeError { self = .unknown }
        else if case .mutationNotSent? = failure.unwrappingUndispatched as? FedFailure { self = .notSent }
        else if let code = failure.managementCode { self = .refused(ManifestBindingRefusal(code: code)) }
        else { self = .unknown }
    }
}

extension ManagementClient {
    /// Call on the agent-secret home client, never the computer that merely
    /// filed the card. FedManagementClient routes this operation to claustrum.
    func approveManifestBinding(_ signed: ManifestBindingApproval.Signed, dispatchAllowed: (@Sendable () -> Bool)? = nil)
        async throws(ManifestBindingTrackedFailure) -> ManifestBindingResult {
        let reply: ManagementTrackedReply
        do {
            reply = try await callTracked(method: FedOperation.manifestApprove.rawValue,
                params: signed.params, dispatchAllowed: dispatchAllowed)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let underlying = tracked?.underlying ?? error
            throw ManifestBindingTrackedFailure(
                refusal: underlying.managementCode.map { ManifestBindingRefusal(code: $0) },
                effect: tracked?.effect, provedNotSent: underlying.provedNotSent)
        }
        if let refusal = ManifestBindingRefusal(body: reply.body) {
            throw ManifestBindingTrackedFailure(refusal: refusal, effect: reply.effect, provedNotSent: false)
        }
        do { return try ManifestBindingResult(body: reply.body) }
        catch { throw ManifestBindingTrackedFailure(refusal: nil, effect: reply.effect, provedNotSent: false) }
    }

    /// Reads this phone's recorded mutation outcome by effect id. No request is
    /// sent to the vault and an unknown outcome never authorizes a blind resend.
    func settledManifestBindingApproval(effect: String, timeout: Duration) async -> ManifestBindingSettledApproval {
        let body: Data
        do {
            body = try await settledOutcome(ofEffect: effect, method: FedOperation.manifestApprove.rawValue, timeout: timeout)
        } catch { return ManifestBindingSettledApproval(failure: error) }
        if let refusal = ManifestBindingRefusal(body: body) { return .refused(refusal) }
        guard let result = try? ManifestBindingResult(body: body) else { return .unknown }
        return .approved(result)
    }
}
