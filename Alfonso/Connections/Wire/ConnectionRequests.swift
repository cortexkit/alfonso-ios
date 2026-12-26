import Foundation

extension ConnectionsWire {
    static func read<Reply: Decodable & Sendable>(
        _ request: Request, on client: any ManagementClient
    ) async -> ConnectionRead<Reply> {
        guard !Task.isCancelled, await client.isOperationAvailable(request.method), !Task.isCancelled else {
            return .unavailable
        }
        do {
            let data = try await client.call(method: request.method, params: request.checkedParams())
            return .loaded(try JSONDecoder().decode(Reply.self, from: data))
        } catch { return .failed }
    }
}

extension ConnectionsWire.PolicyList {
    var isComplete: Bool {
        rulesOmitted == nil && !hasUnreadableRows
            && Set(policies.map { Data($0.action.utf8) }).count == policies.count
            && Set(rules.map { Data($0.id.utf8) }).count == rules.count
    }

    var completeForProof: Bool {
        isComplete && rules.allSatisfy { $0.subject != .unavailable && $0.effect != nil && $0.holder != .unknown }
    }

    func uniquePolicy(for action: String) -> ConnectionsWire.Policy? {
        let matches = policies.filter { $0.action.utf8.elementsEqual(action.utf8) }
        return matches.count == 1 ? matches.first : nil
    }

    func uniqueRule(for id: String) -> ConnectionsWire.Rule? {
        let matches = rules.filter { $0.id.utf8.elementsEqual(id.utf8) }
        return matches.count == 1 ? matches.first : nil
    }
}

extension ConnectionsWire.RuleAdd {
    func matches(_ rule: ConnectionsWire.Rule) -> Bool {
        guard action.utf8.elementsEqual(rule.action.utf8), rule.effect == effect else { return false }
        switch (holder, rule.holder) {
        case (.agent(let sent), .agent(let stored)) where sent.utf8.elementsEqual(stored.utf8): break
        case (.anyLocal, .anyLocal): break
        default: return false
        }
        if let target { return rule.subject == .targeted(target) }
        return rule.subject == .wholeAction
    }
}
