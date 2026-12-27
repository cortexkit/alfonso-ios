import UIKit

extension ConnectionPage {
    func ruleRow(_ rule: ConnectionWire.Rule, index: Int, availability: ConnectionRemovalAvailability,
                 layout: ConnectionPageLayout, in presentation: ConnectionPresentation) -> MenuBox {
        let (effect, color) = rule.effectLabel
        let agent: AgentFleetAvatarRow? = if case .agent(let id) = rule.holder { model.agent(id) } else { nil }
        let grant = model.policies.value?.uniqueRule(for: rule.id) == rule
            ? model.inventory.value.flatMap { rule.joinedGrant(in: $0) } : nil
        let cardOrigin: String? = if rule.cardRef == nil { nil }
        else if let grant {
            "\(String(localized: .Connections.connFromCard)) · \(Date(timeIntervalSince1970: Double(grant.grantedAtMs) / 1000).formatted(.dateTime.day().month(.abbreviated)))"
        } else { String(localized: .Connections.connFromCard) }
        let excludesEmail = rule.effect == .allow && rule.action == "*" && model.policies.value?.showEmailException == true
        let ruleTitle = excludesEmail && rule.subject == .wholeAction ? String(localized: .Connections.connEveryExcept) : rule.subjectTitle
        let subject = rule.subtitle(holder: model.holderName(rule.holder), excludingEmail: excludesEmail)
        let unavailable = rule.available ? nil : String(localized: .Connections.connUnavailable)
        let reason: TroubleNote? = if case .disabled = availability, !model.isCheckingEditOperations,
                                 !model.operations.contains(.permissionsRevoke), let name = model.computerNames[presentation.key.computerID] {
            TroubleNote(ConnectionPageCopy.unavailable(name, rules: true))
        } else { availability.reason }
        func ruleCard(_ rowLayout: ConnectionPageLayout) -> MenuBox {
            let tail = rowLayout.note(effect, width: rowLayout.stacked ? rowLayout.inside : rowLayout.inside / 3, color: color)
            let content = rowLayout.pair(trailing: tail) { width in
                rowLayout.leading(rowLayout.holderIcon(rule.holder, agent: agent), width: width) { textWidth in
                    .column([rowLayout.body(ruleTitle, width: textWidth, weight: .semibold),
                             rowLayout.note(subject, width: textWidth)] +
                        [unavailable, cardOrigin].compactMap { $0 }.map { rowLayout.note($0, width: textWidth) }
                        + [reason].compactMap { $0 }.map { rowLayout.noted($0, width: textWidth) }, gap: 3)
                }
            }
            return rowLayout.padded(content).card(.paper)
        }
        guard case .available(let review) = availability else { return ruleCard(layout) }
        let action: () -> Void = { [weak self] in self?.confirmRemoval(review) }
        let canReveal = revealedRule == rule.id
        let sideBySide = canReveal && !layout.stacked && layout.width >= 290
        let buttonWidth = sideBySide ? min(104, layout.width / 3) : layout.width
        let rowLayout = sideBySide ? ConnectionPageLayout(width: layout.width - buttonWidth - 4, category: layout.category) : layout
        let card = ruleCard(rowLayout)
        let row = MenuBox(size: card.size) { [weak self] in
            let body = card.make()
            let view = ConnectionRuleSwipeRow(content: body, revealed: canReveal, actionTitle: review.button,
                description: [ruleTitle, subject, unavailable, cardOrigin, effect].compactMap { $0 }.joined(separator: ", "),
                perform: action) { [weak self] revealed in
                    guard let self, case .available = self.model.removal(of: rule, in: presentation) else { return }
                    self.revealedRule = revealed ? rule.id : nil
                    self.refresh()
                }
            view.accessibilityIdentifier = "connection-rule-\(index)"
            return view
        }
        guard canReveal else { return row }
        let title = layout.note(review.button, width: max(1, buttonWidth - 16), color: PaperPalette.paper)
        let height = sideBySide ? card.size.height : max(44, title.size.height + 16)
        let button = layout.identify(title.inset(top: (height - title.size.height) / 2,
            bottom: (height - title.size.height) / 2, width: buttonWidth, centered: true)
            .card(.init(radius: 18, fill: PaperPalette.brick, border: .hairline, shadow: nil))
            .action(review.button, perform: action), "connection-rule-remove-\(index)")
        return sideBySide ? .line([row, button], gap: 4) : .column([row, button], gap: 6, width: layout.width)
    }

    private func confirmRemoval(_ review: ConnectionRemovalReview) {
        guard presentedViewController == nil,
              case .available(let current) = model.removal(of: review.rule, in: review.presentation),
              current.revision == review.revision, current.grant == review.grant else { return }
        let grant = review.grant
        let scope = grant.scopeLabel.isEmpty || grant.scopeLabel == grant.subjectLabel
            ? grant.subjectLabel : "\(grant.subjectLabel)\n\(grant.scopeLabel)"
        let prompt = PaperConfirmationContent.Prompt(title: review.title, message: "\(scope)\n\n\(review.message)",
                                                     confirmTitle: review.button)
        let confirmation = PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [weak self] in
            guard let self else { return }
            self.revealedRule = nil
            self.model.confirmRemoval(review)
            self.refresh()
        }
        confirmation.present(from: self, animated: true)
    }
}

private final class ConnectionRuleSwipeRow: UIView {
    private let changeReveal: (Bool) -> Void

    init(content: UIView, revealed: Bool, actionTitle: String, description: String,
         perform: @escaping () -> Void, changeReveal: @escaping (Bool) -> Void) {
        self.changeReveal = changeReveal
        super.init(frame: .zero)
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(content)
        isAccessibilityElement = true
        accessibilityLabel = description
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: actionTitle) { _ in perform(); return true }]
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
        swipe.direction = revealed ? .right : .left
        addGestureRecognizer(swipe)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) { changeReveal(gesture.direction == .left) }
}
