import Foundation
import SubcFed

/// The Sign-ins & keys operations on the paired phone's route: the Credential
/// Vault's `connectors.list` read and its eight `manage.*` changes, as the
/// vault's `manage-phone-v1` samples record them (copied into
/// `AlfonsoTests/Fixtures/manage-phone-v1`), and Model Catalog's
/// `plan.prices` read for the plan sheet.
///
/// The vault (module `claustrum`) matches each request's members exactly and
/// knows the phone by its attested route, and Model Catalog's read takes only
/// its own arguments, so every body goes out exactly as built here, with no
/// identity fields (`FedManagementClient.identityFreeOperations`). Both
/// reply in snake_case, read as their samples spell it, so the replies are
/// never camelized (`FedManagementClient.verbatimReplyOperations`).
enum SignInsWire {
    static let moduleID = SecretModule.moduleID

    /// The eight changes, in the order the samples' manifest lists them.
    static let changes: [FedOperation] = [
        .manageLogout, .manageRemove, .manageReactivate, .manageSetPlan, .manageSetChargeBasis,
        .manageClearCondition, .manageRevokeGrant, .manageSyncResolve,
    ]

    /// The two changes that keep a key or a secret on one computer, as the
    /// vault's `manage-this-computer-only-v1` samples record them. They stand
    /// apart from `changes` because they're offered only where the computer
    /// lists them itself (`ManagementClient.listsOperation`).
    static let oneComputerChanges: [FedOperation] = [.manageSetThisComputerOnly, .manageSecretSetThisComputerOnly]

    static let operations = Set(([FedOperation.connectorsList, .planPrices, .manageSecretEdit] + changes + oneComputerChanges).map(\.rawValue))

    /// Model Catalog's module, which serves `plan.prices`.
    static let catalogModuleID = "fusiform"

    /// The vault serves the list and the changes; Model Catalog serves the
    /// plans. The routing scan in ModuleRoutingTests looks for each operation
    /// spelled out here.
    static let moduleOverrides = [
        FedOperation.connectorsList.rawValue: moduleID,
        FedOperation.manageLogout.rawValue: moduleID,
        FedOperation.manageRemove.rawValue: moduleID,
        FedOperation.manageReactivate.rawValue: moduleID,
        FedOperation.manageSetPlan.rawValue: moduleID,
        FedOperation.manageSetChargeBasis.rawValue: moduleID,
        FedOperation.manageClearCondition.rawValue: moduleID,
        FedOperation.manageRevokeGrant.rawValue: moduleID,
        FedOperation.manageSyncResolve.rawValue: moduleID,
        FedOperation.manageSetThisComputerOnly.rawValue: moduleID,
        FedOperation.manageSecretSetThisComputerOnly.rawValue: moduleID,
        FedOperation.manageSecretEdit.rawValue: moduleID,
        FedOperation.planPrices.rawValue: catalogModuleID,
    ]

    /// A reply body as a keyed object. The transport has already taken the
    /// frame's `result` member out, so this is the operation's own object.
    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagementCallError(message: "The vault's reply was not an object.", malformedReply: true)
        }
        return object
    }
}

// MARK: - The list

/// One `connectors.list` reply: the sign-ins and keys one computer's vault
/// holds, in the vault's order.
struct SignInList: Equatable, Sendable {
    /// The vault's own member id (`fed-computer:<32 hex>`), when it sent one.
    let computer: String?
    let rows: [SignInRow]
    /// Rows this build couldn't read. Each is left out on its own, so one
    /// row in a shape this app doesn't know costs only that row.
    let unreadable: Int

    /// Reads a `connectors.list` reply row by row.
    static func decode(_ data: Data) throws -> SignInList {
        let object = try SignInsWire.object(data)
        guard let raw = object["rows"] as? [Any] else {
            throw ManagementCallError(message: "The vault's list had no rows.", malformedReply: true)
        }
        var rows: [SignInRow] = []
        var unreadable = 0
        let decoder = JSONDecoder()
        for entry in raw {
            do {
                let bytes = try JSONSerialization.data(withJSONObject: entry)
                rows.append(try decoder.decode(SignInRow.self, from: bytes))
            } catch {
                unreadable += 1
            }
        }
        let computer = (object["computer"] as? String).flatMap { SecretRules.isMemberID($0) ? $0 : nil }
        return SignInList(computer: computer, rows: rows, unreadable: unreadable)
    }
}

/// One sign-in or key in the vault's list. Every wire word (kind, state,
/// category, plan source, charge basis, condition reason, setup step) is kept
/// as the string the vault sent; the typed readings below map each to a case
/// this build knows, with a case for any other value, so a new word never
/// makes a row unreadable.
struct SignInRow: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let incarnation: String
    let kind: String
    let name: String
    let label: String?
    let category: String?
    /// Model Catalog's id for the row's provider, when the vault knows it.
    let providerID: String?
    let addedAtMs: Int64?
    /// The member id of the computer that keeps the sign-in, on a copy.
    let homeComputer: String?
    let thisComputerOnly: Bool?
    let plan: Plan?
    /// Absent when the vault can't tell how the key is charged: an unpriced
    /// plan leaves the member out entirely rather than sending a value.
    let chargeBasis: String?
    let chargeBasisSource: String?
    let permissions: [Permission]
    /// The free allowance the person set on a pay-per-use key, if any.
    let allowance: SignInAllowance?
    let setup: [SetupStep]
    let state: String
    let condition: Condition?
    /// The versions sync keeps of this key, or nil when sync doesn't share it.
    let sync: [SyncItem]?
    /// The different values two computers saved under this name, waiting for
    /// the person to keep one.
    let conflict: [SyncItem]?

    struct Plan: Decodable, Equatable, Sendable {
        let name: String?
        let source: String?
        let tier: String?
    }

    /// A permission the person gave on this row: its grant id, and the label
    /// the phone route serves beside it in `permission_labels`, which is what
    /// the confirmation summaries call it. A permission with no label is
    /// never listed, since the page never shows a grant id.
    struct Permission: Equatable, Sendable, Hashable {
        let id: String
        let label: String?

        init(id: String, label: String? = nil) {
            self.id = id
            self.label = label
        }
    }

    private struct PermissionLabel: Decodable {
        let id: String
        let label: String
    }

    struct SetupStep: Decodable, Equatable, Sendable {
        let step: String
        let state: String
        let remedy: String?
    }

    struct Condition: Decodable, Equatable, Sendable {
        let reason: String
        let sinceMs: Int64?
        let actionURL: String?

        private enum CodingKeys: String, CodingKey { case reason, sinceMs = "since_ms", actionURL = "action_url" }
    }

    struct SyncItem: Decodable, Equatable, Sendable {
        let itemID: String
        let version: Int
        let owner: String?
        let createdAtMs: Int64?
        let inUse: Bool

        private enum CodingKeys: String, CodingKey {
            case itemID = "item_id", version, owner, createdAtMs = "created_at_ms", inUse = "in_use"
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            itemID = try fields.decode(String.self, forKey: .itemID)
            version = try fields.decode(Int.self, forKey: .version)
            owner = try fields.decodeIfPresent(String.self, forKey: .owner)
            createdAtMs = try fields.decodeIfPresent(Int64.self, forKey: .createdAtMs)
            inUse = try fields.decodeIfPresent(Bool.self, forKey: .inUse) ?? false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, incarnation, kind, name, label, category, providerID = "fusiform_provider_id"
        case addedAtMs = "added_at_ms", homeComputer = "home_computer", plan
        case thisComputerOnly = "this_computer_only"
        case chargeBasis = "charge_basis", chargeBasisSource = "charge_basis_source"
        case permissions, permissionLabels = "permission_labels", setup, status, condition, sync, conflict = "sync_conflict"
        /// The free allowance on a pay-per-use key, absent when none is set.
        case allowance = "charge_allowance"
    }

    private enum StatusKeys: String, CodingKey { case state }
    private enum SyncKeys: String, CodingKey { case items }
    private enum ConflictKeys: String, CodingKey { case candidates }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        incarnation = try fields.decode(String.self, forKey: .incarnation)
        kind = try fields.decode(String.self, forKey: .kind)
        name = try fields.decode(String.self, forKey: .name)
        label = try fields.decodeIfPresent(String.self, forKey: .label)
        category = try fields.decodeIfPresent(String.self, forKey: .category)
        providerID = try fields.decodeIfPresent(String.self, forKey: .providerID)
        addedAtMs = try fields.decodeIfPresent(Int64.self, forKey: .addedAtMs)
        homeComputer = try fields.decodeIfPresent(String.self, forKey: .homeComputer)
        thisComputerOnly = try fields.decodeIfPresent(Bool.self, forKey: .thisComputerOnly)
        plan = try fields.decodeIfPresent(Plan.self, forKey: .plan)
        chargeBasis = try fields.decodeIfPresent(String.self, forKey: .chargeBasis)
        chargeBasisSource = try fields.decodeIfPresent(String.self, forKey: .chargeBasisSource)
        let ids = try fields.decodeIfPresent([String].self, forKey: .permissions) ?? []
        let labels = try fields.decodeIfPresent([PermissionLabel].self, forKey: .permissionLabels) ?? []
        permissions = ids.map { id in Permission(id: id, label: labels.first { $0.id.utf8.elementsEqual(id.utf8) }?.label) }
        allowance = try? fields.decodeIfPresent(SignInAllowance.self, forKey: .allowance)
        setup = try fields.decodeIfPresent([SetupStep].self, forKey: .setup) ?? []
        state = try fields.nestedContainer(keyedBy: StatusKeys.self, forKey: .status).decode(String.self, forKey: .state)
        condition = try fields.decodeIfPresent(Condition.self, forKey: .condition)
        sync = try fields.contains(.sync)
            ? fields.nestedContainer(keyedBy: SyncKeys.self, forKey: .sync).decodeIfPresent([SyncItem].self, forKey: .items) ?? []
            : nil
        conflict = try fields.contains(.conflict)
            ? fields.nestedContainer(keyedBy: ConflictKeys.self, forKey: .conflict).decode([SyncItem].self, forKey: .candidates)
            : nil
    }
}

/// A free monthly allowance on a pay-per-use key: `{"amount": "10", "unit":
/// "usd"}`, the amount as a decimal string.
struct SignInAllowance: Codable, Equatable, Sendable {
    let amount: String
    let unit: String

    var param: [String: any Sendable] { ["amount": amount, "unit": unit] }
}

// MARK: - Typed readings of the row's wire words

enum SignInKind: Equatable, Sendable {
    case apiKey, account, other(String)

    init(wire: String) {
        self = switch wire {
        case "api_key": .apiKey
        case "account": .account
        default: .other(wire)
        }
    }
}

enum SignInState: Equatable, Sendable {
    case ok, needsSignIn, keyRefused, signedOut, damaged, other(String)

    init(wire: String) {
        self = switch wire {
        case "ok": .ok
        case "needs_sign_in": .needsSignIn
        case "key_refused": .keyRefused
        case "signed_out": .signedOut
        case "damaged": .damaged
        default: .other(wire)
        }
    }
}

enum SignInConditionReason: Equatable, Sendable {
    case verificationRequired, ineligible, other(String)

    init(wire: String) {
        self = switch wire {
        case "provider_verification_required": .verificationRequired
        case "provider_ineligible": .ineligible
        default: .other(wire)
        }
    }
}

/// The groups the list shows, in Desktop's order.
enum SignInGroup: CaseIterable, Equatable, Sendable {
    case aiModels, search, cloud, communication, other

    init(wire: String?) {
        self = switch wire {
        case "ai_models": .aiModels
        case "search": .search
        case "infrastructure": .cloud
        case "communication": .communication
        default: .other
        }
    }
}

/// How a key is charged. Only the values the vault has recorded are named;
/// any other arrives as `.other` and reads as unknown.
enum SignInChargeBasis: Equatable, Sendable {
    case coveredByPlan, payPerUse, other(String)

    init(wire: String) {
        self = switch wire {
        case "subscription_included": .coveredByPlan
        case "metered_api": .payPerUse
        default: .other(wire)
        }
    }

    var wire: String {
        switch self {
        case .coveredByPlan: "subscription_included"
        case .payPerUse: "metered_api"
        case let .other(wire): wire
        }
    }
}

extension SignInRow {
    var kindValue: SignInKind { SignInKind(wire: kind) }
    var stateValue: SignInState { SignInState(wire: state) }
    var group: SignInGroup { SignInGroup(wire: category) }
    var conditionReason: SignInConditionReason? { condition.map { SignInConditionReason(wire: $0.reason) } }
    var isCopy: Bool { homeComputer != nil }
    var chargeBasisValue: SignInChargeBasis? { chargeBasis.map(SignInChargeBasis.init(wire:)) }
    /// Whether the person chose how the key is charged, rather than the vault
    /// working it out from the plan or the kind of key. The vault writes
    /// `override` for the person's own choice; `plan` (the row's plan price),
    /// `method` (the sign-in method's own basis), an absent source and any
    /// source this build doesn't know all mean the default.
    var chargeBasisIsChosen: Bool { chargeBasisSource == "override" }
    /// The `home` setup step's state on a copy: whether the computer that
    /// keeps it has checked it.
    var homeCheck: String? { setup.first { $0.step == "home" }?.state }
}

// MARK: - Refusals

/// The vault's refusal of a change or a read, by its code. The page shows this
/// app's own sentence for the code or the shared words for the vault's reason.
/// The vault's `message` only stands in the details that a person can copy.
struct SignInRefusal: Error, Equatable, Sendable {
    enum Code: Equatable, Sendable {
        case approvalDeclined, approvalUnavailable
        /// The row is a copy. Carries the member id of the computer that keeps
        /// the sign-in, when the vault sent a well-formed one.
        case homeElsewhere(String?)
        case rowChanged, notFound, syncConflictUnresolved
        /// The change has to reach the person's other computers, and the vault can't send it to them.
        case syncNotReady(SharingOff?)
        case pairingUnavailable, phoneNotRegistered, phoneNotAttested
        /// The vault answers no phone until somebody switches that on there.
        case phoneAccessOff
        case invalidParams, storeError, needsReauth
        case other(String)
    }

    /// What somebody has switched off on the vault's computer. Older vaults don't say.
    enum SharingOff: String, Sendable {
        case savedKeys = "secrets_sync_off"
        case signIns = "login_sharing_off"
    }

    let code: Code
    /// The vault's reasons, which a page puts into words. What the app does goes by the code.
    private(set) var causes: Trouble.Causes?

    init(code: Code) { self.code = code }

    init(code: String, detail: [String: Any]?, reason: String? = nil) {
        self.code = switch code {
        case "approval_declined": .approvalDeclined
        case "approval_unavailable": .approvalUnavailable
        case "manage_home_elsewhere":
            .homeElsewhere((detail?["home_computer"] as? String).flatMap { SecretRules.isMemberID($0) ? $0 : nil })
        case "row_changed": .rowChanged
        // Desktop's codes for a change aimed at a copy read like the phone's own.
        case "condition_home_owned", "remote_record_home_watch", "credential_id_is_remote": .homeElsewhere(nil)
        case "not_found": .notFound
        case "sync_conflict_unresolved": .syncConflictUnresolved
        case "sync_not_ready": .syncNotReady(reason.flatMap(SharingOff.init(rawValue:)))
        case "pairing_unavailable": .pairingUnavailable
        case "phone_not_registered": .phoneNotRegistered
        case "phone_not_attested": .phoneNotAttested
        case "phone_access_off": .phoneAccessOff
        case "invalid_params": .invalidParams
        case "store_error": .storeError
        case "needs_reauth": .needsReauth
        default: .other(code)
        }
    }

    /// The refusal a reply body carries (`{"error": {code, detail?}}`), or nil
    /// when the body is the operation's own result.
    init?(reply data: Data) {
        guard let object = try? SignInsWire.object(data), let error = object["error"] as? [String: Any],
              let code = error["code"] as? String else { return nil }
        self.init(code: code, detail: error["detail"] as? [String: Any], reason: error["reason"] as? String)
        causes = Trouble.Causes(in: error["detail"] as? [String: Any], message: error["message"] as? String)
    }

    /// The refusal a failed call carries, when the transport raised it as an
    /// error with the vault's code.
    init?(error: any Error) {
        guard let code = error.managementCode else { return nil }
        var detail: [String: Any]?
        if case let .object(members)? = error.managementDetail, case let .string(home)? = members["home_computer"] {
            detail = ["home_computer": home]
        }
        self.init(code: code, detail: detail)
        causes = Trouble.Causes(refusal: error)
    }
}

// MARK: - Change replies

/// The replies of the eight changes, as the samples record them. Each is read
/// to check the change is the one the vault answered; the page reads the list
/// again after every change either way.
enum SignInReplies {
    struct Logout: Decodable, Equatable {
        let handlesRevoked: Int
        let intentCleared: Bool
        let stateChanged: Bool
        private enum CodingKeys: String, CodingKey {
            case handlesRevoked = "handles_revoked", intentCleared = "intent_cleared", stateChanged = "state_changed"
        }
    }

    struct Remove: Decodable, Equatable {
        let handlesDeleted: Int
        let removed: Bool
        private enum CodingKeys: String, CodingKey { case handlesDeleted = "handles_deleted", removed }
    }

    struct Reactivate: Decodable, Equatable {
        let stateChanged: Bool
        private enum CodingKeys: String, CodingKey { case stateChanged = "state_changed" }
    }

    struct SetPlan: Decodable, Equatable {
        /// Nil when the plan set by hand was cleared.
        let planTier: String?
        private enum CodingKeys: String, CodingKey { case planTier = "plan_tier" }
    }

    struct SetChargeBasis: Decodable, Equatable {
        let chargeBasis: String?
        private enum CodingKeys: String, CodingKey { case chargeBasis = "charge_basis" }
    }

    struct ClearCondition: Decodable, Equatable {
        /// False when the row had no problem to clear.
        let cleared: Bool
    }

    struct RevokeGrant: Decodable, Equatable {
        let outcome: String
    }

    struct SyncResolve: Decodable, Equatable {
        let status: String
    }

    struct SetThisComputerOnly: Decodable, Equatable {
        let thisComputerOnly: Bool
        private enum CodingKeys: String, CodingKey { case thisComputerOnly = "this_computer_only" }
    }

    /// Reads `data` as the reply of `operation`, throwing when it is not that
    /// reply's shape.
    static func check(_ data: Data, for operation: FedOperation) throws {
        let decoder = JSONDecoder()
        switch operation {
        case .manageLogout: _ = try decoder.decode(Logout.self, from: data)
        case .manageRemove: _ = try decoder.decode(Remove.self, from: data)
        case .manageReactivate: _ = try decoder.decode(Reactivate.self, from: data)
        case .manageSetPlan: _ = try decoder.decode(SetPlan.self, from: data)
        case .manageSetChargeBasis: _ = try decoder.decode(SetChargeBasis.self, from: data)
        case .manageClearCondition: _ = try decoder.decode(ClearCondition.self, from: data)
        case .manageRevokeGrant: _ = try decoder.decode(RevokeGrant.self, from: data)
        case .manageSyncResolve: _ = try decoder.decode(SyncResolve.self, from: data)
        case .manageSetThisComputerOnly, .manageSecretSetThisComputerOnly:
            _ = try decoder.decode(SetThisComputerOnly.self, from: data)
        default: throw ManagementCallError(message: "\(operation.rawValue) is not a Sign-ins & keys change.")
        }
    }
}
