import SignedKit
import UIKit

extension ConnectionPage {
    func ruleRow(_ rule: ConnectionWire.Rule, index: Int, removal: PermissionRules.Removable?,
                 layout: ConnectionPageLayout, in presentation: ConnectionPresentation) -> MenuBox {
        let (effect, color) = rule.effectLabel
        let agent: AgentFleetAvatarRow? = if case .agent(let id) = rule.holder { model.agent(id) } else { nil }
        let cardOrigin = rule.cardRef == nil ? nil : String(localized: .Connections.connFromCard)
        let excludesEmail = rule.effect == .allow && rule.action == "*" && model.policies.value?.showEmailException == true
        let ruleTitle = excludesEmail && rule.subject == .wholeAction ? String(localized: .Connections.connEveryExcept) : rule.subjectTitle
        let subject = rule.subtitle(holder: model.holderName(rule.holder), excludingEmail: excludesEmail)
        let unavailable = rule.available ? nil : String(localized: .Connections.connUnavailable)
        let reason: String? = switch removal {
        case .underway, .removed: String(localized: .Permissions.permRuleChecking)
        case .pending: String(localized: rule.effect == .deny ? .Permissions.permRefusalRemovalPending : .Permissions.permRemovalPending)
        case .offered, .notOffered, .other, nil:
            if !model.isCheckingEditOperations, !model.operations.contains(.permissionsRevoke), let name = model.computerNames[presentation.key.computerID] {
                ConnectionPageCopy.unavailable(name, rules: true)
            } else { nil }
        }
        func ruleCard(_ rowLayout: ConnectionPageLayout) -> MenuBox {
            let tail = rowLayout.note(effect, width: rowLayout.stacked ? rowLayout.inside : rowLayout.inside / 3, color: color)
            let content = rowLayout.pair(trailing: tail) { width in
                rowLayout.leading(rowLayout.holderIcon(rule.holder, agent: agent), width: width) { textWidth in
                    .column([rowLayout.body(ruleTitle, width: textWidth, weight: .semibold),
                             rowLayout.note(subject, width: textWidth)] +
                        [unavailable, cardOrigin, reason].compactMap { $0 }.map { rowLayout.note($0, width: textWidth) }, gap: 3)
                }
            }
            return rowLayout.padded(content).card(.paper)
        }
        guard case .offered? = removal, model.operations.contains(.permissionsRevoke) else { return ruleCard(layout) }
        let remove = String(localized: rule.effect == .deny ? .Permissions.permRemove : .Permissions.permRevokeAction)
        let action: () -> Void = { [weak self] in self?.askToRemove(rule, in: presentation) }
        let canReveal = revealedRule == rule.id
        let sideBySide = canReveal && !layout.stacked && layout.width >= 290
        let buttonWidth = sideBySide ? min(104, layout.width / 3) : layout.width
        let rowLayout = sideBySide ? ConnectionPageLayout(width: layout.width - buttonWidth - 4, category: layout.category) : layout
        let card = ruleCard(rowLayout)
        let row = MenuBox(size: card.size) { [weak self] in
            let body = card.make()
            let view = ConnectionRuleSwipeRow(content: body, revealed: canReveal, actionTitle: remove,
                description: [ruleTitle, subject, unavailable, cardOrigin, effect].compactMap { $0 }.joined(separator: ", "),
                perform: action) { [weak self] revealed in
                    guard let self, case .offered? = self.model.removals[rule.id] else { return }
                    self.revealedRule = revealed ? rule.id : nil
                    self.refresh()
                }
            view.accessibilityIdentifier = "connection-rule-\(index)"
            return view
        }
        guard canReveal else { return row }
        let title = layout.note(remove, width: max(1, buttonWidth - 16), color: PaperPalette.paper)
        let height = sideBySide ? card.size.height : max(44, title.size.height + 16)
        let button = layout.identify(title.inset(top: (height - title.size.height) / 2,
            bottom: (height - title.size.height) / 2, width: buttonWidth, centered: true)
            .card(.init(radius: 18, fill: PaperPalette.brick, border: .hairline, shadow: nil))
            .action(remove, perform: action), "connection-rule-remove-\(index)")
        return sideBySide ? .line([row, button], gap: 4) : .column([row, button], gap: 6, width: layout.width)
    }

    /// The sheet of the Permissions page, which lists the same rule.
    private func askToRemove(_ rule: ConnectionWire.Rule, in presentation: ConnectionPresentation) {
        guard presentedViewController == nil, let driver = model.askToRemove(rule, in: presentation) else { return }
        revealedRule = nil
        let asking = asksToRemove ?? PermissionAsking(on: self, driver: driver)
        asksToRemove = asking
        asking.open()
        refresh()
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
