import Foundation

/// A sealed key on its way to the vault for one flow's need, kept until the
/// vault gives a definite answer. It holds ciphertext, never the typed key.
///
/// The vault answers an identical resend with the first save's result, so
/// sending these exact bytes again can't add a second key.
@MainActor final class FlowKeyDeposit {
    typealias Outcome = CatalogKeyClient.Outcome

    enum Activity {
        case sending(Task<Outcome, Never>)
        case checking(Task<Outcome, Never>)
    }

    let flowID: String
    fileprivate(set) var need: FlowKeyNeed
    /// Describes the form to show if the vault asks for another name.
    let provider: CatalogSignIns.Provider?
    let target: SecretDepositTarget
    fileprivate let prepared: CatalogKeyDeposit.Prepared
    /// The latest answer, or nil until the first send returns.
    fileprivate(set) var outcome: Outcome?
    fileprivate(set) var activity: Activity?

    init(flowID: String, need: FlowKeyNeed, provider: CatalogSignIns.Provider?, target: SecretDepositTarget,
         prepared: CatalogKeyDeposit.Prepared) {
        self.flowID = flowID
        self.need = need
        self.provider = provider
        self.target = target
        self.prepared = prepared
    }

    /// The name this save was sent under, or nil when it had none.
    var name: String? { prepared.request["label"] }
}

/// The unsettled key saves of one paired computer, shared by every form opened
/// for the same need. They stay in memory for as long as the computer's client
/// and are never written to disk or a log.
@MainActor final class FlowKeyDeposits {
    private static let computers = NSMapTable<AnyObject, FlowKeyDeposits>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    /// Each pairing and each signed-in account gets its own lifetime object.
    private let pairing: CatalogReviewLifetime
    private var deposits: [FlowKeyDeposit] = []

    private init(pairing: CatalogReviewLifetime) { self.pairing = pairing }

    /// Returns nil when the route's account, pairing or client is no longer
    /// current. Deposits kept for an earlier pairing or account are dropped.
    static func current(on route: FlowKeyRoute) -> FlowKeyDeposits? {
        guard let binding = route.binding else { return nil }
        let key = binding.client as AnyObject
        let known = computers.object(forKey: key)
        guard route.bindingIsLive else {
            if known?.pairing === binding.pairing { computers.removeObject(forKey: key) }
            return nil
        }
        if let known, known.pairing === binding.pairing { return known }
        let made = FlowKeyDeposits(pairing: binding.pairing)
        computers.setObject(made, forKey: key)
        return made
    }

    func deposit(for need: FlowKeyNeed, at time: Int64) -> FlowKeyDeposit? {
        deposits.removeAll { !$0.need.isUnexpired(at: time) }
        return deposits.first { $0.need.matches(need) }
    }

    func holds(_ deposit: FlowKeyDeposit) -> Bool { deposits.contains { $0 === deposit } }

    func drop(_ deposit: FlowKeyDeposit) { deposits.removeAll { $0 === deposit } }

    /// Takes a successful read of one flow. A save whose need the flow no
    /// longer lists for this vault has nothing left to settle.
    func receive(_ details: FlowDetails?, on route: FlowKeyRoute, at time: Int64) {
        let needs = details?.flow.keyNeeds.filter { $0.isUnexpired(at: time) && route.namesVault($0.vault) } ?? []
        deposits.removeAll { deposit in
            guard deposit.flowID.utf8.elementsEqual(route.flowID.utf8) else { return false }
            guard let listed = needs.first(where: { $0.matches(deposit.need) }) else { return true }
            // The computer may have extended the deadline.
            deposit.need = listed
            return false
        }
    }

    /// Sends the sealed request, for the first time or again unchanged. The
    /// answer is recorded here even if the form that asked for it has closed.
    func send(_ deposit: FlowKeyDeposit, through client: CatalogKeyClient,
              dispatchAllowed: @escaping @Sendable () -> Bool) -> Task<FlowKeyDeposit.Outcome, Never> {
        let resending = deposit.outcome != nil
        if !resending { deposits.append(deposit) }
        let task = Task {
            var result = await client.deposit(deposit.prepared, dispatchAllowed: dispatchAllowed)
            if resending {
                switch result {
                case .saved: break
                case .refused(let refusal) where refusal.settlesResend: break
                // A resend that never left the phone says nothing about the first
                // send either, so the save stays unsettled.
                case .notSent, .checkable, .unconfirmed, .refused: result = .unconfirmed
                }
            }
            return finish(deposit, result)
        }
        deposit.activity = .sending(task)
        return task
    }

    /// Looks up what became of the first send. A lookup that can't say leaves
    /// sending the same request again as the way to find out.
    func check(_ deposit: FlowKeyDeposit, effect: String, through client: CatalogKeyClient) -> Task<FlowKeyDeposit.Outcome, Never> {
        let task = Task {
            let result = await client.checkStatus(effect: effect)
            if case .checkable = result { return finish(deposit, .unconfirmed) }
            return finish(deposit, result)
        }
        deposit.activity = .checking(task)
        return task
    }

    private func finish(_ deposit: FlowKeyDeposit, _ result: FlowKeyDeposit.Outcome) -> FlowKeyDeposit.Outcome {
        deposit.activity = nil
        deposit.outcome = result
        switch result {
        case .checkable, .unconfirmed: break
        case .saved, .notSent, .refused: drop(deposit)
        }
        return result
    }
}
