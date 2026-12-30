import Foundation

/// A sealed key on its way to the vault for one need, kept until the
/// vault gives a definite answer. It holds ciphertext, never the typed key.
///
/// The vault answers an identical resend with the first save's result, so
/// sending these exact bytes again can't add a second key.
@MainActor final class KeyDeposit {
    typealias Outcome = KeyDepositClient.Outcome

    enum Activity {
        case sending(Task<Outcome, Never>)
        case checking(Task<Outcome, Never>)
    }

    let place: KeyRoute.Place
    fileprivate(set) var need: KeyNeed
    /// Describes the form to show if the vault asks for another name.
    let provider: SignInStatuses.Provider?
    let target: SecretDepositTarget
    fileprivate let prepared: SealedKey.Prepared
    /// The latest answer, or nil until the first send returns.
    fileprivate(set) var outcome: Outcome?
    fileprivate(set) var activity: Activity?

    init(place: KeyRoute.Place, need: KeyNeed, provider: SignInStatuses.Provider?, target: SecretDepositTarget,
         prepared: SealedKey.Prepared) {
        self.place = place
        self.need = need
        self.provider = provider
        self.target = target
        self.prepared = prepared
    }

    /// The name this save was sent under, or nil when it had none.
    var name: String? { prepared.request["label"] }
}

/// The unsettled key saves of one paired computer, shared by every form opened
/// for the same need. They stay in memory for as long as the pairing, also when
/// the app gets a new client for it, and are never written to disk or a log.
@MainActor final class KeyDeposits {
    /// By pairing. Each pairing and each signed-in account has its own lease.
    private static let computers = NSMapTable<RevocableLease, KeyDeposits>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    private var deposits: [KeyDeposit] = []

    private init() {}

    /// Returns nil when the route's account, pairing or client is no longer
    /// current. The deposits go with their pairing or account.
    static func current(on route: KeyRoute) -> KeyDeposits? {
        guard let binding = route.binding else { return nil }
        guard route.bindingIsLive else {
            if !binding.stillPaired { computers.removeObject(forKey: binding.pairing) }
            return nil
        }
        if let known = computers.object(forKey: binding.pairing) { return known }
        let made = KeyDeposits()
        computers.setObject(made, forKey: binding.pairing)
        return made
    }

    func deposit(for need: KeyNeed, at time: Int64) -> KeyDeposit? {
        deposits.removeAll { !$0.need.isUnexpired(at: time) }
        return deposits.first { $0.need.matches(need) }
    }

    func holds(_ deposit: KeyDeposit) -> Bool { deposits.contains { $0 === deposit } }

    func drop(_ deposit: KeyDeposit) { deposits.removeAll { $0 === deposit } }

    /// Takes everything that one flow still waits for. A save whose need the flow no
    /// longer lists for this vault has nothing left to settle. A review ends
    /// without saying anything about a key, so nothing is dropped for one.
    func receive(_ needs: [KeyNeed], on route: KeyRoute, at time: Int64) {
        guard route.place != .review else { return }
        let needs = needs.filter { $0.isUnexpired(at: time) && route.namesVault($0.vault) }
        deposits.removeAll { deposit in
            guard deposit.place == route.place else { return false }
            guard let listed = needs.first(where: { $0.matches(deposit.need) }) else { return true }
            // The computer may have extended the deadline.
            deposit.need = listed
            return false
        }
    }

    /// Sends the sealed request, for the first time or again unchanged. The
    /// answer is recorded here even if the form that asked for it has closed.
    func send(_ deposit: KeyDeposit, through client: KeyDepositClient,
              dispatchAllowed: @escaping @Sendable () -> Bool) -> Task<KeyDeposit.Outcome, Never> {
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
    func check(_ deposit: KeyDeposit, effect: String, through client: KeyDepositClient) -> Task<KeyDeposit.Outcome, Never> {
        let task = Task {
            let result = await client.checkStatus(effect: effect)
            if case .checkable = result { return finish(deposit, .unconfirmed) }
            return finish(deposit, result)
        }
        deposit.activity = .checking(task)
        return task
    }

    private func finish(_ deposit: KeyDeposit, _ result: KeyDeposit.Outcome) -> KeyDeposit.Outcome {
        deposit.activity = nil
        deposit.outcome = result
        switch result {
        case .checkable, .unconfirmed: break
        case .saved, .notSent, .refused: drop(deposit)
        }
        return result
    }
}
