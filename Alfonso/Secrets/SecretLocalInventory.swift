import Foundation

/// Sudo deposit scopes retain the entered target order for authenticated data.
struct SecretLocalProgramScope: Equatable, Sendable {
    let users: [String]

    init(users: [String]) throws(SecretReplyFault) {
        guard (1...16).contains(users.count), Set(users).count == users.count else { throw .malformed("targets") }
        for user in users {
            _ = try SecretLocalUse.Target(object: ["user": user], program: "sudo", use: "sudo_password")
        }
        self.users = users
    }

    init(object: [String: Any]) throws(SecretReplyFault) {
        try SecretStatementReader.requireKeys(object, ["program", "use", "targets"], field: "scope")
        guard object["program"] as? String == "sudo", object["use"] as? String == "sudo_password",
              let targets = object["targets"] as? [[String: Any]]
        else { throw .malformed("scope") }
        let users = try targets.map { target throws(SecretReplyFault) -> String in
            guard case let .sudo(user) = try SecretLocalUse.Target(object: target, program: "sudo", use: "sudo_password")
            else { throw SecretReplyFault.malformed("targets") }
            return user
        }
        try self.init(users: users)
    }

    var params: [String: any Sendable] {
        ["program": "sudo", "use": "sudo_password", "targets": users.map { ["user": $0] }]
    }

    var aadFields: [Data] { (["sudo", "sudo_password", String(users.count)] + users).map { Data($0.utf8) } }
    var useLines: [String] { users.map { "For sudo as \($0)" } }

    static let root = try! Self(users: ["root"])
}

/// Listing grants deliberately omit the command and agent claims.
struct SecretLocalGrant: Equatable, Sendable {
    let program: String
    let use: String
    let target: SecretLocalUse.Target

    init(object value: Any, duration: String) throws(SecretReplyFault) {
        guard let object = value as? [String: Any], let program = object["program"] as? String,
              let use = object["use"] as? String else { throw .malformed("local_use") }
        try SecretStatementReader.requireKeys(object, ["program", "use", "target"], field: "local_use")
        target = try .init(object: object["target"], program: program, use: use)
        guard program == "sudo" ? duration == "once" : ["once", "hour", "session"].contains(duration)
        else { throw .malformed("duration") }
        self.program = program
        self.use = use
    }

    var line: String { program == "sudo" ? "Run sudo as \(target.display)" : "Log in to \(target.display) with ssh" }
}

/// Enrolled signing keys are separate from stored secrets, and appear only when listed by the vault.
struct SecretSSHKeySummary: Equatable, Sendable, Identifiable {
    let credentialID: String
    let incarnation: String
    let fingerprint: String
    let grants: [SecretGrantSummary]
    /// A fleet vault's permissions on this key (`SecretListEntry.fleetGrants`).
    var fleetGrants: [SecretFleetGrant] = []
    var id: String { credentialID }
}

/// A password for a program of another computer, such as `sudo`. It works only there. This computer's vault lists it and can't use
/// it. A vault that provides `SecretModule.deleteElsewhere` can delete it (`SecretPasswordElsewhere`).
struct SecretProgramElsewhere: Equatable, Sendable {
    /// `fed-computer:` and 32 lowercase hex characters. It can name a computer that isn't paired any more.
    let memberID: String
    let name: String
    /// Nil for a program that this build doesn't know.
    let scope: SecretLocalProgramScope?
    /// The synced versions of the password, in the ascending order of their ids. Nil when the vault sent none, or when one of them
    /// can't be read: a deletion names all of them or isn't offered.
    var items: [SecretDeleteStatement.Item]? = nil

    /// `programs_elsewhere` of a `secret.list` reply. An entry that can't be read is left out instead of refusing the whole list, so
    /// that this computer's own secrets still show.
    static func list(_ value: Any?) -> [Self] {
        (value as? [[String: Any]] ?? []).flatMap { computer -> [Self] in
            guard let memberID = computer["computer"] as? String, SecretRules.isMemberID(memberID),
                  let secrets = computer["secrets"] as? [[String: Any]] else { return [] }
            return secrets.compactMap { secret in
                guard let name = secret["name"] as? String else { return nil }
                let fields = secret.filter { ["program", "use", "targets"].contains($0.key) }
                return Self(memberID: memberID, name: name, scope: try? SecretLocalProgramScope(object: fields),
                            items: items((secret["sync"] as? [String: Any])?["items"]))
            }
        }
    }

    private static func items(_ value: Any?) -> [SecretDeleteStatement.Item]? {
        guard let items = try? SecretDeleteStatement.Item.list(value), items.count <= SecretModule.maximumDeleteItems else { return nil }
        return items.sorted { $0.itemID < $1.itemID }
    }
}

/// A password of another computer with the versions that a deletion names. Those versions are deleted and any newer one stays.
struct SecretPasswordElsewhere: Equatable, Sendable {
    let memberID: String
    let name: String
    /// Never empty, in the ascending order of their ids.
    let items: [SecretDeleteStatement.Item]

    init(memberID: String, name: String, items: [SecretDeleteStatement.Item]) {
        self.memberID = memberID
        self.name = name
        self.items = items
    }

    /// Nil for a password whose versions couldn't be read.
    init?(_ program: SecretProgramElsewhere) {
        guard let items = program.items else { return nil }
        self.init(memberID: program.memberID, name: program.name, items: items)
    }
}

struct SecretInventory: Equatable, Sendable {
    let secrets: [SecretListEntry]
    let sshKeys: [SecretSSHKeySummary]
    var unreadableSSHKeyCount: Int = 0
    /// What a fleet vault adds; nil for a vault that still forwards to one home.
    var fleet: SecretFleetListing? = nil
    /// Whether the vault would save a key for a port or an IP address now
    /// (`rule_ports`). It leaves the member out when it's too old for one, and
    /// when Approvals on its computer is.
    var takesRulePorts = false
    var programsElsewhere: [SecretProgramElsewhere] = []
}

extension SecretReply {
    static func inventory(from data: Data) throws -> SecretInventory {
        let secrets = try list(from: data)
        let root = try SecretStatementReader.object(data)
        let fleet = try SecretFleetListing.isFleet(root) ? SecretFleetListing(root: root) : nil
        let takesRulePorts = root["rule_ports"] as? Bool == true
        let programs = SecretProgramElsewhere.list(root["programs_elsewhere"])
        guard let value = root["ssh_keys"] else {
            return .init(secrets: secrets, sshKeys: [], fleet: fleet, takesRulePorts: takesRulePorts, programsElsewhere: programs)
        }
        guard let rows = value as? [Any] else { throw SecretReplyFault.malformed("ssh_keys") }
        var unreadable = 0
        // A fleet vault lists each key's permissions under `fleet_grants`.
        let members = Set(["credential_id", "incarnation", "fingerprint", "grants"])
            .union(fleet == nil ? [] : ["fleet_grants"])
        let keys = rows.compactMap { value -> SecretSSHKeySummary? in
            do {
                guard let row = value as? [String: Any] else { throw SecretReplyFault.malformed("ssh_keys") }
                try SecretStatementReader.requireKeys(row, members, field: "ssh_keys")
                guard let id = row["credential_id"] as? String, SecretLocalUse.isCredentialID(id),
                      let incarnation = row["incarnation"] as? String, incarnation.utf8.count == 32,
                      incarnation.utf8.allSatisfy(SecretRules.isLowercaseHex),
                      let fingerprint = row["fingerprint"] as? String, SecretLocalUse.Key.isFingerprint(fingerprint),
                      let grants = row["grants"] as? [[String: Any]]
                else { throw SecretReplyFault.malformed("ssh_keys") }
                return .init(credentialID: id, incarnation: incarnation, fingerprint: fingerprint,
                             grants: try grants.map { grant in
                    guard let id = grant["grant_id"] as? String, CrockfordULID.isCanonical(id),
                          let scope = grant["scope"] as? [String: Any],
                          let owner = scope["owner"] as? String, let kind = scope["kind"] as? String,
                          let ref = scope["ref"] as? String, let coverage = grant["coverage"] as? String, coverage == "scope",
                          let duration = grant["duration"] as? String, let local = grant["local_use"]
                    else { throw SecretReplyFault.malformed("grants") }
                    let agentID: SecretGrantSummary.AgentID
                    switch grant["agent_id"] {
                    case nil: agentID = .missing
                    case is NSNull: agentID = .unnamed
                    case let id as String: agentID = .named(id)
                    default: throw SecretReplyFault.malformed("agent_id")
                    }
                    let localUse = try SecretLocalGrant(object: local, duration: duration)
                    guard localUse.program == "ssh" else { throw SecretReplyFault.malformed("local_use") }
                    return SecretGrantSummary(
                        grantID: id, scope: .init(owner: owner, kind: kind, ref: ref), coverage: coverage,
                        duration: duration, expiresAtMillis: try SecretStatementReader.integer(grant, "expires_at_ms"),
                        lastUsedMillis: (grant["last_use_ms"] as? NSNumber)?.int64Value,
                        agentID: agentID, localUse: localUse)
                }, fleetGrants: fleet == nil ? [] : try SecretFleetGrant.list(row["fleet_grants"], field: "ssh_keys"))
            } catch {
                unreadable += 1
                return nil
            }
        }
        return .init(secrets: secrets, sshKeys: keys, unreadableSSHKeyCount: unreadable, fleet: fleet,
                     takesRulePorts: takesRulePorts, programsElsewhere: programs)
    }
}
