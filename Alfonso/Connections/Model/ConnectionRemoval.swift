import Foundation

struct ConnectionRemovalReview {
    let presentation: ConnectionPresentation
    let revision: UUID
    let rule: ConnectionWire.Rule
    let grant: PermissionGrant
    let computerName: String

    var title: String { PermissionRuleRemovalCopy.title(for: grant) }
    var message: String { PermissionRuleRemovalCopy.message(for: grant, computerName: computerName) }
    var button: String { PermissionRuleRemovalCopy.button(for: grant) }
}

enum ConnectionRemovalAvailability {
    case available(ConnectionRemovalReview), unverifiable, pending(PermissionGrant, PermissionPendingAnswer, computer: String), checking(TroubleNote), disabled

    var reason: TroubleNote? {
        switch self {
        case .unverifiable: TroubleNote(PermissionRuleRemovalCopy.unverifiable)
        case .pending(let grant, let answer, let computer): answer.note(for: grant, on: computer)
        case .checking(let line): line
        case .available, .disabled: nil
        }
    }
}

extension ConnectionsModel {
    func removal(of rule: ConnectionWire.Rule, in presentation: ConnectionPresentation) -> ConnectionRemovalAvailability {
        guard accepts(presentation), policyRuleMatches(rule), let grants = inventory.value,
              let grant = rule.joinedGrant(in: grants), let source = source(for: presentation.key) else { return .unverifiable }
        if grant.revokePending {
            return .pending(grant, removals.pendingAnswer(for: grant, computerID: source.id) ?? .init(), computer: source.name)
        }
        if let line = removals.statusLine(for: grant, computerID: source.id) { return .checking(line) }
        guard canEdit(.permissionsRevoke, in: presentation) else { return .disabled }
        return .available(.init(presentation: presentation, revision: decisionID, rule: rule, grant: grant, computerName: source.name))
    }

    @discardableResult
    func confirmRemoval(_ review: ConnectionRemovalReview) -> Bool {
        guard accepts(review.presentation), review.revision == decisionID else { return false }
        let key = review.presentation.key
        func report(_ feedback: ConnectionMutationFeedback) {
            mutationOperations[key] = .permissionsRevoke
            mutationFeedback[key] = feedback
        }
        guard policyRuleMatches(review.rule) else {
            report(.removalChanged)
            return false
        }
        switch removal(of: review.rule, in: review.presentation) {
        case .available(let current) where current.grant == review.grant:
            return begin(.remove(review), in: review.presentation)
        case .available: report(.removalChanged)
        case .unverifiable: report(.removalUnverifiable)
        case .pending(let grant, let answer, _): report(.removalPending(grant, answer))
        case .disabled, .checking: break
        }
        return false
    }

    private func policyRuleMatches(_ rule: ConnectionWire.Rule) -> Bool {
        policies.value?.uniqueRule(for: rule.id) == rule
    }

    func performRemoval(
        _ review: ConnectionRemovalReview, on source: PermissionsComputer, mutation: ConnectionPendingMutation,
        dispatchAllowed: @escaping @Sendable () -> Bool
    ) async {
        let key = review.presentation.key
        let id = mutation.id
        guard dispatchAllowed() else { finish(.removalChanged, key: key, id: id); return }
        let policies: ConnectionRead<ConnectionWire.PolicyList> = await ConnectionWire.read(
            .policies(connectionID: key.connectionID), on: source.client)
        guard dispatchAllowed() else { finish(.removalChanged, key: key, id: id); return }
        guard let list = policies.value else { finish(.removalUnverifiable, key: key, id: id); return }
        guard list.uniqueRule(for: review.rule.id) == review.rule else { finish(.removalChanged, key: key, id: id); return }
        // The coordinator owns the shared rule lock and rechecks the full grant before dispatch.
        let result = await removals.remove(review.grant, on: source, dispatchAllowed: dispatchAllowed)
        guard pending[key]?.id == id else { return }
        switch result {
        case .unverifiable: finish(.removalUnverifiable, key: key, id: id)
        case .changed: finish(.removalChanged, key: key, id: id)
        case .alreadyPending:
            refreshAfterMutation(for: key)
            finish(.removalPending(review.grant), key: key, id: id)
        case .attempt(let attempt, let receipt):
            pending[key]?.removalReceipt = receipt
            switch attempt.result {
            case .success(let outcome): concludeRemoval(outcome, attempt.causes, review: review, id: id)
            case .failure(let error): mutationFailed(error, effect: attempt.effect, key: key, id: id)
            }
        }
    }

    func concludeRemoval(_ outcome: PermissionRevokeOutcome?, _ causes: Trouble.Causes?, review: ConnectionRemovalReview, id: UUID) {
        let key = review.presentation.key
        switch outcome {
        case .revoked, .stopping, .revokedMore, .alreadyGone:
            startReadback(.confirmed(ruleID: nil, unchanged: false), key: key)
        case .pending(let message):
            refreshAfterMutation(for: key)
            finish(.removalPending(review.grant, .init(message: message, causes: causes)), key: key, id: id)
        case .refused(let code): finish(.failed(code: code, field: nil, causes: causes), key: key, id: id)
        case .moduleUnreachable, .unknown, nil:
            startReadback(.uncertain, key: key)
        }
    }
}

extension ConnectionsWire.Rule {
    func joinedGrant(in grants: [PermissionGrant]) -> PermissionGrant? {
        let matches = grants.filter { $0.module == ConnectionWire.moduleID && $0.id.utf8.elementsEqual(id.utf8) }
        guard matches.count == 1, let grant = matches.first, grant.isRecognizedPlexusRule,
              cardRef?.utf8.map({ $0 }) == grant.cardRef?.utf8.map({ $0 }) else { return nil }
        switch (holder, grant.holderKind) {
        case (.agent(let id), "agent") where grant.holderAgentID?.utf8.elementsEqual(id.utf8) == true: break
        case (.anyLocal, "any"): break
        case (.module(let id?), "module") where grant.holderModuleID?.utf8.elementsEqual(id.utf8) == true: break
        case (.paired, "paired"): break
        default: return nil
        }
        switch (subject, grant.scope) {
        case (.targeted, "target_rule"), (.wholeAction, "action_rule"): break
        default: return nil
        }
        switch (effect, grant.effect) {
        case (.allow, nil), (.deny, "deny"): return grant
        default: return nil
        }
    }
}
