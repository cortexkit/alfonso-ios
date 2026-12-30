import UIKit

/// A saved permission's holder, looked up in this phone's own agent list.
struct SecretUseAgent: Equatable {
    enum Identity: Equatable {
        case known(name: String)
        case unknown(id: String)
        case unnamed
        case workerWithoutAgent
    }

    let identity: Identity
    let isWorker: Bool
    let creature: UIImage?
    let tint: CreatureTint

    static func == (lhs: SecretUseAgent, rhs: SecretUseAgent) -> Bool {
        lhs.identity == rhs.identity && lhs.isWorker == rhs.isWorker
            && lhs.creature === rhs.creature && lhs.tint == rhs.tint
    }

    var title: String {
        switch identity {
        case let .known(name): isWorker ? String(localized: .Elicitations.workerOf(name: name)) : name
        case let .unknown(id): isWorker ? String(localized: .Elicitations.workerOf(name: nil)) : id
        case .unnamed: String(localized: .Elicitations.noFonsoNamed)
        case .workerWithoutAgent: String(localized: .Elicitations.askerWorker)
        }
    }

    var note: String? {
        if case .unknown = identity { return String(localized: .Elicitations.askerNotYours) }
        return nil
    }

    var asker: AskAsker { AskAsker(title: title, creature: creature, tint: tint) }

    /// Only the permission's agent ID identifies its holder. An execution scope can name a single run instead.
    static func resolve(agentID: String?, isWorker: Bool = false, lookup: (String) -> AgentCreatureDirectory.Entry?) -> Self {
        guard let agentID else { return .init(identity: .unnamed, isWorker: isWorker, creature: nil, tint: .neutral) }
        guard let entry = lookup(agentID) else {
            return .init(identity: .unknown(id: agentID), isWorker: isWorker, creature: nil, tint: .neutral)
        }
        return .init(identity: .known(name: entry.name), isWorker: isWorker, creature: entry.creature, tint: entry.tint)
    }
}
