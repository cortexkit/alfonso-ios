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
    @ObservationIgnored private var retirement: RetirementRegistration?

    func record(_ header: String?, kind: Kind, scope: Scope, gate: AccountDeletionGate) {
        guard (try? gate.check(scope.generation)) != nil else { return }
        if self.scope != scope {
            self.scope = scope
            kinds = []
            retirement = gate.onRetirement(of: scope.generation) { [weak self] in
                Task { @MainActor in
                    guard let self, self.scope == scope else { return }
                    self.scope = nil
                    self.kinds = []
                    self.retirement = nil
                }
            }
        }
        if RemovalRules.offered(header) { kinds.insert(kind) } else { kinds.remove(kind) }
    }

    func offered(in scope: Scope?, hasApprovalKey: Bool, isDemo: Bool) -> Bool {
        guard let scope, self.scope == scope, hasApprovalKey, !isDemo else { return false }
        return !kinds.isEmpty
    }
}

extension AppStores {
    @MainActor var accountRemovalOffers: AccountRemovalOffers { mainStore { AccountRemovalOffers() } }
}
