import CoreFoundation
import Foundation

enum VaultAccessRefusal: Equatable, Sendable {
    case expired, alreadyDecided, statementChanged, principalNotEnrolled, notFound
    case enrollmentNameInUse, enrollmentNameHasGrants, phoneNotAttested, phoneNotRegistered
    case pairingUnavailable, secretHomeElsewhere, remoteSetupIncomplete, storeError, invalidParams, approvalInvalid
    case invalidPrincipal, invalidCategoryName, busKeyReserved, transferKeyReserved, fleetKeyReserved
    case unknown(String)

    init(code: String) {
        self = switch code {
        case "expired": .expired
        case "already_decided": .alreadyDecided
        case "statement_changed": .statementChanged
        case "principal_not_enrolled": .principalNotEnrolled
        case "not_found": .notFound
        case "enrollment_name_in_use": .enrollmentNameInUse
        case "enrollment_name_has_grants": .enrollmentNameHasGrants
        case "phone_not_attested": .phoneNotAttested
        case "phone_not_registered": .phoneNotRegistered
        case "pairing_unavailable": .pairingUnavailable
        case "secret_home_elsewhere": .secretHomeElsewhere
        case "remote_setup_incomplete": .remoteSetupIncomplete
        case "store_error": .storeError
        case "invalid_params": .invalidParams
        case "approval_invalid": .approvalInvalid
        case "invalid_principal": .invalidPrincipal
        case "invalid_category_name": .invalidCategoryName
        case "bus_key_reserved": .busKeyReserved
        case "transfer_key_reserved": .transferKeyReserved
        case "fleet_key_reserved": .fleetKeyReserved
        default: .unknown(code)
        }
    }

    /// Codes that `access.approve` returns only for an ended request or a failed apply.
    var isFinalDecision: Bool {
        switch self {
        case .expired, .alreadyDecided, .statementChanged, .principalNotEnrolled, .notFound,
             .enrollmentNameInUse, .enrollmentNameHasGrants, .invalidPrincipal, .invalidCategoryName,
             .busKeyReserved, .transferKeyReserved, .fleetKeyReserved: true
        default: false
        }
    }

    var isKnownNondecision: Bool {
        switch self {
        case .pairingUnavailable, .secretHomeElsewhere, .remoteSetupIncomplete, .storeError,
             .phoneNotAttested, .phoneNotRegistered, .invalidParams, .approvalInvalid: true
        default: false
        }
    }
}

enum VaultAccessVaultReply: Equatable, Sendable {
    case approved, refused(VaultAccessRefusal), notSent, unknown

    init(body: Data, statement: VaultAccessStatement) {
        if let refusal = SecretRefusal(reply: body) { self = .refused(.init(code: refusal.code)); return }
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(object.keys) == ["state", "request_id", "result"], object["state"] as? String == "approved",
              object["request_id"] as? String == statement.requestID,
              let result = object["result"] as? [String: Any]
        else { self = .unknown; return }
        let valid: Bool
        switch statement.kind {
        case .enroll:
            let keys: Set<String> = statement.displayName == nil
                ? ["enrollment_id", "name"] : ["enrollment_id", "name", "display_name"]
            valid = Set(result.keys) == keys && result["enrollment_id"] is String
                && result["name"] as? String == statement.finalName
                && (result["display_name"] as? String).map { Data($0.utf8) } == statement.displayName.map { Data($0.utf8) }
        case .grant:
            var keys: Set<String> = ["grant_created"]
            if result["declared_covers"] != nil { keys.insert("declared_covers") }
            if Self.isBoolean(result["grant_created"], false) { keys.insert("already_granted") }
            valid = Set(result.keys) == keys
                && (result["declared_covers"] == nil || Self.isBoolean(result["declared_covers"], true))
                && (Self.isBoolean(result["grant_created"], true) || Self.isBoolean(result["already_granted"], true))
        }
        self = valid ? .approved : .unknown
    }

    private static func isBoolean(_ value: Any?, _ expected: Bool) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue == expected
    }
}

extension ManagementClient {
    func approveVaultAccess(_ signed: VaultAccessApproval.Signed, statement: VaultAccessStatement,
                            dispatchAllowed: (@Sendable () -> Bool)? = nil) async -> (reply: VaultAccessVaultReply, effect: String?) {
        do {
            let reply = try await callTracked(method: FedOperation.accessApprove.rawValue, params: signed.params,
                                              dispatchAllowed: dispatchAllowed)
            return (VaultAccessVaultReply(body: reply.body, statement: statement), reply.effect)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let failure = tracked?.underlying ?? error
            if failure.provedNotSent { return (.notSent, tracked?.effect) }
            if let code = failure.managementCode { return (.refused(.init(code: code)), tracked?.effect) }
            return (.unknown, tracked?.effect)
        }
    }
}
