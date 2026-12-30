import Foundation
import SubcChatAskSupport

// The removal of a plugin's permission, which the page of a Fonso does itself. All other removals go through the shared rules
// (`PermissionDriver`).

/// Names a permission that counts on several computers by what the person has seen, so that a newer one under the same row is never removed
/// in its place.
struct PermissionEverywhere: Equatable, Sendable {
    let grantID: String
    let rowKey: String

    func params(module: String, id: String) -> [String: any Sendable] {
        let target: [String: any Sendable] = ["module": module, "id": id, "grant_id": grantID, "row_key": rowKey]
        return ["scope": "all_computers", "targets": [target]]
    }
}

/// What cingulate reported for one `permissions.revoke`.
///
/// `outcome` arrives as a string and an unknown one is kept as `.unknown`, which
/// callers must treat as ambiguous: the grant may or may not be gone, so the
/// page reloads and never sends the revoke again.
enum PermissionRevokeOutcome: Equatable, Sendable {
    case revoked
    /// Revoked, and work that was running under the grant is being stopped.
    case stopping
    /// Revoked, and the removal took more with it, which the module says in one sentence.
    case revokedMore(message: String)
    /// The provider no longer had the grant.
    case alreadyGone
    /// The provider could not be reached, or its reply was lost: the grant
    /// may or may not have been revoked.
    case moduleUnreachable
    /// Cingulate saved the revoke, but its final effect is not confirmed.
    case pending(message: String?)
    case refused(code: String?)
    case unknown(String?)

    var isPending: Bool {
        if case .pending = self { return true }
        return false
    }
}

extension ManagementClient {
    /// Sends one tracked `permissions.revoke` with exactly `{module, id}`, the id passed through as given. With `everywhere` it ends that
    /// permission on all of the person's computers.
    /// The answer is parsed by `PermissionsReplyParser.revokeOutcome`; an error and an unreadable reply keep
    /// the effect id, so the answer can be read back later without sending the revoke again.
    func sendPermissionRevoke(module: String, id: String, everywhere: PermissionEverywhere? = nil) async -> PermissionRevokeAttempt {
        let reply: ManagementTrackedReply
        do {
            reply = try await callTracked(
                method: FedOperation.permissionsRevoke.rawValue,
                params: everywhere?.params(module: module, id: id) ?? ["module": module, "id": id])
        } catch let tracked as ManagementTrackedCallError {
            return PermissionRevokeAttempt(result: .failure(tracked.underlying), effect: tracked.effect,
                                           causes: Trouble.Causes(refusal: tracked.underlying))
        } catch {
            return PermissionRevokeAttempt(result: .failure(error), effect: nil, causes: Trouble.Causes(refusal: error))
        }
        do {
            return PermissionRevokeAttempt(
                result: .success(try PermissionsReplyParser.revokeOutcome(from: reply.body, of: (module, id))),
                effect: reply.effect, causes: PermissionsReplyParser.revokeCauses(from: reply.body))
        } catch {
            // An unreadable answer doesn't show that the revoke didn't happen.
            return PermissionRevokeAttempt(result: .failure(error), effect: reply.effect)
        }
    }

    /// What the transport recorded for a revoke whose answer was lost, by its effect id. Sends nothing.
    /// A lookup made right after the send passes `PermissionRevokeAttempt.replyAllowance`.
    func settledPermissionRevoke(effect: String, timeout: Duration = SettledMutation.lookupTimeout) async -> SettledMutation {
        await settledMutation(effect: effect, method: FedOperation.permissionsRevoke.rawValue, timeout: timeout)
    }
}

/// One tracked `permissions.revoke`: the parsed answer or the error the call ended with, and the effect id the
/// transport gave it. A missing effect id proves neither a refusal nor that nothing was sent.
struct PermissionRevokeAttempt: Sendable {
    let result: Result<PermissionRevokeOutcome, any Error>
    let effect: String?
    /// Why the removal was refused or waits, or what else it brought about. It only says it: what the app does goes by ``result``.
    var causes: Trouble.Causes? = nil

    /// How long a revoke's answer can take. Before Approvals removes a "Don't allow" rule, a rule whose
    /// effect it doesn't know, or a row it couldn't read, it waits up to 290 seconds for the person to
    /// pass the device check. The call itself already runs under the transport's 300-second call
    /// deadline. A reply lost on the way back is looked up for this long too, so the outcome isn't
    /// given up on while the person may still be answering.
    static let replyAllowance: Duration = .seconds(300)
}

enum PermissionsReplyParser {
    /// The reasons beside the one outcome of a revoke, which `revokeOutcome` has read.
    static func revokeCauses(from data: Data) -> Trouble.Causes? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let entries = object["results"] as? [[String: Any]]
        return Trouble.Causes(in: entries.map { $0.first ?? [:] } ?? object)
    }

    /// A request with a reach is answered with a list. The app always asks for one row, so one entry has to be about `row`.
    static func revokeOutcome(from data: Data, of row: (module: String, id: String)? = nil) throws -> PermissionRevokeOutcome {
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagementCallError(message: "permissions revoke reply was not an object")
        }
        if let results = object["results"] {
            guard let entries = results as? [[String: Any]], entries.count == 1,
                  row.map({ entries[0]["module"] as? String == $0.module && entries[0]["id"] as? String == $0.id }) ?? true else {
                throw ManagementCallError(message: "permissions revoke reply wasn't about the one row")
            }
            object = entries[0]
        }
        let outcome = object["outcome"] as? String
        switch outcome {
        case "revoked":
            return ServiceNotice.read(object["message"], maximumLength: 200).map { .revokedMore(message: $0) } ?? .revoked
        case "stopping": return .stopping
        case "already_gone": return .alreadyGone
        case "module_unreachable": return .moduleUnreachable
        case "pending": return .pending(message: ServiceNotice.read(object["message"], maximumLength: 200))
        case "refused": return .refused(code: object["code"] as? String)
        default: return .unknown(outcome)
        }
    }
}
