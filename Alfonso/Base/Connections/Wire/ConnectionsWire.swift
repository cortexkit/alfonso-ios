import Foundation

package enum ConnectionsWire {
    package static let moduleID = "plexus"
    package static let operationNames: Set<String> = [
        FedOperation.connectionsOverview.rawValue,
        FedOperation.connectionsWatch.rawValue,
        FedOperation.policiesList.rawValue,
        FedOperation.auditList.rawValue,
        FedOperation.policiesSet.rawValue,
        FedOperation.rulesPrepare.rawValue,
        FedOperation.rulesAdd.rawValue,
        FedOperation.connectionsTools.rawValue,
        FedOperation.connectionsToolsApprove.rawValue,
        FedOperation.connectionsAskForAccessSet.rawValue,
    ]
    package static let moduleOverrides = Dictionary(uniqueKeysWithValues: operationNames.map { ($0, moduleID) })

    /// Resolve against the current pairing list each time. Connection IDs can
    /// collide across computers, so an unavailable key must never use another client.
    package static func client(
        forComputerKey key: String, among paired: [(id: String, client: any ManagementClient)]
    ) -> (any ManagementClient)? {
        paired.first { $0.id == key }?.client
    }

    package enum PolicyEffect: String, Sendable {
        case askFirst = "ask_first"
        case allow, block
    }

    package enum RuleEffect: String, Sendable { case allow, deny }
    package enum TargetKind: String, Sendable {
        case email
        case webHost = "web.host"
    }
    package enum TargetScope: String, Sendable { case exact, domain }

    package struct Target: Equatable, Sendable {
        package let kind: TargetKind
        package let scope: TargetScope
        package let value: String

        // A stored value proves a lost write only if it matches the sent bytes.
        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.kind == rhs.kind && lhs.scope == rhs.scope && lhs.value.utf8.elementsEqual(rhs.value.utf8)
        }

        package init(kind: TargetKind, scope: TargetScope, value: String) {
            self.kind = kind
            self.scope = scope
            self.value = value
        }
    }

    package enum AuditLimit: UInt64, Sendable { case recent = 5, full = 50 }
    package enum AddHolder: Equatable, Sendable { case agent(String), anyLocal }
    package enum InvalidRequest: Error, Equatable { case blankConnection, blankAction, blankAgent, wildcardTarget, tools }

    package struct RuleAdd: Equatable, Sendable {
        package let connectionID: String
        package let action: String
        package let holder: AddHolder
        package let target: Target?
        package let effect: RuleEffect

        package init(connectionID: String, action: String, holder: AddHolder, target: Target?, effect: RuleEffect) throws {
            try check(connectionID: connectionID, action: action)
            if case .agent(let id) = holder, id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw InvalidRequest.blankAgent
            }
            if action == "*", target != nil { throw InvalidRequest.wildcardTarget }
            self.connectionID = connectionID
            self.action = action
            self.holder = holder
            self.effect = effect
            if let target {
                let value = target.value.trimmingCharacters(in: .whitespacesAndNewlines)
                self.target = value.isEmpty ? nil : Target(kind: target.kind, scope: target.scope, value: value)
            } else {
                self.target = nil
            }
        }
    }

    package enum Request: Sendable {
        case overview
        case policies(connectionID: String)
        case audit(connectionID: String, limit: AuditLimit, cursor: UInt64?)
        case setPolicy(connectionID: String, action: String, effect: PolicyEffect)
        case prepareRule(RuleAdd)
        case addRule(RuleAdd)
        case addSharedRule(RuleAdd, container: String)
        case tools(connectionID: String)
        case approveTools(connectionID: String, tools: [WaitingTool])
        case setAskForAccess(connectionID: String, on: Bool)

        package var method: String {
            switch self {
            case .overview: FedOperation.connectionsOverview.rawValue
            case .policies: FedOperation.policiesList.rawValue
            case .audit: FedOperation.auditList.rawValue
            case .setPolicy: FedOperation.policiesSet.rawValue
            case .prepareRule: FedOperation.rulesPrepare.rawValue
            case .addRule, .addSharedRule: FedOperation.rulesAdd.rawValue
            case .tools: FedOperation.connectionsTools.rawValue
            case .approveTools: FedOperation.connectionsToolsApprove.rawValue
            case .setAskForAccess: FedOperation.connectionsAskForAccessSet.rawValue
            }
        }

        package func checkedParams() throws -> [String: any Sendable] {
            switch self {
            case .overview:
                return [:]
            case .policies(let id), .tools(let id):
                try check(connectionID: id)
                return ["connection_id": id]
            case .audit(let id, let limit, let cursor):
                try check(connectionID: id)
                var params: [String: any Sendable] = ["connection_id": id, "limit": limit.rawValue]
                if let cursor { params["cursor"] = cursor }
                return params
            case .setPolicy(let id, let action, let effect):
                try check(connectionID: id, action: action)
                return ["connection_id": id, "action": action, "effect": effect.rawValue]
            case .prepareRule(let rule), .addRule(let rule), .addSharedRule(let rule, _):
                let holder: [String: String] = switch rule.holder {
                case .agent(let id): ["kind": "agent", "agent_id": id]
                case .anyLocal: ["kind": "any_local"]
                }
                var params: [String: any Sendable] = ["connection_id": rule.connectionID, "action": rule.action,
                                                      "effect": rule.effect.rawValue, "holder": holder]
                if let target = rule.target {
                    params["target"] = ["kind": target.kind.rawValue, "scope": target.scope.rawValue, "value": target.value]
                }
                if case .addSharedRule(_, let container) = self { params["container_b64url"] = container }
                return params
            case .approveTools(let id, let tools):
                try check(connectionID: id)
                guard (1...WaitingTool.mostAtOnce).contains(tools.count),
                      Set(tools.map { Data($0.name.utf8) }).count == tools.count else { throw InvalidRequest.tools }
                return ["connection_id": id, "tools": tools.map { ["name": $0.name, "revision": $0.revision] }]
            case .setAskForAccess(let id, let on):
                try check(connectionID: id)
                return ["connection_id": id, "on": on]
            }
        }
    }

    private static func check(connectionID: String, action: String? = nil) throws {
        guard !connectionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InvalidRequest.blankConnection
        }
        if let action, action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw InvalidRequest.blankAction
        }
    }
}
