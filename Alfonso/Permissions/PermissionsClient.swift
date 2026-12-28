import CoreFoundation
import Foundation
import SubcChatAskSupport

/// One standing grant a holder has at one provider module on the
/// computer, as cingulate's `permissions.list_all` reports it.
///
/// Wire enums (`holder.kind`, `group`, `scope`, `effect`) stay as served strings:
/// a provider may add a value this build has never seen, and a Swift enum would
/// turn that into a failed read of the whole page. The labels are shown as
/// given; nothing on the phone composes wording from `scope`.
struct PermissionGrant: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let module: String
    /// The agent the grant belongs to; for a worker's grant, its head agent.
    /// Absent for grants held by a project or another non-agent holder.
    let agentID: String?
    let holderKind: String
    let holderAgentID: String?
    let holderScopeRef: String?
    /// The installed flow that holds the grant, for a `flow` holder.
    let holderFlowID: String?
    let subjectLabel: String
    let scope: String
    let scopeLabel: String
    let group: String?
    let grantedAtMs: Int64
    /// Absent for a grant that never expires. A flow's grant served without
    /// one lasts while that flow version stays installed.
    let expiresAtMs: Int64?
    let cardRef: String?
    /// The HTTP methods the grant allows, when the module limits them.
    let methods: [String]?

    var holderModuleID: String? = nil
    var holderName: String? = nil
    var holderLabel: String? = nil
    var holderProjectRoot: String? = nil
    /// The holder's `workers` flag: the Fonso's workers may also use this grant.
    /// Served on a Fonso's fleet rows; absent means false. Stored as a plain Bool
    /// so a saved list from before this field fails to decode and is read again
    /// in full, rather than showing such a grant as the Fonso's alone.
    var holderWorkers = false
    /// Absence means a grant. Only `deny` is understood as a standing refusal;
    /// future effects stay visible without being presented as access.
    var effect: String? = nil
    /// Optional provenance, kept open so future sources remain listable.
    var source: String? = nil
    /// `at_or_before` is an upper bound, not an exact grant time.
    var grantedAtBound: String? = nil
    /// A holder-bound permission ends with its holder even when it also has a timed expiry.
    var endsWithHolder: Bool? = nil
    /// Cingulate has saved a revoke of this grant that its module hasn't
    /// applied yet (`revoke_pending`). The grant still works until then, so
    /// the row stays, and it reads "Revoke pending" instead of offering Revoke.
    var revokePending = false

    /// Saved with the inventory. Older caches must reload because they may have
    /// saved a kept row as live and reused its list version.
    var keptRemoval: PermissionKeptRemoval = .notKept

    /// A replacement can reuse the provider's id and the same visible terms.
    struct FleetIdentity: Codable, Equatable, Sendable {
        let grantID: String
        let recordDigest: String
    }
    var fleetIdentity: FleetIdentity? = nil

    /// Why an allowing row doesn't count on its computer.
    var hold: PermissionHold? = nil
    /// The signed record behind a row that counts on several computers.
    var shared: PermissionShared? = nil
    /// The whole sentence of a shared "Don't allow".
    var line: String? = nil
    /// Why an allowed thing doesn't work now although it's in force, in the provider's own words.
    var problem: String? = nil
    /// What a removal changes beyond the permission itself, in the provider's own words.
    var removalNote: String? = nil

    /// Validated sending or reply-only account details, never encoded to disk.
    var emailScope: PermissionEmailScope? = nil

    /// The labels and matching `words` sent by the provider, with their original JSON keys, for display only.
    var displayRecord: Data? = nil

    private enum CodingKeys: String, CodingKey {
        case id, module, agentID, holderKind, holderAgentID, holderScopeRef, holderFlowID
        case subjectLabel, scope, scopeLabel, group, grantedAtMs, expiresAtMs, cardRef, methods
        case holderModuleID, holderName, holderLabel, holderProjectRoot, holderWorkers, effect, source, grantedAtBound
        case endsWithHolder, revokePending, keptRemoval, fleetIdentity, hold, shared, line, problem, removalNote
        case displayRecord
    }

    var grantsAccess: Bool { !keptRemoval.isKept && effect == nil }
    /// Whether the row counts on the computer that lists it.
    var isInForce: Bool { grantsAccess && hold == nil }

    var isPlexusRule: Bool { Self.isPlexusRule(module: module, scope: scope) }
    var isAnyAlfonsoRule: Bool { isPlexusRule && holderKind == "any" }

    static func isPlexusRule(module: String, scope: String) -> Bool {
        module == "plexus" && (scope == "action_rule" || scope == "target_rule")
    }

    var isRecognizedPlexusRule: Bool {
        guard !keptRemoval.isKept, isPlexusRule, effect == nil || effect == "deny" else { return false }
        switch holderKind {
        case "agent":
            guard let holderAgentID, !holderAgentID.isEmpty else { return false }
            return agentID == nil || agentID == holderAgentID
        case "module": return holderModuleID.map { !$0.isEmpty } == true && agentID == nil && holderAgentID == nil
        case "any", "paired": return agentID == nil && holderAgentID == nil
        default: return false
        }
    }

    var effectStatusLine: String? {
        switch effect {
        case nil: return nil
        case "deny": return String(localized: .Permissions.permRefused)
        default: return String(localized: .Permissions.permEffectUnknown)
        }
    }

    /// Bare identity of a module or enrolled program; never the revoke provider.
    var programHolderID: String? {
        let identity: String?
        switch holderKind {
        case "module", "installed_module": identity = holderModuleID
        case "enrolled": identity = holderName
        default: identity = nil
        }
        return identity.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Prefer the supplied label; otherwise show the module or enrolled program's name.
    var programHolderTitle: String? {
        installedModuleTitle
            ?? programHolderID.map { holderLabel ?? (holderKind == "module" ? ModuleNames.name(for: $0) : $0) }
    }

    /// What a holder that isn't one of CortexKit's own modules, but one the
    /// person installed, is called. Its label is only what the module says
    /// about itself, so its id always stands beside it, and an id that equals
    /// an own module's never gets that module's name.
    var installedModuleTitle: String? { installedModuleName.map { String(localized: .Permissions.permInstalledModule(name: $0)) } }

    /// The module's label with its id, without the remark that the person installed it.
    var installedModuleName: String? {
        guard holderKind == "installed_module", let id = programHolderID.map(DisplayLiteral.text) else { return nil }
        let label = holderLabel.map(DisplayLiteral.text)?.trimmingCharacters(in: .whitespaces) ?? ""
        return label.isEmpty || label == id ? id : "\(label) (\(id))"
    }

    /// Grant ids are opaque per provider, so a grant is only identified by its
    /// module together with its id.
    var key: PermissionGrantKey { PermissionGrantKey(module: module, id: id) }

    /// As broad as the danger option that minted it.
    var isBroad: Bool { isInForce && group == "danger" }

    /// Held by one of an agent's workers rather than by the agent itself.
    var isThroughWorker: Bool { holderKind == "worker" }

    /// A Fonso's grant that its workers may also use. Listed under its own
    /// "<Fonso> and its workers" entry, right before the Fonso's own.
    var isForFonsoAndWorkers: Bool { holderWorkers && holderKind == "agent" && owningAgentID != nil }

    /// Held by an installed flow rather than by an agent or the operator.
    var isHeldByFlow: Bool { holderKind == "flow" }

    /// The agent whose section the grant belongs in, or nil when the operator
    /// holds it. A worker grant names its head agent in `agent_id`; the
    /// holder's own agent id is only a fallback for a row that omits it.
    var owningAgentID: String? {
        guard holderKind != "project", !isAnyAlfonsoRule else { return nil }
        if let agentID, !agentID.isEmpty { return agentID }
        guard holderKind != "operator", let holderAgentID, !holderAgentID.isEmpty else { return nil }
        return holderAgentID
    }
}

/// The address of one grant: the module that enforces it and its id there.
struct PermissionGrantKey: Hashable, Sendable {
    let module: String
    let id: String
}

/// What one provider module answered.
struct PermissionModuleReading: Codable, Equatable, Sendable {
    /// Why a module's grants could not be shown.
    enum Unreadable: Codable, Equatable, Sendable {
        /// Cingulate could not reach the module, or its call failed.
        case unreachable
        /// The module declares the capability but does not serve the list.
        case unsupported
        /// A status this build does not know, an `ok` without grants, or a
        /// grants value that is not a list. Treated as unreadable, never as
        /// an empty list: the module may well hold grants.
        case unreadableReply
    }

    enum State: Codable, Equatable, Sendable {
        /// The module listed its grants. `unreadableRows` counts grant rows
        /// this build could not decode, so a missing row is reported rather
        /// than silently dropped.
        case listed(grants: [PermissionGrant], unreadableRows: Int)
        /// Approvals can't reach the module and serves the rows it read last.
        /// It accepts their removal now and applies it when the module is back.
        case lastRead(grants: [PermissionGrant], unreadableRows: Int, atMs: Int64)
        case unreadable(Unreadable)
    }

    let module: String
    let state: State
    /// The module itself couldn't read some of its permissions, and applies none of those until it can. The rows it
    /// did send are good. Optional, so that a list saved before this existed still opens.
    var incomplete: Bool? = nil
    /// The JSON object with the reasons for ``state`` that Approvals passed on from the module. Saved with the list, because the
    /// computer sends no reasons again for a list that hasn't changed.
    var reasons: Data? = nil

    var causes: Trouble.Causes? { reasons.map { Trouble.Causes(object: $0) } }

    /// Whether a row that isn't in this list may still exist, unread by its module.
    var mayMissRows: Bool { incomplete == true }

    var grants: [PermissionGrant] {
        switch state {
        case let .listed(grants, _), let .lastRead(grants, _, _): grants
        case .unreadable: []
        }
    }

    /// Rows served that this build couldn't decode.
    var unreadableRows: Int {
        switch state {
        case let .listed(_, count), let .lastRead(_, count, _): count
        case .unreadable: 0
        }
    }

    /// Whether every row the module has was served and decoded, now or when it was last read.
    var isComplete: Bool {
        if case .unreadable = state { return false }
        return unreadableRows == 0
    }

    var lastReadAt: Date? {
        guard case let .lastRead(_, _, ms) = state else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1_000)
    }
}

/// A `permissions.list_all` reply.
enum PermissionsListReply: Equatable, Sendable {
    /// The inventory has not changed since `since_version`; keep what is shown.
    case unchanged(version: String)
    /// `wentBack` comes only when the read asked for it.
    case inventory(version: String, modules: [PermissionModuleReading], wentBack: PermissionsWentBack? = nil)

    var version: String {
        switch self {
        case let .unchanged(version), let .inventory(version, _, _): return version
        }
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

/// A service's display text, not Markdown or a link. An unreadable optional message must not invalidate its reply.
struct ServiceNotice: Decodable, Equatable, Sendable {
    let line: String?

    init(from decoder: Decoder) throws {
        line = Self.read(try? decoder.singleValueContainer().decode(String.self))
    }

    static func read(_ value: Any?, maximumLength: Int? = nil) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              maximumLength.map({ text.count <= $0 }) ?? true,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return text
    }
}

/// Typed permissions operations over the raw management seam. Both are served
/// by cingulate; the routing lives in `FedManagementClient.moduleOverrides`.
extension ManagementClient {
    /// Every standing grant across the modules that hold them.
    ///
    /// `sinceVersion` is the version of the inventory already on screen; when
    /// nothing changed the reply is `.unchanged` and carries no modules.
    /// Opt in to email scope only when the caller can show account-scoped email rules, including replies, and to
    /// the last read rows of a module that is off only when it says that they are old. The latter also asks which
    /// modules couldn't read some of their own permissions. `canSign` asks for the rows that wait for this phone's signature
    /// and for the records of shared refusals. A build that can't sign never asks for them. `includeWentBack` asks whether the
    /// permissions are from an older day.
    func permissionsListAll(sinceVersion: String? = nil, includeEmailScope: Bool = false,
                            includeLastRead: Bool = false, canSign: Bool = false,
                            includeWentBack: Bool = false) async throws -> PermissionsListReply {
        var params: [String: any Sendable] = [:]
        if let sinceVersion { params["since_version"] = sinceVersion }
        let features = (includeEmailScope ? ["email-scope", "email-scope-replies"] : []) + (includeLastRead ? ["last-read-permissions", "incomplete-permissions"] : [])
            + (canSign ? [PermissionsPrepare.feature] : []) + (includeWentBack ? [PermissionsWentBack.feature] : [])
        if !features.isEmpty { params["clientFeatures"] = features }
        let data = try await call(method: FedOperation.permissionsListAll.rawValue, params: params)
        return try PermissionsReplyParser.listReply(from: data, sinceVersion: sinceVersion)
    }

    /// Sends one tracked `permissions.revoke` with exactly `{module, id}`, the id passed through as given, or in the form for a permission
    /// that counts on several computers if `scope` says how far it reaches.
    /// The answer is parsed by `PermissionsReplyParser.revokeOutcome`; an error and an unreadable reply keep
    /// the effect id, so the answer can be read back later without sending the revoke again.
    func sendPermissionRevoke(module: String, id: String, scope: PermissionRevokeScope? = nil,
                              dispatchAllowed: (@Sendable () -> Bool)? = nil) async -> PermissionRevokeAttempt {
        let reply: ManagementTrackedReply
        do {
            reply = try await callTracked(
                method: FedOperation.permissionsRevoke.rawValue,
                params: scope?.params(module: module, id: id) ?? ["module": module, "id": id], dispatchAllowed: dispatchAllowed)
        } catch let tracked as ManagementTrackedCallError {
            return PermissionRevokeAttempt(result: .failure(tracked.underlying), effect: tracked.effect,
                                           causes: Trouble.Causes(refusal: tracked.underlying))
        } catch {
            return PermissionRevokeAttempt(result: .failure(error), effect: nil, causes: Trouble.Causes(refusal: error))
        }
        do {
            return PermissionRevokeAttempt(
                result: .success(try PermissionsReplyParser.revokeOutcome(from: reply.body, of: .init(module: module, id: id))),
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

/// Decodes permissions replies, validating email scope before normalizing the other row keys.
///
/// Written over the parsed value tree rather than one Codable model, so that
/// each level fails only as far as it must: an unknown key is ignored, an
/// unknown status makes one module unreadable, and one bad grant row costs
/// that row (and is counted), never the page.
enum PermissionsReplyParser {
    /// `sinceVersion` is the version the request sent. An `unchanged` reply is accepted only when it echoes exactly
    /// that version and carries no modules; anything else throws, so the caller keeps the list and version it holds.
    static func listReply(from data: Data, sinceVersion: String? = nil) throws -> PermissionsListReply {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagementCallError(message: "permissions list reply was not an object")
        }
        guard let version = object["version"] as? String, !version.isEmpty else {
            throw ManagementCallError(message: "permissions list reply had no version")
        }
        if object["unchanged"] as? Bool == true {
            guard let sinceVersion, version.utf8.elementsEqual(sinceVersion.utf8), object["modules"] == nil else {
                throw ManagementCallError(message: "permissions list reply was unchanged from a version it wasn't asked about")
            }
            return .unchanged(version: version)
        }
        guard let modules = object["modules"] as? [Any] else {
            throw ManagementCallError(message: "permissions list reply had no modules")
        }
        return .inventory(version: version, modules: try modules.map(moduleReading), wentBack: PermissionsWentBack(object["went_back"]))
    }

    private static func moduleReading(_ value: Any) throws -> PermissionModuleReading {
        guard let object = value as? [String: Any],
              let module = object["module"] as? String, !module.isEmpty
        else {
            // A module entry that does not even name its module cannot be
            // shown as a line of its own, and dropping it would hide that a
            // provider exists. Failing the read keeps the last list on screen.
            throw ManagementCallError(message: "permissions list named a module without an id")
        }
        let status = object["status"] as? String
        var incomplete = object["incomplete"] as? Bool
        let state: PermissionModuleReading.State
        switch status {
        case "ok":
            if let rows = object["grants"] as? [Any] {
                let grants = rows.compactMap { grant($0, in: module) }
                state = .listed(grants: grants, unreadableRows: rows.count - grants.count)
            } else {
                state = .unreadable(.unreadableReply)
            }
        case "unreachable":
            if let last = object["last_read"] as? [String: Any], let rows = last["grants"] as? [Any],
               let atMs = integer(last["read_at_ms"]) {
                let grants = rows.compactMap { grant($0, in: module) }
                state = .lastRead(grants: grants, unreadableRows: rows.count - grants.count, atMs: atMs)
                incomplete = last["incomplete"] as? Bool ?? incomplete
            } else {
                state = .unreadable(.unreachable)
            }
        case "unsupported":
            state = .unreadable(.unsupported)
        default:
            state = .unreadable(.unreadableReply)
        }
        return PermissionModuleReading(module: module, state: state, incomplete: incomplete == true ? true : nil,
                                       reasons: Trouble.Causes(in: object)?.object)
    }

    static func grant(_ value: Any, in outerModule: String) -> PermissionGrant? {
        guard var raw = value as? [String: Any] else { return nil }
        // Keep only what the words describe; the inventory does not need extra provider metadata on disk.
        let displayRecord = raw["words"].flatMap { _ -> Data? in
            let members = ["subject_label", "subjectLabel", "scope_label", "scopeLabel", "removal_note", "removalNote", "line", "problem", "words"]
            let served = raw.filter { members.contains($0.key) }
            guard let data = try? JSONSerialization.data(withJSONObject: served, options: .sortedKeys), data.count <= 1_048_576 else { return nil }
            return data
        }
        // Take out the closed subtree before normalizing the open grant row. A remaining alias makes the
        // email metadata ambiguous even if the exact wire key was also present.
        let rawEmailScope = raw.removeValue(forKey: "email_scope")
        guard let row = JSONKeyNormalizer.camelize(raw) as? [String: Any],
              let id = row["id"] as? String, !id.isEmpty,
              let module = row["module"] as? String, module == outerModule,
              let holder = row["holder"] as? [String: Any],
              let holderKind = holder["kind"] as? String,
              let subjectLabel = row["subjectLabel"] as? String,
              let scope = row["scope"] as? String,
              let scopeLabel = row["scopeLabel"] as? String,
              let grantedAtMs = (row["grantedAtMs"] as? NSNumber)?.int64Value
        else { return nil }
        let effect = row["effect"] as? String
        guard row["effect"] == nil || effect.map({ !$0.isEmpty }) == true else { return nil }
        let pending = row["revokePending"] as? [String: Any]
        if row["revokePending"] != nil {
            guard integer(pending?["requestedAtMs"]) != nil else { return nil }
        }
        // `workers` is a boolean or absent (false). Any other value makes the
        // row unreadable rather than guessing who may use the grant.
        let workers = holder["workers"]
        let holderWorkers = (workers as? NSNumber).flatMap { number -> Bool? in
            CFGetTypeID(number) == CFBooleanGetTypeID() ? number.boolValue : nil
        }
        guard workers == nil || workers is NSNull || holderWorkers != nil else { return nil }
        if PermissionGrant.isPlexusRule(module: module, scope: scope) {
            guard !holderKind.isEmpty, integer(row["grantedAtMs"]) != nil,
                  validRuleMetadata(row: row, holder: holder) else { return nil }
        }
        let fleet = row["fleet"] as? [String: Any]
        // Only a refusal has this id. A row that has it and seems to allow something can't be shown as either.
        guard fleet?["denyId"] == nil || effect == "deny" else { return nil }
        let fleetIdentity: PermissionGrant.FleetIdentity?
        if let grantID = fleet?["grantId"] as? String, let digest = fleet?["recordDigest"] as? String {
            fleetIdentity = .init(grantID: grantID, recordDigest: digest)
        } else {
            fleetIdentity = nil
        }
        let keptRemoval = PermissionKeptRemoval.read(from: row)
        return PermissionGrant(
            id: id,
            module: module,
            agentID: row["agentId"] as? String,
            holderKind: holderKind,
            holderAgentID: holder["agentId"] as? String,
            holderScopeRef: holder["scopeRef"] as? String,
            holderFlowID: holder["flowId"] as? String,
            subjectLabel: subjectLabel,
            scope: scope,
            scopeLabel: scopeLabel,
            group: row["group"] as? String,
            grantedAtMs: grantedAtMs,
            expiresAtMs: (row["expiresAtMs"] as? NSNumber)?.int64Value,
            cardRef: row["cardRef"] as? String,
            methods: (row["methods"] as? [Any])?.compactMap { $0 as? String },
            holderModuleID: holder["moduleId"] as? String,
            holderName: holder["name"] as? String,
            holderLabel: holder["label"] as? String,
            holderProjectRoot: holder["projectRoot"] as? String ?? holder["project_root"] as? String,
            holderWorkers: holderWorkers ?? false,
            effect: effect,
            source: row["source"] as? String,
            grantedAtBound: row["grantedAtBound"] as? String,
            endsWithHolder: row["endsWithHolder"] as? Bool,
            revokePending: pending != nil && !keptRemoval.isKept,
            keptRemoval: keptRemoval,
            fleetIdentity: fleetIdentity,
            hold: effect == nil ? PermissionHold.read(row) : nil,
            shared: PermissionShared.read(fleet, refuses: effect == "deny"),
            line: ServiceNotice.read(row["line"], maximumLength: 2_000),
            problem: effect == nil ? ServiceNotice.read((row["problem"] as? [String: Any])?["text"], maximumLength: 2_000) : nil,
            removalNote: ServiceNotice.read(row["removalNote"], maximumLength: 200),
            emailScope: row["emailScope"] == nil
                ? PermissionEmailScope(rawEmailScope, module: module, scope: scope, effect: effect) : nil,
            displayRecord: displayRecord)
    }

    /// Reject malformed rule metadata instead of silently treating the value as absent.
    private static func validRuleMetadata(row: [String: Any], holder: [String: Any]) -> Bool {
        func optional(_ object: [String: Any], _ key: String, accepts: (Any) -> Bool) -> Bool {
            guard let value = object[key], !(value is NSNull) else { return true }
            return accepts(value)
        }
        return ["agentId", "group", "cardRef", "source", "grantedAtBound"].allSatisfy {
            optional(row, $0) { $0 is String }
        } && ["agentId", "scopeRef", "flowId", "moduleId", "name", "label", "projectRoot", "project_root"].allSatisfy {
            optional(holder, $0) { $0 is String }
        } && optional(row, "expiresAtMs") { integer($0) != nil }
          && optional(row, "methods") { $0 is [String] }
          && optional(row, "endsWithHolder") {
              guard let number = $0 as? NSNumber else { return false }
              return CFGetTypeID(number) == CFBooleanGetTypeID()
          }
    }

    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }

    /// The reasons beside the one outcome of a revoke, which `revokeOutcome` has read.
    static func revokeCauses(from data: Data) -> Trouble.Causes? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let entries = object["results"] as? [[String: Any]]
        return Trouble.Causes(in: entries.map { $0.first ?? [:] } ?? object)
    }

    /// A request with a reach is answered with a list. The app always asks for one row, so one entry has to be about `row`.
    static func revokeOutcome(from data: Data, of row: PermissionGrantKey? = nil) throws -> PermissionRevokeOutcome {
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
