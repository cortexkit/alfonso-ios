import Foundation

/// One secret the vault lists, as `secret.list` describes it: metadata and live
/// grants, never the secret itself and never anything derived from it.
///
/// The vault never sends material, a digest of material or a ciphertext here, so
/// there is nothing to redact: what is decoded is all there is.
struct SecretListEntry: Equatable, Sendable, Identifiable {
    /// The row's scope fields, unioned because each kind fills a different set.
    enum Scope: Equatable, Sendable {
        case apiKey(host: String, pathPrefix: String?, location: String)
        case siteLogin(origin: String)
        case extended(SecretExtendedScope)
        case localProgram(SecretLocalProgramScope)
        /// A kind this build doesn't know, or a row whose fields don't fit its
        /// kind. The row is still listed, because hiding it would make a secret
        /// the person stored invisible to them.
        case unreadable
    }

    let name: String
    /// `agent_api_key`, `site_login`, or one this build doesn't know.
    let kind: String
    /// The 32 lowercase hex characters naming this row's stored incarnation.
    /// An approval statement names it, so a grant cannot outlive a replaced row.
    let incarnation: String
    /// `active`, `corrupt`, or one this build doesn't know.
    let state: String
    let scope: Scope
    let grants: [SecretGrantSummary]
    let flowGrants: [SecretFlowGrantSummary]
    /// A fleet vault's permissions that serve on this computer. A forwarding
    /// vault lists none here; a fleet vault lists only these, with `grants`
    /// and `flowGrants` empty.
    let fleetGrants: [SecretFleetGrant]
    /// Why the vault won't use this row, when it says so: `address_refused`, or
    /// one this build doesn't know.
    let unusableReason: String?
    /// Whether the secret is on this one computer or shared with the others.
    var sharing: SecretSharing
    /// The vault's metadata for this row, including members only the edit rules read.
    let vaultRow: Data?

    init(
        name: String, kind: String, incarnation: String, state: String, scope: Scope,
        grants: [SecretGrantSummary], flowGrants: [SecretFlowGrantSummary] = [],
        fleetGrants: [SecretFleetGrant] = [], unusableReason: String? = nil, sharing: SecretSharing = SecretSharing(),
        vaultRow: Data? = nil
    ) {
        self.name = name
        self.kind = kind
        self.incarnation = incarnation
        self.state = state
        self.scope = scope
        self.grants = grants
        self.flowGrants = flowGrants
        self.fleetGrants = fleetGrants
        self.unusableReason = unusableReason
        self.sharing = sharing
        self.vaultRow = vaultRow
    }

    // The edit projection reads the original row separately; only the decoded list facts stay in list equality.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.kind == rhs.kind && lhs.incarnation == rhs.incarnation && lhs.state == rhs.state
            && lhs.scope == rhs.scope && lhs.grants == rhs.grants && lhs.flowGrants == rhs.flowGrants
            && lhs.fleetGrants == rhs.fleetGrants && lhs.unusableReason == rhs.unusableReason && lhs.sharing == rhs.sharing
    }

    var id: String { name }
    var hasGrants: Bool { !grants.isEmpty || !flowGrants.isEmpty }

    /// Whether it's a password for a program on its computer, such as `sudo`. No other computer can use one.
    var isForAProgram: Bool { kind == SecretModule.Kind.localProgram.rawValue }

    /// Whether the vault holds this row as readable. A corrupt row's grants
    /// cannot be used, and an approval of one will be refused.
    var isActive: Bool { state == "active" }
}

/// One live grant on a secret: who may use it, for how long, and how far.
struct SecretGrantSummary: Equatable, Sendable, Identifiable {
    /// Missing identifies an older vault; null explicitly names no agent.
    enum AgentID: Equatable, Sendable {
        case missing
        case unnamed
        case named(String)
    }

    /// The agent or worker the grant serves.
    struct Scope: Equatable, Sendable {
        let owner: String
        /// `head` or `worker`.
        let kind: String
        let ref: String
    }

    let grantID: String
    let scope: Scope
    /// `scope` or `agent_and_workers`.
    let coverage: String
    /// `once`, `hour`, `session` or `permanent`.
    let duration: String
    /// Present for every duration but `permanent`.
    let expiresAtMillis: Int64?
    /// Present once the grant has been used.
    let lastUsedMillis: Int64?

    var agentID: AgentID = .missing
    var localUse: SecretLocalGrant? = nil

    var id: String { grantID }
}

/// A flow's permission ends when its installed version is removed or upgraded.
/// The phone links to the flow rather than offering an agent-grant revoke.
struct SecretFlowGrantSummary: Equatable, Sendable, Identifiable {
    let grantID: String
    let flowID: String
    let version: Int64
    let installID: String
    let methods: [String]
    let lastUsedMillis: Int64?

    var id: String { grantID }
}

/// The reply bodies of the seven phone operations, decoded strictly.
///
/// Strict means a malformed reply is refused rather than half-read: a list with
/// one unreadable entry, or a result series of the wrong length, is an error the
/// caller can show, not a shorter list that looks complete. Optional flow-grant
/// rows are best-effort metadata: an unfamiliar row never hides the secret.
enum SecretReply {
    /// `{status: "stored" | "already_stored"}` from registration or a deposit.
    struct DepositStatus: Equatable, Sendable {
        let stored: Bool
        /// Present only on a fresh store: the row's new incarnation.
        let incarnation: String?
    }

    /// `secret.phone_keys_register {status}`: `stored` or `already_stored`,
    /// and never an incarnation, which only a deposit has.
    static func registrationAnswer(from data: Data) throws -> SecretRegistrationAnswer {
        let root = try object(data)
        guard let status = root["status"] as? String else {
            throw SecretReplyFault.missing("status")
        }
        guard let answer = SecretRegistrationAnswer(rawValue: status) else {
            throw SecretReplyFault.unexpectedStatus(status)
        }
        return answer
    }

    /// `secret.deposit` answers one status.
    static func depositStatus(from data: Data) throws -> DepositStatus {
        let root = try object(data)
        guard let status = root["status"] as? String else {
            throw SecretReplyFault.missing("status")
        }
        switch status {
        case "stored":
            // A fresh store names the incarnation; a reply without one is a
            // reply this build can't reconcile with what it sent.
            guard let incarnation = root["incarnation"] as? String,
                  incarnation.count == 32,
                  incarnation.utf8.allSatisfy(SecretRules.isLowercaseHex)
            else { throw SecretReplyFault.malformed("incarnation") }
            return DepositStatus(stored: true, incarnation: incarnation)
        case "already_stored":
            return DepositStatus(stored: false, incarnation: nil)
        case "approval_required":
            // `secret.delete {name}` answers with the statement to approve.
            throw SecretReplyFault.unexpectedStatus(status)
        default:
            throw SecretReplyFault.unexpectedStatus(status)
        }
    }

    /// `secret.delete {name}`: `{status: "approval_required", request_id,
    /// statement_b64url, expires_at_ms}` — the computer drew up the delete for
    /// the person to approve, and this is the statement to sign.
    struct DeleteRequest: Equatable, Sendable {
        let requestID: String
        /// The statement bytes, exactly as the computer wrote them.
        let statement: Data
        let expiresAtMillis: Int64
    }

    static func deleteRequest(from data: Data) throws -> DeleteRequest {
        let root = try object(data)
        guard root["status"] as? String == "approval_required" else {
            throw SecretReplyFault.unexpectedStatus(root["status"] as? String ?? "none")
        }
        guard let requestID = root["request_id"] as? String,
              CrockfordULID.isCanonical(requestID)
        else { throw SecretReplyFault.malformed("request_id") }
        guard let encoded = root["statement_b64url"] as? String,
              let statement = Base64URL.decode(encoded)
        else { throw SecretReplyFault.malformed("statement_b64url") }
        guard let expires = root["expires_at_ms"] as? Int64 else {
            throw SecretReplyFault.malformed("expires_at_ms")
        }
        return DeleteRequest(requestID: requestID, statement: statement, expiresAtMillis: expires)
    }

    /// `secret.deposit_keys {member_id, keys: [{state, key_id, pub}]}`.
    ///
    /// The vault returns no `next` key, so every entry is `current` today. A key
    /// in any other state is kept but not used: sealing to a key the computer is
    /// retiring would produce a deposit it might not open.
    struct DepositKeys: Equatable, Sendable {
        let memberID: String
        let keys: [DepositKey]

        /// The one current key, or nil when the computer offered none.
        var current: DepositKey? { keys.first { $0.state == "current" } }
    }

    struct DepositKey: Equatable, Sendable {
        /// `current`, or a state this build doesn't know.
        let state: String
        /// 16 lowercase hex characters, the key's own id.
        let keyID: String
        /// The 32-byte X25519 public key.
        let publicKey: Data
    }

    static func depositKeys(from data: Data) throws -> DepositKeys {
        let root = try object(data)
        guard let memberID = root["member_id"] as? String else {
            throw SecretReplyFault.missing("member_id")
        }
        try SecretRules.validateMemberID(memberID)
        guard let entries = root["keys"] as? [Any] else {
            throw SecretReplyFault.missing("keys")
        }
        let keys = try entries.enumerated().map { index, value -> DepositKey in
            guard let entry = value as? [String: Any],
                  let state = entry["state"] as? String,
                  let keyID = entry["key_id"] as? String,
                  let published = entry["pub"] as? String
            else { throw SecretReplyFault.malformed("keys[\(index)]") }
            guard Hex.data(keyID, length: 16) != nil else {
                throw SecretReplyFault.malformed("keys[\(index)].key_id")
            }
            guard let publicKey = Hex.data(published, length: 64) else {
                throw SecretReplyFault.malformed("keys[\(index)].pub")
            }
            return DepositKey(state: state, keyID: keyID, publicKey: publicKey)
        }
        return DepositKeys(memberID: memberID, keys: keys)
    }

    /// `secret.list {secrets: [{name, kind, incarnation, state, host?,
    /// path_prefix?, port?, location?, origin?, unusable_reason?, grants: [...],
    /// flow_grants?: [...]}]}`.
    ///
    /// A fleet vault (`mode: "fleet"`) adds `fleet_grants: [...]` to each
    /// entry; any other `mode` is refused (`SecretFleetListing.isFleet`).
    static func list(from data: Data) throws -> [SecretListEntry] {
        let root = try object(data)
        let fleet = try SecretFleetListing.isFleet(root)
        guard let entries = root["secrets"] as? [Any] else {
            throw SecretReplyFault.missing("secrets")
        }
        return try entries.enumerated().map { index, value in
            guard let entry = value as? [String: Any],
                  let name = entry["name"] as? String,
                  let kind = entry["kind"] as? String,
                  let incarnation = entry["incarnation"] as? String,
                  let state = entry["state"] as? String
            else { throw SecretReplyFault.malformed("secrets[\(index)]") }
            let scope: SecretListEntry.Scope
            if entry.keys.contains("rules") || entry.keys.contains("origins") {
                let scopeKeys: Set<String> = ["host", "path_prefix", "port", "location", "origin", "rules", "origins"]
                let fields = entry.filter { scopeKeys.contains($0.key) }
                scope = (try? SecretExtendedScope(emitted: fields, kind: kind)).map { .extended($0) } ?? .unreadable
            } else {
                switch kind {
                case "local_program":
                    let fields = entry.filter { ["program", "use", "targets"].contains($0.key) }
                    scope = (try? SecretLocalProgramScope(object: fields)).map { .localProgram($0) } ?? .unreadable
                case SecretModule.Kind.agentAPIKey.rawValue:
                    scope = (try? apiKeyScope(entry)) ?? .unreadable
                case SecretModule.Kind.siteLogin.rawValue:
                    if let origin = entry["origin"] as? String, !origin.utf8.contains(0x2A),
                       entry["host"] == nil || entry["host"] is NSNull,
                       entry["location"] == nil || entry["location"] is NSNull, entry["port"] == nil,
                       entry["path_prefix"] == nil || entry["path_prefix"] is NSNull {
                        scope = .siteLogin(origin: origin)
                    } else {
                        scope = .unreadable
                    }
                default:
                    scope = .unreadable
                }
            }
            // A missing, null or wrongly typed grants field is a reply this
            // build can't read, not an entry with no grants: reading it as
            // empty would tell the person no agent may use the secret and
            // leave nothing to revoke.
            guard let grantValues = entry["grants"] as? [Any] else {
                throw SecretReplyFault.malformed("secrets[\(index)].grants")
            }
            let grants = try grantValues.enumerated().map { grantIndex, grant -> SecretGrantSummary in
                guard let grant = grant as? [String: Any],
                      let grantID = grant["grant_id"] as? String,
                      let resolved = grant["scope"] as? [String: Any],
                      let owner = resolved["owner"] as? String,
                      let scopeKind = resolved["kind"] as? String,
                      let ref = resolved["ref"] as? String,
                      let coverage = grant["coverage"] as? String,
                      let duration = grant["duration"] as? String
                else {
                    throw SecretReplyFault.malformed("secrets[\(index)].grants[\(grantIndex)]")
                }
                let agentID: SecretGrantSummary.AgentID
                switch grant["agent_id"] {
                case nil: agentID = .missing
                case is NSNull: agentID = .unnamed
                case let id as String: agentID = .named(id)
                default:
                    throw SecretReplyFault.malformed("secrets[\(index)].grants[\(grantIndex)].agent_id")
                }
                return SecretGrantSummary(
                    grantID: grantID,
                    scope: .init(owner: owner, kind: scopeKind, ref: ref),
                    coverage: coverage,
                    duration: duration,
                    expiresAtMillis: (grant["expires_at_ms"] as? NSNumber)?.int64Value,
                    lastUsedMillis: (grant["last_use_ms"] as? NSNumber)?.int64Value,
                    agentID: agentID,
                    localUse: try grant["local_use"].map { try SecretLocalGrant(object: $0, duration: duration) })
            }
            if case let .localProgram(localScope) = scope {
                guard grants.allSatisfy({ grant in
                    guard let local = grant.localUse, local.program == "sudo", grant.coverage == "scope",
                          case let .sudo(user) = local.target else { return false }
                    return localScope.users.contains(user)
                }) else { throw SecretReplyFault.malformed("local_use") }
            }
            return SecretListEntry(
                name: name, kind: kind, incarnation: incarnation, state: state, scope: scope, grants: grants,
                flowGrants: (entry["flow_grants"] as? [Any] ?? []).compactMap(flowGrant),
                fleetGrants: fleet ? try SecretFleetGrant.list(entry["fleet_grants"], field: "secrets[\(index)].fleet_grants") : [],
                unusableReason: entry["unusable_reason"] as? String, sharing: SecretSharing(row: entry),
                vaultRow: try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]))
        }
    }

    /// The one exact rule of an API key, listed without `rules`. With a port it
    /// becomes the scope that several rules have, as in a deposit: the older
    /// shape has no place for a port.
    private static func apiKeyScope(_ entry: [String: Any]) throws(SecretReplyFault) -> SecretListEntry.Scope {
        guard let host = entry["host"] as? String, !host.utf8.contains(0x2A),
              // Only an IPv6 address has a colon. Anything else with one would
              // look like a host and its port.
              !host.utf8.contains(UInt8(ascii: ":")) || SecretHostGrammar.isAddress(host),
              let location = entry["location"] as? String,
              entry["origin"] == nil || entry["origin"] is NSNull,
              entry["path_prefix"] == nil || entry["path_prefix"] is NSNull || entry["path_prefix"] is String
        else { throw .malformed("host") }
        let pathPrefix = entry["path_prefix"] as? String
        guard let port = try SecretHostRule.emittedPort(entry) else {
            return .apiKey(host: host, pathPrefix: pathPrefix, location: location)
        }
        return .extended(.apiKey(rules: [SecretHostRule(host: host, pathPrefix: pathPrefix ?? "", port: port)], location: location))
    }

    private static func flowGrant(_ value: Any) -> SecretFlowGrantSummary? {
        guard let row = value as? [String: Any],
              let grantID = row["grant_id"] as? String, !grantID.isEmpty,
              row["duration"] as? String == "version",
              let flow = row["flow"] as? [String: Any],
              let flowID = flow["flow_id"] as? String, !flowID.isEmpty,
              let installID = flow["install_id"] as? String, !installID.isEmpty,
              let version = flowInteger(flow["version"]), version > 0
        else { return nil }
        let methods: [String]
        if let value = row["methods"] {
            guard let values = value as? [String], values.allSatisfy({ !$0.isEmpty }) else { return nil }
            methods = values
        } else {
            methods = []
        }
        let lastUsed: Int64?
        if let value = row["last_use_ms"] {
            guard let millis = flowInteger(value) else { return nil }
            lastUsed = millis
        } else {
            lastUsed = nil
        }
        return SecretFlowGrantSummary(
            grantID: grantID, flowID: flowID, version: version, installID: installID,
            methods: methods, lastUsedMillis: lastUsed)
    }

    private static func flowInteger(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
              number.int64Value >= 0, number.int64Value <= 9_007_199_254_740_991
        else { return nil }
        return number.int64Value
    }

    /// `secret.revoke_grant {outcome: "revoked" | "not_found"}`.
    ///
    /// `not_found` is not a failure: an expired or already revoked grant is one
    /// the person wanted gone, which is what they now have.
    static func revokeOutcome(from data: Data) throws -> Bool {
        let root = try object(data)
        switch root["outcome"] as? String {
        case "revoked": return true
        case "not_found": return false
        default: throw SecretReplyFault.malformed("outcome")
        }
    }

    /// `{results: [{request_id, outcome: "granted"} |
    /// {request_id, outcome: "refused", code}]}`, in the envelope's item order.
    static func results(from data: Data) throws -> [SecretItemResult] {
        let root = try object(data)
        guard let entries = root["results"] as? [Any] else {
            throw SecretReplyFault.missing("results")
        }
        return try entries.enumerated().map { index, value in
            guard let entry = value as? [String: Any],
                  let requestID = entry["request_id"] as? String,
                  let outcome = entry["outcome"] as? String
            else { throw SecretReplyFault.malformed("results[\(index)]") }
            switch outcome {
            case "granted":
                return SecretItemResult(requestID: requestID, outcome: .granted)
            case "refused":
                let code = entry["code"] as? String
                return SecretItemResult(
                    requestID: requestID,
                    outcome: .refused(code: code, refusal: code.map { SecretRefusal(code: $0) }))
            default:
                return SecretItemResult(
                    requestID: requestID, outcome: .unknownOutcome(outcome))
            }
        }
    }

    /// `secret.home {home, home_member_id, mode?}`: whether this computer is
    /// the one that keeps the account's agent secrets, and, when it names one,
    /// the member id of the computer that does. A vault that switched to fleet
    /// permissions adds `mode: "fleet"`.
    ///
    /// A home that never joined a federation answers `true` with a null id: it
    /// keeps secrets for itself alone, and `memberID(of:)` gives its own. A
    /// refused home query arrives as a refusal body (`SecretRefusal`), never
    /// here.
    static func home(from data: Data, allowNullMode: Bool = true) throws -> SecretHomeAnswer {
        let root = try object(data)
        guard let isHome = root["home"] as? Bool else {
            throw SecretReplyFault.missing("home")
        }
        // Null and absent are the same answer: a single computer has no id to
        // carry. Anything but a string where one is given is a reply this
        // build can't read, and guessing the home is how a page writes to the
        // wrong vault.
        let named: String?
        if let value = root["home_member_id"], !(value is NSNull) {
            guard let text = value as? String else {
                throw SecretReplyFault.malformed("home_member_id")
            }
            try SecretRules.validateMemberID(text)
            named = text
        } else {
            named = nil
        }
        // A mode this build doesn't know is kept as sent and treated as a
        // vault that still forwards, so the page places it by its home answer
        // as it always has. Null is the same as absent; anything but a string
        // is unreadable, as above.
        let mode: String?
        if let value = root["mode"], !allowNullMode || !(value is NSNull) {
            guard let text = value as? String else {
                throw SecretReplyFault.malformed("mode")
            }
            mode = text
        } else {
            mode = nil
        }
        return SecretHomeAnswer(isHome: isHome, namedMemberID: named, mode: mode)
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SecretReplyFault.notAnObject
        }
        return root
    }
}

/// One item's answer inside a `secret.approve` or signed `secret.delete` reply.
struct SecretItemResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case granted
        /// The vault refused this item alone; `code` is nil when its reply
        /// carried none, which no vault today does.
        case refused(code: String?, refusal: SecretRefusal?)
        /// An outcome this build doesn't know. The computer answered, so the
        /// item is settled; it is not retried.
        case unknownOutcome(String)
    }

    let requestID: String
    let outcome: Outcome

    var isGranted: Bool { outcome == .granted }
}

/// A reply the decoder refused. Carries the field, never its value.
enum SecretReplyFault: Error, Equatable, Sendable {
    case notAnObject
    case missing(String)
    case malformed(String)
    case unexpectedStatus(String)
}
