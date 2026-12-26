import Foundation

struct ConnectionRuleDraft {
    let id = UUID()
    let presentation: ConnectionPresentation
    var effect: ConnectionWire.RuleEffect = .allow
    var who: ConnectionWire.AddHolder?
    var action: String?
    var kind: ConnectionWire.TargetKind?
    var input = ""
    var domain = false
    var needsActionSelection = false
    var needsKindSelection = false

    // Editing a recipient cannot supply the missing sending account. Keep the
    // refusal for that action and effect until this draft closes.
    private var accountRequired: [Data: Set<ConnectionWire.RuleEffect>] = [:]

    mutating func requireAccount(for rule: ConnectionWire.RuleAdd) {
        accountRequired[Data(rule.action.utf8), default: []].insert(rule.effect)
    }

    var requiresAccount: Bool {
        guard let action, !needsActionSelection else { return false }
        return accountRequired[Data(action.utf8)]?.contains(effect) == true
    }

    init(presentation: ConnectionPresentation) { self.presentation = presentation }

    var trimmedInput: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canUseDomain: Bool { kind != nil && !trimmedInput.isEmpty && !needsActionSelection && !needsKindSelection }
}

enum ConnectionDraftSwitch: Equatable {
    case selected, invalid, clearAddress, clearSite

    var message: String? {
        switch self {
        case .selected, .invalid: nil
        case .clearAddress: "Clear the address first."
        case .clearSite: "Clear the site first."
        }
    }
}

extension ConnectionWire.Policy {
    /// A rule alone can keep an unavailable policy in the reply. In that
    /// case there is no separate setting to remove on the Settings row.
    var settingChoices: [ConnectionWire.PolicyEffect] {
        if available { return sendsEmail ? [.askFirst, .block] : [.askFirst, .allow, .block] }
        return setting == .explicit(.allow) ? [.askFirst, .block] : []
    }
}

extension ConnectionWire.PolicyList {
    enum PolicyOrigin: Equatable { case own, otherActions(ConnectionWire.PolicyEffect), catalogDefault, unknown }

    // A missing policy may be the only one that sends email. A general
    // Allow never includes sending, even when we can't read that policy.
    var showEmailException: Bool { hasUnreadablePolicies || policies.contains(where: \.sendsEmail) }

    var orderedPolicies: [ConnectionWire.Policy] {
        let visible = policies.filter { !$0.settingChoices.isEmpty }
        return visible.filter { $0.action != "*" } + visible.filter { $0.action == "*" }
    }

    func policyOrigin(_ policy: ConnectionWire.Policy) -> PolicyOrigin {
        switch policy.setting {
        case .explicit: return .own
        case .unknown: return .unknown
        case .inherited:
            if let wildcard = uniquePolicy(for: "*") {
                switch wildcard.setting {
                case .explicit(let effect): return .otherActions(effect)
                case .inherited: return .catalogDefault
                case .unknown: return .unknown
                }
            }
            // A missing decoded wildcard is not proof of absence when rows failed to decode or the wildcard is duplicated.
            return hasUnreadableRows || policies.contains { $0.action == "*" } ? .unknown : .catalogDefault
        }
    }
}

extension ConnectionsModel {
    var orderedPolicies: [ConnectionWire.Policy] {
        policies.value?.orderedPolicies ?? []
    }

    var addActions: [ConnectionWire.Policy] {
        orderedPolicies.filter { policy in
            policy.available && !policy.sendsEmail && policyRow(for: policy.action) != nil
                && (policy.action == "*" || !policy.declaresTargets || !policy.supportedTargetKinds.isEmpty)
        }
    }

    func policyRow(for action: String) -> ConnectionWire.Policy? {
        policies.value?.uniquePolicy(for: action)
    }

    var whoChoices: [ConnectionWire.AddHolder] {
        [.anyLocal] + (roster.value ?? []).map { .agent($0.id) }
    }

    func agent(_ id: String) -> AgentFleetAvatarRow? {
        (roster.value ?? []).first { $0.id.utf8.elementsEqual(id.utf8) }
    }

    func holderName(_ holder: ConnectionWire.Holder) -> String {
        switch holder {
        case .agent(let id): agent(id)?.agent.displayName ?? "A Fonso"
        case .anyLocal: "Any Fonso"
        case .module: "A module"
        case .paired(let label): label ?? "Another computer"
        case .unknown: "Unknown source"
        }
    }

    func openRuleDraft(_ presentation: ConnectionPresentation) -> UUID? {
        guard accepts(presentation), policies.value != nil else { return nil }
        var draft = ConnectionRuleDraft(presentation: presentation)
        let explicit = addActions.filter { $0.action != "*" }
        let initial = explicit.first { !$0.supportedTargetKinds.isEmpty } ?? explicit.first
        draft.action = initial?.action
        draft.kind = initial?.supportedTargetKinds.first
        self.draft = draft
        return draft.id
    }

    func closeRuleDraft(_ id: UUID) {
        if draft?.id == id { draft = nil }
    }

    func chooseWho(_ who: ConnectionWire.AddHolder, in id: UUID) {
        guard editableDraft(id) != nil, hasWho(who) else { return }
        self.draft?.who = who
    }

    func chooseRuleEffect(_ effect: ConnectionWire.RuleEffect, in id: UUID) {
        guard editableDraft(id) != nil else { return }
        draft?.effect = effect
    }

    func chooseAction(_ action: String, in id: UUID) -> ConnectionDraftSwitch {
        guard var draft = editableDraft(id), let row = addActions.first(where: { $0.action.utf8.elementsEqual(action.utf8) }) else {
            return .invalid
        }
        if let current = draft.action, current.utf8.elementsEqual(action.utf8), !draft.needsActionSelection { return .selected }
        if !draft.input.isEmpty { return draft.kind == .webHost ? .clearSite : .clearAddress }
        draft.action = row.action
        draft.kind = row.action == "*" ? nil : row.supportedTargetKinds.first
        draft.domain = false
        draft.needsActionSelection = false
        draft.needsKindSelection = false
        self.draft = draft
        return .selected
    }

    func chooseTargetKind(_ kind: ConnectionWire.TargetKind, in id: UUID) -> ConnectionDraftSwitch {
        guard var draft = editableDraft(id), let action = draft.action, action != "*", !draft.needsActionSelection,
              policyRow(for: action)?.supportedTargetKinds.contains(kind) == true else { return .invalid }
        if draft.kind == kind && !draft.needsKindSelection { return .selected }
        if !draft.input.isEmpty { return draft.kind == .webHost ? .clearSite : .clearAddress }
        draft.kind = kind
        draft.domain = false
        draft.needsKindSelection = false
        self.draft = draft
        return .selected
    }

    func updateRuleInput(_ input: String, in id: UUID) {
        guard editableDraft(id) != nil else { return }
        self.draft?.input = input
        if self.draft?.canUseDomain != true { self.draft?.domain = false }
    }

    func chooseDomain(_ domain: Bool, in id: UUID) {
        guard let draft = editableDraft(id) else { return }
        self.draft?.domain = domain && draft.canUseDomain
    }

    func revalidateDraft() {
        guard var draft else { return }
        if !isRosterLoading, let who = draft.who, !hasWho(who) { draft.who = nil }
        if policies.value != nil, let action = draft.action {
            if let row = addActions.first(where: { $0.action.utf8.elementsEqual(action.utf8) }) {
                if let kind = draft.kind, !row.supportedTargetKinds.contains(kind) {
                    if row.declaresTargets {
                        draft.needsKindSelection = true
                    } else {
                        // With no target picker left, reselect the action after clearing the old text.
                        draft.needsActionSelection = true
                    }
                }
                if row.declaresTargets, draft.kind == nil, row.action != "*" { draft.needsKindSelection = true }
            } else { draft.needsActionSelection = true }
        }
        if !draft.canUseDomain { draft.domain = false }
        self.draft = draft
    }

    func addRequest(for id: UUID) -> ConnectionWire.RuleAdd? {
        guard let draft = editableDraft(id), let who = draft.who, hasWho(who), let action = draft.action,
              let row = policyRow(for: action), row.available, !row.sendsEmail, !draft.requiresAccount,
              !draft.needsActionSelection, !draft.needsKindSelection else { return nil }
        let target: ConnectionWire.Target?
        if action != "*" && row.declaresTargets {
            guard let kind = draft.kind, row.supportedTargetKinds.contains(kind) else { return nil }
            target = draft.trimmedInput.isEmpty ? nil : .init(kind: kind, scope: draft.domain ? .domain : .exact, value: draft.trimmedInput)
        } else {
            guard draft.trimmedInput.isEmpty else { return nil }
            target = nil
        }
        return try? .init(connectionID: draft.presentation.key.connectionID, action: action, holder: who,
                          target: target, effect: draft.effect)
    }

    func rulePreview(for id: UUID) -> String? {
        guard let request = addRequest(for: id), let policy = policyRow(for: request.action) else { return nil }
        let who: String = switch request.holder {
        case .agent(let id): holderName(.agent(id)) + (request.effect == .allow ? " may" : " may not")
        case .anyLocal: request.effect == .allow ? "Any Fonso may" : "No Fonso may"
        }
        if request.action == "*", let connection = selectedConnection {
            if request.effect == .allow, policies.value?.showEmailException == true {
                return "\(who) use every action on \(connection.name) except sending email."
            }
            return "\(who) use every action on \(connection.name)."
        }
        guard let target = request.target else { return "\(who) use “\(policy.title)” every time." }
        let value: String = switch (target.kind, target.scope) {
        case (.email, .domain): "anyone at \(target.value)"
        case (.webHost, .domain): "\(target.value) and its subdomains"
        default: target.value
        }
        if let to = policy.words?.to, !to.isEmpty { return "\(who) \(to) \(value)." }
        return "\(who) use “\(policy.title)” for \(value)."
    }

    func hasWho(_ who: ConnectionWire.AddHolder) -> Bool {
        switch who {
        case .anyLocal: true
        case .agent(let id): agent(id) != nil
        }
    }

    var isRosterLoading: Bool {
        if case .loading = roster { true } else { false }
    }

    private func editableDraft(_ id: UUID) -> ConnectionRuleDraft? {
        guard let draft, draft.id == id, accepts(draft.presentation) else { return nil }
        return draft
    }
}
