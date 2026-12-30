import Foundation

/// What `secret.list` adds once the computer's vault keeps permissions for the
/// whole fleet (`mode: "fleet"`): whether it has caught up with the other
/// computers, copies of permissions that serve on other computers, and what
/// other computers report that this vault can't check.
///
/// A vault still forwarding to one home sends no `mode` and none of this, and
/// its reply is read exactly as before. Any other `mode` is refused, so a
/// future listing is never half-read as one of these.
struct SecretFleetListing: Equatable, Sendable {
    /// False until the vault has received the fleet's records up to its
    /// switch. Until then the page shows no permission at all, because the
    /// rows it has may be missing some.
    let catchUpComplete: Bool
    /// The vault's copies of permissions that serve on other computers, one
    /// entry per computer, in the vault's order.
    let otherComputers: [SecretOtherComputer]
    /// Permissions that other computers say they allow and that this vault
    /// can't check. Never mixed with the ones above.
    let reported: [SecretReportedGrant]
    /// How many of those this version of the app can't read.
    let unreadReports: Int
    /// The vault can't read which revokes another computer hasn't confirmed yet, so a reported permission may be one of them without saying so.
    let hasUnknownRevokes: Bool

    init(catchUpComplete: Bool, otherComputers: [SecretOtherComputer], reported: [SecretReportedGrant] = [], unreadReports: Int = 0) {
        self.catchUpComplete = catchUpComplete
        self.otherComputers = otherComputers
        self.reported = reported
        self.unreadReports = unreadReports
        hasUnknownRevokes = false
    }

    /// Whether the reply comes from a fleet vault: false when it carries no
    /// `mode`, true for `"fleet"`. Every other value, null included, is
    /// reserved and refused.
    static func isFleet(_ root: [String: Any]) throws(SecretReplyFault) -> Bool {
        guard let value = root["mode"] else { return false }
        guard value as? String == "fleet" else { throw .malformed("mode") }
        return true
    }

    /// The fleet members of a `secret.list` reply whose `mode` is `"fleet"`.
    init(root: [String: Any]) throws(SecretReplyFault) {
        guard let catchUp = root["catch_up"] as? [String: Any],
              let complete = catchUp["complete"] as? Bool
        else { throw .malformed("catch_up") }
        catchUpComplete = complete
        var computers: [SecretOtherComputer] = []
        if let value = root["other_computers"] {
            guard let rows = value as? [Any] else { throw .malformed("other_computers") }
            for (index, row) in rows.enumerated() {
                computers.append(try SecretOtherComputer(object: row, field: "other_computers[\(index)]"))
            }
        }
        otherComputers = computers
        (reported, unreadReports) = SecretReportedGrant.list(root["shown_grants"])
        hasUnknownRevokes = root["shown_grants_incomplete"] as? Bool == true
    }
}

/// One other computer and the copies this vault keeps of the permissions that
/// serve there.
struct SecretOtherComputer: Equatable, Sendable {
    /// `fed-computer:` and 32 lowercase hex characters, naming the computer by
    /// its static key (`ComputerFingerprint.vaultMember(computerID:)`).
    let memberID: String
    let secrets: [SecretFleetCopies]

    init(memberID: String, secrets: [SecretFleetCopies]) {
        self.memberID = memberID
        self.secrets = secrets
    }

    init(object value: Any, field: String) throws(SecretReplyFault) {
        guard let row = value as? [String: Any],
              let memberID = row["computer"] as? String, SecretRules.isMemberID(memberID),
              let entries = row["secrets"] as? [Any]
        else { throw .malformed(field) }
        var secrets: [SecretFleetCopies] = []
        for (index, entry) in entries.enumerated() {
            secrets.append(try SecretFleetCopies(object: entry, field: "\(field).secrets[\(index)]"))
        }
        self.init(memberID: memberID, secrets: secrets)
    }
}

/// The copies kept for one secret name on one other computer.
struct SecretFleetCopies: Equatable, Sendable {
    let name: String
    /// True when that computer reported within the last few minutes how it
    /// holds this name: synced (`sync`) or its own (`local`). Without such a
    /// report the name there may not be the same key as this computer's.
    let hasFreshReport: Bool
    let grants: [SecretFleetGrant]

    init(name: String, hasFreshReport: Bool, grants: [SecretFleetGrant]) {
        self.name = name
        self.hasFreshReport = hasFreshReport
        self.grants = grants
    }

    init(object value: Any, field: String) throws(SecretReplyFault) {
        guard let row = value as? [String: Any], let name = row["name"] as? String else { throw .malformed(field) }
        let synced = row["sync"].map { !($0 is NSNull) } ?? false
        let local = row["local"] as? Bool == true
        self.init(name: name, hasFreshReport: synced || local,
                  grants: try SecretFleetGrant.list(row["fleet_grants"], field: "\(field).fleet_grants"))
    }
}

/// One permission as a fleet vault lists it, on this computer or as a copy of
/// one that serves on another.
struct SecretFleetGrant: Equatable, Sendable, Identifiable {
    enum Holder: Equatable, Sendable {
        /// A Fonso, or no named one when `agentID` is nil; `workers` when its
        /// workers may use the secret too.
        case agent(agentID: String?, workers: Bool)
        case flow(flowID: String, version: Int64, installID: String)
        /// A holder kind this build doesn't know.
        case other(String)
    }

    enum State: Equatable, Sendable {
        /// It serves (on another computer: that computer said so recently).
        case live
        /// It is accepted but waits before it serves.
        case held
        /// Its removal has started and hasn't finished.
        case removed
        /// Another computer hasn't confirmed it serves this copy.
        case unconfirmed
        /// A state this build doesn't know.
        case other(String)

        init(wire: String) {
            switch wire {
            case "live": self = .live
            case "held": self = .held
            case "removed": self = .removed
            case "unconfirmed": self = .unconfirmed
            default: self = .other(wire)
            }
        }
    }

    /// A record id (32 lowercase hex) for a signed permission, or a local id
    /// for a `once` or `session` one.
    let grantID: String
    let holder: Holder
    /// `once`, `session`, `hour`, `permanent`, `version`, or one this build
    /// doesn't know.
    let duration: String
    let expiresAtMillis: Int64?
    /// Only this computer's own permissions carry one, after their first use.
    let lastUsedMillis: Int64?
    /// An API key's flow permission may be limited to these HTTP methods.
    let methods: [String]
    let localUse: SecretLocalGrant?
    /// The signed record's SHA-256, telling apart two versions of one record.
    let recordDigest: String?
    let state: State
    /// Somebody has removed it on one of the person's devices, and the
    /// computer that has it hasn't confirmed that yet. `state` goes on saying
    /// what that computer reports.
    let isBeingRemoved: Bool

    var id: String { grantID + "/" + (recordDigest ?? "") }

    init(grantID: String, holder: Holder, duration: String, expiresAtMillis: Int64? = nil,
         lastUsedMillis: Int64? = nil, methods: [String] = [], localUse: SecretLocalGrant? = nil,
         recordDigest: String? = nil, state: State, isBeingRemoved: Bool = false) {
        self.grantID = grantID
        self.holder = holder
        self.duration = duration
        self.expiresAtMillis = expiresAtMillis
        self.lastUsedMillis = lastUsedMillis
        self.methods = methods
        self.localUse = localUse
        self.recordDigest = recordDigest
        self.state = state
        self.isBeingRemoved = isBeingRemoved
    }

    /// A `fleet_grants` array. A missing or unreadable one is refused rather
    /// than read as empty: an empty list would say nothing may use the secret,
    /// and leave nothing to revoke.
    static func list(_ value: Any?, field: String) throws(SecretReplyFault) -> [SecretFleetGrant] {
        guard let rows = value as? [Any] else { throw .malformed(field) }
        var grants: [SecretFleetGrant] = []
        for (index, row) in rows.enumerated() {
            grants.append(try SecretFleetGrant(object: row, field: "\(field)[\(index)]"))
        }
        return grants
    }

    init(object value: Any, field: String) throws(SecretReplyFault) {
        guard let row = value as? [String: Any],
              let grantID = row["grant_id"] as? String, !grantID.isEmpty,
              let holder = row["holder"] as? [String: Any], let kind = holder["kind"] as? String,
              let duration = row["duration"] as? String,
              let state = row["state"] as? String
        else { throw .malformed(field) }
        let who: Holder
        switch kind {
        case "agent":
            let agentID: String?
            switch holder["agent_id"] {
            case let id as String: agentID = id
            case is NSNull: agentID = nil
            default: throw .malformed("\(field).holder")
            }
            guard let workers = holder["workers"] as? Bool else { throw .malformed("\(field).holder") }
            who = .agent(agentID: agentID, workers: workers)
        case "flow":
            guard let flowID = holder["flow_id"] as? String, !flowID.isEmpty,
                  let installID = holder["install_id"] as? String, !installID.isEmpty,
                  let version = try? SecretStatementReader.integer(holder, "version"), version > 0
            else { throw .malformed("\(field).holder") }
            who = .flow(flowID: flowID, version: version, installID: installID)
        default:
            who = .other(kind)
        }
        var methods: [String] = []
        if let value = row["methods"] {
            guard let values = value as? [String], values.allSatisfy({ !$0.isEmpty }) else {
                throw .malformed("\(field).methods")
            }
            methods = values
        }
        var digest: String?
        if let value = row["record_digest"] {
            guard let text = value as? String, text.utf8.count == 64, text.utf8.allSatisfy(SecretRules.isLowercaseHex)
            else { throw .malformed("\(field).record_digest") }
            digest = text
        }
        self.init(
            grantID: grantID, holder: who, duration: duration,
            expiresAtMillis: try Self.optionalInteger(row, "expires_at_ms", field: field),
            lastUsedMillis: try Self.optionalInteger(row, "last_use_ms", field: field),
            methods: methods, localUse: try row["local_use"].map { value throws(SecretReplyFault) in
                try SecretLocalGrant(object: value, duration: duration)
            },
            recordDigest: digest, state: State(wire: state), isBeingRemoved: row["removing"] as? Bool == true)
    }

    private static func optionalInteger(
        _ row: [String: Any], _ key: String, field: String
    ) throws(SecretReplyFault) -> Int64? {
        guard row[key] != nil else { return nil }
        do { return try SecretStatementReader.integer(row, key) } catch { throw .malformed("\(field).\(key)") }
    }

    /// A flow's permission, in the shape today's flow rows draw. Nil for any
    /// other holder.
    var flowSummary: SecretFlowGrantSummary? {
        guard case let .flow(flowID, version, installID) = holder else { return nil }
        return SecretFlowGrantSummary(grantID: grantID, flowID: flowID, version: version, installID: installID,
                                      methods: methods, lastUsedMillis: lastUsedMillis)
    }

    /// A Fonso's permission, or one held by a kind this build doesn't know, in
    /// the shape today's grant rows draw, so its holder, face and duration read
    /// as they always have. Nil for a flow.
    var agentSummary: SecretGrantSummary? {
        let coverage: String
        let kind: String
        let agentID: SecretGrantSummary.AgentID
        switch holder {
        case .flow: return nil
        case let .agent(id, workers):
            coverage = workers ? "agent_and_workers" : "scope"
            kind = "head"
            agentID = id.map { .named($0) } ?? .unnamed
        case let .other(holderKind):
            // No agent id, and a scope kind today's words don't know, reads
            // "Something on the computer", as an unfamiliar grant always has.
            coverage = "scope"
            kind = holderKind
            agentID = .missing
        }
        return SecretGrantSummary(
            grantID: grantID, scope: .init(owner: "", kind: kind, ref: ""), coverage: coverage, duration: duration,
            expiresAtMillis: expiresAtMillis, lastUsedMillis: lastUsedMillis, agentID: agentID, localUse: localUse)
    }

    /// The page offers Revoke on every permission but a flow's, which ends
    /// with its installed version, and one already being removed.
    var offersRevoke: Bool { flowSummary == nil && state != .removed }
}
