import Foundation

enum ConnectionMutationFeedback: Equatable {
    case saving, checking, unconfirmed
    case saved, savedRefreshUnavailable, unchanged
    /// The causes only say why. What the app does goes by the code and the field.
    case declined, checkUnavailable, failed(code: String?, field: ConnectionWire.Refusal.Field?, causes: Trouble.Causes? = nil)
    /// The tools on the screen are no longer the ones that wait, so none was approved.
    case toolsChanged
    /// The answer to an approval was lost, and the list still has its tools.
    case toolsStillWaiting
}

struct ConnectionPolicyDecision {
    fileprivate let presentation: ConnectionPresentation
    fileprivate let revision: UUID
    fileprivate let policy: ConnectionWire.Policy
    fileprivate let effect: ConnectionWire.PolicyEffect

    var ownerCheck: DeviceOwnerCheck? { effect == .allow ? .current() : nil }
}

struct ConnectionRuleDecision {
    let draftID: UUID
    let revision: UUID
    let request: ConnectionWire.RuleAdd
    let presentation: ConnectionPresentation
    let subject: String?
    let policy: ConnectionWire.Policy?
}

enum ConnectionEdit {
    case set(action: String, effect: ConnectionWire.PolicyEffect)
    case add(ConnectionWire.RuleAdd)
    case approve([ConnectionWire.WaitingTool])

    var operation: FedOperation {
        switch self {
        case .set: .policiesSet
        case .add: .rulesAdd
        case .approve: .connectionsToolsApprove
        }
    }

    func request(for key: ConnectionKey) -> ConnectionWire.Request? {
        switch self {
        case .set(let action, let effect): .setPolicy(connectionID: key.connectionID, action: action, effect: effect)
        case .add(let add): .addRule(add)
        case .approve(let tools): .approveTools(connectionID: key.connectionID, tools: tools)
        }
    }

    func provesChange(from before: ConnectionWire.PolicyList?, to after: ConnectionWire.PolicyList?) -> Bool {
        guard let before, let after, before.completeForProof, after.completeForProof else { return false }
        switch self {
        case .set(let action, let effect):
            guard let initial = before.uniquePolicy(for: action)?.setting, initial != .unknown,
                  initial != .explicit(effect) else { return false }
            return after.uniquePolicy(for: action)?.setting == .explicit(effect)
        case .add(let add):
            return !before.rules.contains(where: add.matches) && after.rules.contains(where: add.matches)
        case .approve: return false
        }
    }

    /// Once the computer confirms it saved the narrower setting, the next
    /// list may omit the action. If the reply was lost, absence alone proves
    /// nothing: the catalog could also have dropped the action.
    func narrowedRowIsAbsent(from before: ConnectionWire.PolicyList?, to after: ConnectionWire.PolicyList?) -> Bool {
        guard case .set(let action, let effect) = self, effect != .allow,
              let original = before?.uniquePolicy(for: action), !original.available,
              original.setting == .explicit(.allow), let after, after.isComplete else { return false }
        return after.uniquePolicy(for: action) == nil
    }
}

struct ConnectionPendingMutation {
    enum Readback {
        case uncertain
        case confirmed(ruleID: String?, unchanged: Bool)
    }

    enum Phase {
        case sending, lookup(effect: String, running: Bool)
        case readback(UUID, Readback), unconfirmed
    }

    let id = UUID()
    let contextID: UUID
    let gate = ConnectionDispatchGate()
    let edit: ConnectionEdit
    let baseline: ConnectionWire.PolicyList?
    var phase: Phase = .sending

    var readbackID: UUID? {
        if case .readback(let id, _) = phase { id } else { nil }
    }

    var isUnconfirmed: Bool {
        if case .unconfirmed = phase { true } else { false }
    }

    var feedback: ConnectionMutationFeedback {
        switch phase {
        // A slow read is not a failed read. Only didReadPolicies can tell
        // whether the saved change made it into the refreshed list.
        case .sending, .readback(_, .confirmed): .saving
        case .lookup, .readback(_, .uncertain): .checking
        case .unconfirmed: .unconfirmed
        }
    }
}

extension ConnectionsModel {
    func canSet(_ action: String, in presentation: ConnectionPresentation) -> Bool {
        canEdit(.policiesSet, in: presentation) && policyRow(for: action)?.settingChoices.isEmpty == false
    }

    func policyDecision(
        _ action: String, effect: ConnectionWire.PolicyEffect, in presentation: ConnectionPresentation
    ) -> ConnectionPolicyDecision? {
        guard canSet(action, in: presentation), let policy = policyRow(for: action),
              policy.settingChoices.contains(effect), policy.setting != .explicit(effect) else { return nil }
        return .init(presentation: presentation, revision: decisionID, policy: policy, effect: effect)
    }

    @discardableResult
    func submit(_ decision: ConnectionPolicyDecision) -> Bool {
        guard decision.revision == decisionID, canSet(decision.policy.action, in: decision.presentation),
              policyRow(for: decision.policy.action) == decision.policy else { return false }
        return begin(.set(action: decision.policy.action, effect: decision.effect), in: decision.presentation)
    }

    func canAdd(in id: UUID) -> Bool {
        guard let draft, draft.id == id else { return false }
        return canEdit(.rulesAdd, in: draft.presentation) && addRequest(for: id) != nil
    }

    func ruleOwnerCheck(in id: UUID) -> DeviceOwnerCheck? {
        (draft?.id == id && draft?.effect == .allow) ? .current() : nil
    }

    func ruleDecision(in id: UUID) -> ConnectionRuleDecision? {
        guard canAdd(in: id), let draft, let request = addRequest(for: id) else { return nil }
        return .init(draftID: id, revision: decisionID, request: request, presentation: draft.presentation,
                     subject: selectedConnection?.plugin, policy: policyRow(for: request.action))
    }

    func isCurrentRule(_ decision: ConnectionRuleDecision) -> Bool {
        guard let current = ruleDecision(in: decision.draftID), current.revision == decision.revision,
              current.presentation == decision.presentation, current.policy == decision.policy,
              current.subject.map({ Data($0.utf8) }) == decision.subject.map({ Data($0.utf8) }),
              current.request.connectionID.utf8.elementsEqual(decision.request.connectionID.utf8),
              current.request.action.utf8.elementsEqual(decision.request.action.utf8) else { return false }
        if case .agent(let currentID) = current.request.holder, case .agent(let chosenID) = decision.request.holder,
           !currentID.utf8.elementsEqual(chosenID.utf8) { return false }
        return current.request == decision.request
    }

    @discardableResult
    func submit(_ decision: ConnectionRuleDecision) -> Bool {
        guard decision.revision == decisionID, let draft, draft.id == decision.draftID,
              canAdd(in: draft.id), addRequest(for: draft.id) == decision.request else { return false }
        return begin(.add(decision.request), in: draft.presentation)
    }

    func ruleSigningFinished(_ result: ConnectionRuleSending.Result, for decision: ConnectionRuleDecision) {
        let key = decision.presentation.key
        guard accepts(decision.presentation), draft?.id == decision.draftID else { return }
        mutationOperations[key] = .rulesAdd
        switch result {
        case .accepted(_, let unchanged), .acceptedHereOnly(_, let unchanged):
            mutationFeedback[key] = unchanged ? .unchanged : .saved
            reloadPolicies(for: key)
            permissions?.read(only: key.computerID)
        case .refused(let error):
            let refusal = ConnectionWire.Refusal(error)
            if refusal?.code == "email_rule_required" { draft?.requireAccount(for: decision.request) }
            if refusal?.code == "unknown_connection" { connectionWasRefused(key); return }
            mutationFeedback[key] = .failed(code: refusal?.code, field: refusal?.field, causes: Trouble.Causes(refusal: error))
            if refusal?.code == "action_unavailable" { reloadPolicies(for: key) }
        default: break
        }
    }

    func canEdit(_ operation: FedOperation, in presentation: ConnectionPresentation) -> Bool {
        policies.value != nil && canSend(operation, in: presentation)
    }

    /// Whether the computer offers `operation` and no other change of this connection is under way.
    func canSend(_ operation: FedOperation, in presentation: ConnectionPresentation) -> Bool {
        accepts(presentation) && context(for: presentation.key)?.listing.allowsEdits == true
            && operations.contains(operation) && pending[presentation.key] == nil
            && invalidatedSends[presentation.key] == nil
    }

    @discardableResult
    func begin(_ edit: ConnectionEdit, in presentation: ConnectionPresentation) -> Bool {
        let key = presentation.key
        // An approval of tools doesn't depend on the connection's settings.
        let ready = if case .approve = edit { canSend(edit.operation, in: presentation) } else { canEdit(edit.operation, in: presentation) }
        guard ready, let context = context(for: key), let source = source(for: key) else { return false }
        let mutation = ConnectionPendingMutation(contextID: context.id, edit: edit, baseline: policies.value)
        let mayDispatch: @Sendable () -> Bool = { [contextGate = context.gate, attemptGate = mutation.gate] in
            contextGate.allows && attemptGate.allows && source.isCurrentRuleSource
        }
        decisionID = UUID()
        mutationFeedback[key] = nil
        mutationOperations[key] = edit.operation
        pending[key] = mutation

        // The computer initiates operator.confirm inside an Allow call. Keep the
        // tracked call alive for the existing presence sheet, even off screen.
        Task {
            defer { if invalidatedSends[key] == mutation.id { invalidatedSends[key] = nil } }
            if let request = edit.request(for: key) {
                var isOffered = true
                if mayDispatch() { isOffered = await source.client.isOperationAvailable(edit.operation.rawValue) }
                guard isOffered, mayDispatch() else {
                    if case .approve = edit {
                        approvalWasRefused(isOffered ? .toolsChanged : .failed(code: "caller_not_allowed", field: nil),
                                           key: key, id: mutation.id)
                        return
                    }
                    finish(.failed(code: "caller_not_allowed", field: nil), key: key, id: mutation.id)
                    return
                }
                do {
                    let reply = try await source.client.callTracked(method: request.method,
                        params: request.checkedParams(), dispatchAllowed: mayDispatch)
                    settle(.reply(reply.body), key: key, id: mutation.id)
                } catch let tracked as ManagementTrackedCallError {
                    mutationFailed(tracked.underlying, effect: tracked.effect, key: key, id: mutation.id)
                } catch {
                    mutationFailed(error, effect: nil, key: key, id: mutation.id)
                }
            }
        }
        return true
    }

    func revalidateQueuedEdit(for key: ConnectionKey) {
        guard let mutation = pending[key], case .sending = mutation.phase else { return }
        if case .approve(let tools) = mutation.edit {
            if toolReview.status == .loaded, toolReview.shown != tools { mutation.gate.invalidate() }
            return
        }
        if case .failed = policies { mutation.gate.invalidate() }
        if case .unavailable = policies { mutation.gate.invalidate() }
        switch mutation.edit {
        case .add(let add):
            if !isRosterLoading, !hasWho(add.holder) { mutation.gate.invalidate() }
            if let policies = policies.value {
                guard let row = policies.uniquePolicy(for: add.action), row.available, !row.sendsEmail else {
                    mutation.gate.invalidate()
                    return
                }
                if let target = add.target, !row.supportedTargetKinds.contains(target.kind) { mutation.gate.invalidate() }
            }
        case .set(let action, _):
            if let list = policies.value, list.uniquePolicy(for: action) != mutation.baseline?.uniquePolicy(for: action) {
                mutation.gate.invalidate()
            }
        case .approve: break
        }
    }

    func mutationFailed(_ error: any Error, effect: String?, key: ConnectionKey, id: UUID) {
        guard let mutation = pending[key], mutation.id == id else { return }
        if error.provedNotSent {
            settle(.notSent(error), key: key, id: id)
        } else if error.managementCode != nil {
            settle(.refused(error), key: key, id: id)
        } else if effect == nil && SendFailureDisposition(error) == .notEnqueued {
            settle(.notSent(error), key: key, id: id)
        } else if case .approve = mutation.edit {
            // After a lost answer, the list of tools shows whether they were approved.
            settle(.indeterminate(error), key: key, id: id)
        } else if let effect {
            pending[key]?.phase = .lookup(effect: effect, running: false)
            checkSettlement(for: key)
        } else {
            settle(.indeterminate(error), key: key, id: id)
        }
    }

    func checkSettlement(for key: ConnectionKey) {
        guard let mutation = pending[key], case .lookup(let effect, running: false) = mutation.phase,
              context(for: key)?.id == mutation.contextID, let source = source(for: key) else { return }
        pending[key]?.phase = .lookup(effect: effect, running: true)
        Task {
            let result = await source.client.settledMutation(effect: effect, method: mutation.edit.operation.rawValue)
            guard pending[key]?.id == mutation.id else { return }
            if case .unknown = result { pending[key]?.phase = .lookup(effect: effect, running: false) }
            settle(result, key: key, id: mutation.id)
        }
    }

    private func settle(_ settlement: SettledMutation, key: ConnectionKey, id: UUID) {
        guard let mutation = pending[key], mutation.id == id else { return }
        switch settlement {
        case .unknown: return
        case .indeterminate: startReadback(.uncertain, key: key)
        case .notSent(let error), .refused(let error):
            if case .approve = mutation.edit, error.unwrappingUndispatched is ManagementDispatchVeto {
                approvalWasRefused(.toolsChanged, key: key, id: id)
                return
            }
            let refusal = ConnectionWire.Refusal(error)
            if refusal?.code == "email_rule_required", case .add(let rule) = mutation.edit,
               draft?.presentation.key == key, draft?.presentation == presentation {
                draft?.requireAccount(for: rule)
            }
            if refusal?.code == "unknown_connection" {
                connectionWasRefused(key)
                return
            }
            let resolution: ConnectionMutationFeedback = refusal?.code == "operator_confirmation_unavailable" ? .checkUnavailable
                : .failed(code: refusal?.code, field: refusal?.field, causes: Trouble.Causes(refusal: error))
            if case .approve = mutation.edit {
                approvalWasRefused(resolution, key: key, id: id)
                return
            }
            finish(resolution, key: key, id: id)
            if refusal?.code == "action_unavailable" { reloadPolicies(for: key) }
        case .reply(let body):
            switch mutation.edit {
            case .set:
                switch try? JSONDecoder().decode(ConnectionWire.PolicySetOutcome.self, from: body) {
                case .set: startReadback(.confirmed(ruleID: nil, unchanged: false), key: key)
                case .declined: finish(.declined, key: key, id: id)
                default: startReadback(.uncertain, key: key)
                }
            case .add:
                switch try? JSONDecoder().decode(ConnectionWire.RuleAddOutcome.self, from: body) {
                case .added(let ruleID): startReadback(.confirmed(ruleID: ruleID, unchanged: false), key: key)
                case .unchanged(let ruleID): startReadback(.confirmed(ruleID: ruleID, unchanged: true), key: key)
                case .declined: finish(.declined, key: key, id: id)
                default: startReadback(.uncertain, key: key)
                }
            case .approve(let tools):
                switch try? JSONDecoder().decode(ConnectionWire.ToolApprovalOutcome.self, from: body) {
                case .approved(let names) where names == Set(tools.map { Data($0.name.utf8) }):
                    toolsWereApproved(tools, key: key, id: id)
                case .declined: finish(.declined, key: key, id: id)
                default: startReadback(.uncertain, key: key)
                }
            }
        }
    }

    func startReadback(_ readback: ConnectionPendingMutation.Readback, key: ConnectionKey) {
        pending[key]?.phase = .readback(UUID(), readback)
        refreshAfterMutation(for: key)
    }

    func didReadPolicies(_ reply: ConnectionWire.PolicyList?, for key: ConnectionKey, readbackID: UUID?, mayReleaseUnconfirmed: Bool) {
        guard let mutation = pending[key] else {
            if reply?.isComplete == true, mutationFeedback[key] == .savedRefreshUnavailable,
               mutationOperations[key] != .connectionsToolsApprove {
                mutationFeedback[key] = nil
                mutationOperations[key] = nil
            }
            return
        }
        // Only the list of tools can settle an approval of them.
        if case .approve = mutation.edit { return }
        switch mutation.phase {
        case .readback(let id, let proof) where id == readbackID:
            switch proof {
            case .confirmed(let ruleID, let unchanged):
                let refreshed: Bool = switch mutation.edit {
                case .set(let action, let effect):
                    reply?.uniquePolicy(for: action)?.setting == .explicit(effect)
                        || mutation.edit.narrowedRowIsAbsent(from: mutation.baseline, to: reply)
                case .add: ruleID.flatMap { reply?.uniqueRule(for: $0) } != nil
                case .approve: false
                }
                finish(unchanged ? .unchanged : refreshed ? .saved : .savedRefreshUnavailable, key: key, id: mutation.id)
            case .uncertain:
                if mutation.edit.provesChange(from: mutation.baseline, to: reply) {
                    finish(.saved, key: key, id: mutation.id)
                } else {
                    pending[key]?.phase = .unconfirmed
                }
            }
        case .unconfirmed where mayReleaseUnconfirmed:
            releaseAfterManualReview(key)
        default: break
        }
    }

    /// The person has read the list again, and the previous call is no longer in flight, so they can decide anew. In a list that is too
    /// short for all rules the added one can be missing. Adding it once more changes nothing then.
    func releaseAfterManualReview(_ key: ConnectionKey) {
        guard let mutation = pending[key], mutation.isUnconfirmed,
              let list = policies.value, !list.hasUnreadableRows else { return }
        switch mutation.edit {
        case .set(let action, _):
            // A manual refresh ends the hold on the rest of the connection
            // even if the unavailable action is no longer listed.
            guard list.uniquePolicy(for: action) != nil
                    || mutation.edit.narrowedRowIsAbsent(from: mutation.baseline, to: list) else { return }
        case .add:
            guard list.isComplete || list.rulesOmitted != nil else { return }
        case .approve: return
        }
        pending[key] = nil
        mutationOperations[key] = nil
    }

    func finish(_ result: ConnectionMutationFeedback, key: ConnectionKey, id: UUID) {
        guard pending[key]?.id == id else { return }
        pending.removeValue(forKey: key)?.gate.invalidate()
        mutationFeedback[key] = result
    }
}
