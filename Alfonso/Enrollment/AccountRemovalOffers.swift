import Foundation
import Observation
import SignedKit

/// Keeps each push-service route's latest answer for this run and account only.
@MainActor @Observable
final class AccountRemovalOffers {
    enum Kind: Hashable { case record, approvals, removals, enrollment, capabilities }

    struct Scope: Equatable, Sendable {
        let account: String
        let generation: UUID
    }

    private var scope: Scope?
    private var kinds: Set<Kind> = []
    private var addKinds: Set<Kind> = []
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

    /// Whether the account can add a computer with one code. Without it, it knows neither the calls nor the notice.
    func canAddComputers(in scope: Scope?) -> Bool { scope != nil && self.scope == scope && !addKinds.isEmpty }

    private static func namesAdding(_ header: String?) -> Bool {
        header?.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "add-computer" } ?? false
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
