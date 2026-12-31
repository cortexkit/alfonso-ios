import Foundation
import SubcFed

struct ConfigurationClient: Sendable {
    enum Subject: Sendable {
        case alfonso(String)
        case persona(String)

        var params: [String: any Sendable] {
            switch self {
            case .alfonso(let id): ["agentId": id]
            case .persona(let id): ["personaId": id]
            }
        }
    }

    let management: any ManagementClient

    func configuration(_ subject: Subject) async throws -> ConfigurationWire.Snapshot {
        try await read(FedOperation.agentConfiguration.rawValue, subject.params)
    }

    func watch(_ agentID: String) async throws -> any ManagementWatch {
        try await management.watch(method: FedOperation.agentConfigurationWatch.rawValue, params: ["agentId": agentID])
    }

    struct Configure: Equatable, Sendable {
        let revision: Int
        let changes: [ConfigurationWire.ItemKey: ConfigurationWire.Change]
        let requestKey: String
        let skillInventoryRevision: String?

        init(revision: Int, changes: [ConfigurationWire.ItemKey: ConfigurationWire.Change], requestKey: String,
             skillInventoryRevision: String? = nil) {
            self.revision = revision
            self.changes = changes
            self.requestKey = requestKey
            self.skillInventoryRevision = skillInventoryRevision
        }

        var includesSkills: Bool { changes.keys.contains { $0.kind == .skill } }

        func params(agentID: String) -> [String: any Sendable] {
            let ordered = changes.keys.sorted {
                if $0.kind == .skill, $1.kind == .skill { return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }
                return ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id)
            }
            var params: [String: any Sendable] = ["agentId": agentID, "expectedRevision": revision, "requestKey": requestKey,
                                                  "changes": ordered.compactMap { changes[$0]?.params(for: $0) }]
            if includesSkills, let skillInventoryRevision { params["skillInventoryRevision"] = skillInventoryRevision }
            return params
        }
    }

    func configure(_ edit: Configure, agentID: String) async throws -> ConfigurationWire.Revision {
        try await write(FedOperation.agentConfigure.rawValue, edit.params(agentID: agentID))
    }

    func workerRoles(_ agentID: String) async throws -> [ConfigurationWire.WorkerRoles.Entry] {
        let roles: ConfigurationWire.WorkerRoles = try await read(FedOperation.workerRoles.rawValue, ["agent_id": agentID])
        return roles.contracts
    }

    func projectPack(_ id: String) async throws -> ConfigurationWire.ProjectPack {
        try await read(FedOperation.projectGetPack.rawValue, ["project_id": id])
    }

    func contextPack(_ reference: ConfigurationModel.ChatReference) async throws -> ConfigurationWire.ContextPack {
        try await read(FedOperation.sessionDataRead.rawValue, ["section": "meta", "session": MagicContextReads.sessionParams(
            runner: reference.runner, harness: reference.harness, session: reference.session)])
    }

    func plugins(_ agentID: String) async throws -> ConfigurationWire.Plugins {
        try await read(FedOperation.pluginAccessList.rawValue, ["agent_id": agentID])
    }

    /// What has to be signed so that this plugin counts on all of the person's computers, as it came. Only SignedKit reads it.
    func preparePlugin(_ package: String, agentID: String) async throws -> Data {
        try await management.call(method: FedOperation.pluginAccessPrepare.rawValue, params: ["agent_id": agentID, "package": package])
    }

    /// `container` is the signed permission. Without one the plugin is turned on for this computer alone. The transport asks
    /// `dispatchAllowed` right before it writes.
    func grantPlugin(_ package: String, container: String? = nil, agentID: String,
                     dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> ConfigurationWire.Access {
        var params: [String: any Sendable] = ["agent_id": agentID, "package": package]
        if let container { params["container_b64url"] = container }
        return try await write(FedOperation.pluginAccessGrant.rawValue, params, dispatchAllowed: dispatchAllowed)
    }

    /// Removes every current grant the plugin list's `permission_id` names, through the same tracked
    /// Approvals sender the Permissions page uses. Sent once per Save; an unclear answer is read back by its
    /// effect, never sent again. Without `everywhere` a permission that counts on several computers ends on this one alone.
    func revokePlugin(permissionID: String, everywhere: PermissionEverywhere? = nil) async -> PermissionRevokeAttempt {
        await management.sendPermissionRevoke(module: ConfigurationWire.pluginModule, id: permissionID, everywhere: everywhere)
    }

    enum PluginReach {
        case everywhere(PermissionEverywhere)
        /// Approvals lists the permission, but this computer can't remove it from the others.
        case onlyHere
        /// The list doesn't show exactly one such permission with a record that can be read.
        case unclear
    }

    /// What `permissions.revoke` needs to end a plugin on all of the person's computers. The plugin list only says that its permission
    /// counts on several of them; the signed record's names stand in Approvals' list.
    func pluginReach(permissionID: String) async throws -> PluginReach {
        let rows = try await management.pluginPermissions()?.permissions.filter { $0.allows && ConfigurationWire.Plugin.sameID($0.id, permissionID) } ?? []
        guard rows.count == 1, let everywhere = rows[0].everywhere else { return .unclear }
        return rows[0].revokesEverywhere ? .everywhere(everywhere) : .onlyHere
    }

    func abilities(_ agentID: String) async throws -> [ConfigurationWire.Ability] {
        try await abilityList(agentID).abilities
    }

    func abilityList(_ agentID: String) async throws -> ConfigurationWire.Abilities {
        try await read(FedOperation.abilityAccessList.rawValue, ["agent_id": agentID])
    }

    /// Cerebellum doesn't admit `ability_access.get` from a phone. The list row carries the same state and withdrawal.
    func ability(_ id: String, agentID: String) async throws -> ConfigurationWire.Ability? {
        try await abilities(agentID).first { $0.ability == id }
    }

    func choices(_ id: String, agentID: String) async throws -> ConfigurationWire.Choices {
        try await read(FedOperation.abilityAccessChoices.rawValue, ["agent_id": agentID, "ability": id])
    }

    enum AbilityChange: Equatable, Sendable {
        case turnOff
        case turnOn(reachDigest: String, picks: [String: [String]], changes: Bool? = nil, needsCheck: Bool = true)

        var on: Bool {
            if case .turnOn = self { return true }
            return false
        }

        var changes: Bool? {
            if case let .turnOn(_, _, changes, _) = self { return changes }
            return nil
        }

        var needsCheck: Bool {
            if case let .turnOn(_, _, _, needsCheck) = self { return needsCheck }
            return false
        }
    }

    struct AbilityGrant: Sendable {
        let id: String
        let reachDigest: String
        let picks: [String: [String]]
        let changes: Bool?
        let change: AbilityChange

        var params: [String: any Sendable] {
            var params: [String: any Sendable] = ["ability": id, "reach_digest": reachDigest, "picks": picks]
            if let changes { params["changes"] = changes }
            return params
        }

        init?(id: String, change: AbilityChange?, listedChanges: Bool?) {
            guard let change, case let .turnOn(digest, picks, requestedChanges, _) = change else { return nil }
            self.id = id
            reachDigest = digest
            self.picks = picks
            changes = listedChanges.map { requestedChanges ?? $0 }
            self.change = change
        }
    }

    /// Turns on every ability in one request, or none of them. Returning means all of them were granted.
    func grantAbilities(_ grants: [AbilityGrant], agentID: String) async throws -> [ConfigurationWire.Access] {
        let reply = try await management.callTracked(method: FedOperation.abilityAccessGrant.rawValue,
                                                     params: ["agent_id": agentID, "items": grants.map(\.params)])
        return try Self.reading(reply) { try ConfigurationWire.AbilityGrantBatch.confirm($0, granted: grants) }
    }

    func grantAbility(_ grant: AbilityGrant, agentID: String) async throws -> ConfigurationWire.Access {
        var params = grant.params
        params["agent_id"] = agentID
        let reply = try await management.callTracked(method: FedOperation.abilityAccessGrant.rawValue, params: params)
        return try Self.reading(reply) { body in
            let access: ConfigurationWire.Access = try Self.decode(body)
            if grant.changes != nil && access.changes == nil { throw ConfigurationWire.AbilityGrantBatch.MalformedReply() }
            return access
        }
    }

    func revokeAbility(_ id: String, agentID: String) async throws -> ConfigurationWire.AbilityRevocation {
        try await write(FedOperation.abilityAccessRevoke.rawValue, ["agent_id": agentID, "ability": id])
    }

    private func read<Value: Decodable>(_ method: String, _ params: [String: any Sendable]) async throws -> Value {
        let body = try await management.call(method: method, params: params)
        return try Self.decode(body)
    }

    private func write<Value: Decodable>(_ method: String, _ params: [String: any Sendable],
                                         dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Value {
        let reply = if let dispatchAllowed {
            try await management.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
        } else {
            try await management.callTracked(method: method, params: params)
        }
        return try Self.reading(reply) { try Self.decode($0) }
    }

    private static func reading<Value>(_ reply: ManagementTrackedReply, _ decode: (Data) throws -> Value) throws -> Value {
        do {
            return try decode(reply.body)
        } catch {
            // A malformed success body doesn't prove the write didn't happen.
            throw ManagementTrackedCallError(effect: reply.effect, underlying: error)
        }
    }

    static func decode<Value: Decodable>(_ body: Data) throws -> Value {
        try JSONDecoder().decode(Value.self, from: body)
    }
}
