import Foundation

enum AgentQuietChange: Equatable, Sendable {
    case set(AgentQuiet.Kind, untilMs: Int64?)
    case end(AgentQuiet.Kind)

    var kind: AgentQuiet.Kind {
        switch self {
        case .set(let kind, _), .end(let kind): kind
        }
    }

    var operation: FedOperation {
        switch self {
        case .set: .dndSet
        case .end: .dndClear
        }
    }

    func params(agentID: String) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["scope": ["kind": kind.scope, "agent_id": agentID]]
        if case .set(_, let untilMs?) = self { params["until_ms"] = untilMs }
        return params
    }

    func confirmed(by quiet: AgentQuiet) -> Bool {
        switch self {
        case .set(let kind, let untilMs): quiet[kind] == .person(untilMs)
        case .end(let kind): quiet[kind]?.canEnd != true
        }
    }
}

struct AgentQuietWriteReply: Decodable, Sendable {
    let ok: Bool
    let replacedUntilMs: Int64?
    let cleared: Bool?
    let held: Bool?
    let heldBy: [AgentQuietClaim]?

    private enum CodingKeys: String, CodingKey {
        case ok, cleared, held
        case replacedUntilMs = "replaced_until_ms"
        case heldBy = "held_by"
    }

    static func decode(_ body: Data, for change: AgentQuietChange) throws -> Self {
        let reply = try JSONDecoder().decode(Self.self, from: body)
        guard reply.ok, change.kind != .sleep || (reply.held != nil && reply.heldBy != nil) else {
            throw AgentQuietWriteProblem.unconfirmed
        }
        return reply
    }
}

enum AgentQuietWriteProblem: Error, Equatable {
    case unconfirmed, noHolder
    /// The agent's computer hasn't confirmed that this phone runs the genuine
    /// Alfonso app, so it takes no change from it.
    case appNotConfirmed(computer: String?)
}

enum AgentQuietConfirmation: Sendable {
    case reply(AgentQuietChange, AgentQuietWriteReply)
    case fleet([AgentQuietLayer])

    func layers(updating previous: [AgentQuietLayer]) -> [AgentQuietLayer] {
        switch self {
        case .fleet(let layers):
            return layers
        case .reply(let change, let reply):
            if change.kind == .sleep {
                let other = previous.filter { $0.layer != "move_hold" }
                guard let claims = reply.heldBy, !claims.isEmpty else { return other }
                let ends = claims.compactMap(\.untilMs)
                return other + [.init(layer: "move_hold", untilMs: ends.count == claims.count ? ends.max() : nil,
                                      heldBy: claims)]
            }
            let other = previous.filter { $0.layer != "user_agent" }
            if case .set(_, let untilMs) = change {
                return other + [.init(layer: "user_agent", untilMs: untilMs, heldBy: nil)]
            }
            return other
        }
    }
}

extension ManagementClient {
    func changeAgentQuiet(_ change: AgentQuietChange, agentID: String) async throws -> AgentQuietConfirmation {
        do {
            let reply = try await callTracked(method: change.operation.rawValue, params: change.params(agentID: agentID))
            return .reply(change, try AgentQuietWriteReply.decode(reply.body, for: change))
        } catch {
            let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
            if cause.managementCode != nil || cause.provedNotSent || cause.isCancellation { throw cause }
            // A lost reply can still mean the change landed. Read this agent
            // from the same computer rather than sending the mutation again.
            let body = try await call(method: FedOperation.fleetStatus.rawValue, params: [:])
            let reply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: body)
            guard let row = reply.agents?.first(where: { $0.agentId == agentID }) else {
                throw AgentQuietWriteProblem.unconfirmed
            }
            let layers = row.quietLayers ?? []
            guard change.confirmed(by: AgentQuiet(layers)) else { throw AgentQuietWriteProblem.unconfirmed }
            return .fleet(layers)
        }
    }
}
