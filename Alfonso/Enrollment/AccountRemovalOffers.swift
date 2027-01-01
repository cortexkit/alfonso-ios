import Foundation
import Observation
import SignedKit
import SubcFed

/// Keeps each push-service route's latest answer for this run and account only.
@MainActor @Observable
final class AccountRemovalOffers {
    enum Kind: Hashable { case record, approvals, removals, enrollment, capabilities }
    nonisolated static let adding = "add-computer"

    struct Scope: Equatable, Sendable {
        let account: String
        let generation: UUID
    }

    private var scope: Scope?
    private var kinds: Set<Kind> = []
    private var addKinds: Set<Kind> = []
    /// Whether one of the account's computers can finish adding another, once they have been read.
    private var finishing: (scope: Scope, isPossible: Bool)?
    @ObservationIgnored private var retirement: RetirementRegistration?

    func record(_ header: String?, kind: Kind, scope: Scope, gate: AccountDeletionGate) {
        guard (try? gate.check(scope.generation)) != nil else { return }
        if self.scope != scope {
            self.scope = scope
            kinds = []
            addKinds = []
            retirement = gate.onRetirement(of: scope.generation) { [weak self] in
                Task { @MainActor in
                    guard let self, self.scope == scope else { return }
                    self.scope = nil
                    self.kinds = []
                    self.addKinds = []
                    self.retirement = nil
                }
            }
        }
        if RemovalRules.offered(header) { kinds.insert(kind) } else { kinds.remove(kind) }
        if Self.namesAdding(header) { addKinds.insert(kind) } else { addKinds.remove(kind) }
    }

    /// Whether the account knows the calls for adding a computer with one code, and the notice about it.
    func knowsAdding(in scope: Scope?) -> Bool { scope != nil && self.scope == scope && !addKinds.isEmpty }

    /// Whether the phone can add a computer with one code. Nil until the account's computers have been read.
    ///
    /// A new computer accepts what the account's computers share only after one of them has signed for the keys of the others. A phone can't do
    /// that, and a computer whose version can says so with `added-vouch-v1`. Without one of those the new computer would wait forever.
    func canAddComputers(in scope: Scope?) -> Bool? {
        guard knowsAdding(in: scope) else { return false }
        return finishing?.scope == scope ? finishing?.isPossible : nil
    }

    func read(_ devices: [RdvRegistryRow], in scope: Scope?) {
        guard let scope else { return }
        let computers = devices.filter(\.servesFed)
        let isPossible = computers.isEmpty || computers.contains { $0.capabilities.contains("added-vouch-v1") }
        if finishing?.scope != scope || finishing?.isPossible != isPossible { finishing = (scope, isPossible) }
    }

    private static func namesAdding(_ header: String?) -> Bool {
        header?.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == adding } ?? false
    }

    /// `canApprove`: false only when the account has another key for this phone. One without a key makes it with the first removal.
    func offered(in scope: Scope?, canApprove: Bool, isDemo: Bool) -> Bool {
        guard let scope, self.scope == scope, canApprove, !isDemo else { return false }
        return !kinds.isEmpty
    }
}

extension AppStores {
    @MainActor var accountRemovalOffers: AccountRemovalOffers { mainStore { AccountRemovalOffers() } }
}
