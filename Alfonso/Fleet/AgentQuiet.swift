import Foundation

// Keep names on the wire as strings: a newer producer can add a layer or claim
// without making this agent's row unreadable.
struct AgentQuietClaim: Codable, Equatable, Sendable {
    let claim: String
    let untilMs: Int64?

    private enum CodingKeys: String, CodingKey {
        case claim
        case untilMs = "until_ms"
    }
}

struct AgentQuietLayer: Codable, Equatable, Sendable {
    let layer: String
    let untilMs: Int64?
    let heldBy: [AgentQuietClaim]?

    private enum CodingKeys: String, CodingKey {
        case layer
        case untilMs = "until_ms"
        case heldBy = "held_by"
    }

    init(layer: String, untilMs: Int64?, heldBy: [AgentQuietClaim]?) {
        self.layer = layer
        self.untilMs = untilMs
        self.heldBy = heldBy
    }

    init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        layer = (try? fields?.decode(String.self, forKey: .layer)) ?? ""
        untilMs = try? fields?.decodeIfPresent(Int64.self, forKey: .untilMs)
        heldBy = try? fields?.decodeIfPresent([AgentQuietClaim].self, forKey: .heldBy)
    }
}

struct AgentQuiet: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case doNotDisturb, sleep

        var title: String { self == .sleep ? "Sleep" : "Do not disturb" }
        var scope: String { self == .sleep ? "agent_move" : "agent" }
    }

    enum State: Equatable, Sendable {
        case person(Int64?)
        case agentSelf(Int64)
        case fleet(Int64?)
        case restart

        var canEnd: Bool {
            switch self {
            case .person, .restart: true
            case .agentSelf, .fleet: false
            }
        }
    }

    let doNotDisturb: State?
    let sleep: State?

    init(_ layers: [AgentQuietLayer]) {
        let claims = layers.filter { $0.layer == "move_hold" }.flatMap { $0.heldBy ?? [] }
        if let person = claims.first(where: { $0.claim == "person" }) {
            sleep = .person(person.untilMs)
        } else if claims.contains(where: { $0.claim == "restart" }) {
            sleep = .restart
        } else {
            sleep = nil
        }
        if let person = layers.first(where: { $0.layer == "user_agent" }) {
            doNotDisturb = .person(person.untilMs)
        } else if let end = layers.first(where: { $0.layer == "agent_self" })?.untilMs {
            doNotDisturb = .agentSelf(end)
        } else if let fleet = layers.first(where: { $0.layer == "user_fleet" }) {
            doNotDisturb = .fleet(fleet.untilMs)
        } else {
            doNotDisturb = nil
        }
    }

    subscript(kind: Kind) -> State? { kind == .sleep ? sleep : doNotDisturb }
}

extension AgentFleetRow {
    var quiet: AgentQuiet { AgentQuiet(quietLayers) }
}
