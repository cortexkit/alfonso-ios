import Foundation
import SignedKit
import SubcFed

protocol HistoryHands: Sendable {
    func read(_ call: HistoryRules.Call) async -> HistoryRules.ReadEnd
    func check(reason: String) async -> (end: HistoryRules.Checked, at: Int64)
    func delete(_ call: HistoryRules.Delete, dispatchAllowed: @escaping @Sendable () -> Bool) async -> HistoryRules.CallEnd
}

struct AppHistoryHands: HistoryHands {
    let client: @MainActor @Sendable (String) -> (any ManagementClient)?
    var canCheckOwner = true
    var checkOwner: @Sendable (String) async -> (HistoryRules.Checked, Int64) = { reason in
        let (checked, at) = await AppApprovalHands.checkOwner(reason: reason)
        let end: HistoryRules.Checked = switch checked {
        case .verified: .verified
        case .cancelled: .cancelled
        case let .notPossible(why): .notPossible(why: HistoryRules.NoCheck(rawValue: why.rawValue) ?? .other)
        }
        return (end, at)
    }

    func read(_ call: HistoryRules.Call) async -> HistoryRules.ReadEnd {
        guard let client = await client(call.computer) else { return .noAnswer }
        return await RuleManagement.read(client, method: call.operation.wireName, params: call.params)
    }

    func check(reason: String) async -> (end: HistoryRules.Checked, at: Int64) {
        guard canCheckOwner else { return (.notPossible(why: .other), AppApprovalHands.steady(.now)) }
        return await checkOwner(reason)
    }

    func delete(_ call: HistoryRules.Delete, dispatchAllowed: @escaping @Sendable () -> Bool) async -> HistoryRules.CallEnd {
        guard let client = await client(call.computer) else { return .notSent }
        return await RuleManagement.change(client, method: call.operation.wireName, params: call.params, dispatchAllowed: dispatchAllowed)
    }
}
