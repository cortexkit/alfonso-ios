import SignedKit
import UIKit

final class ConnectionPage: ConnectionsPaperPage {
    private let key: ConnectionKey
    private let listing: ConnectionListing?
    private let openHistory: (ConnectionPresentation) -> Void
    private let openEntry: (ConnectionPresentation, ConnectionWire.AuditEntry) -> Void
    var revealedRule: String?
    /// The places of the app that a button below a reason can open from here.
    var places: [TroublePlace: () -> Void] = [:]
    private var renderedPresentation: ConnectionPresentation?
    private var lastSettings: (ConnectionPresentation, ConnectionWire.PolicyList)?
    private let toolRows = ConnectionToolRowCache()
    private let openCard: (String) -> Void
    /// One switch for the page's life, so that a press and its answer move it
    /// instead of replacing it.
    private let accessSwitch = UISwitch()
    private var isAtAccessCard = false
    private var leaving: Set<String> = []

    init(model: ConnectionsModel, key: ConnectionKey, listedAs: ConnectionListing? = nil,
         openHistory: @escaping (ConnectionPresentation) -> Void,
         openEntry: @escaping (ConnectionPresentation, ConnectionWire.AuditEntry) -> Void,
         openCard: @escaping (String) -> Void = { _ in },
         close: @escaping () -> Void) {
        self.key = key
        listing = listedAs
        self.openHistory = openHistory
        self.openEntry = openEntry
        self.openCard = openCard
        super.init(model: model, computerID: key.computerID, close: close)
        accessSwitch.onTintColor = PaperPalette.moss
        accessSwitch.accessibilityLabel = ConnectionPageCopy.asksForAccess
        accessSwitch.accessibilityIdentifier = "connection-access-switch"
        accessSwitch.addAction(UIAction { [weak self] _ in
            guard let self, let presentation = self.model.presentation,
                  self.model.setAskForAccess(self.accessSwitch.isOn, in: presentation) == nil else { return }
            self.refresh() // Puts the switch back.
        }, for: .valueChanged)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        model.open(connection: key, listedAs: listing)
        model.show(key, listedAs: listing)
        model.openSandbox(for: key)
        if isAtAccessCard {
            isAtAccessCard = false
            if let presentation = model.presentation { Task { [model] in await model.returnedFromAccessCard(in: presentation) } }
        }
        super.viewWillAppear(animated)
    }

    override func leave() {
        if model.selectedKey == key { model.leaveDetails() }
    }

    /// Opens the sheets that ask about "Revoke" and "Allow again". Nil until the first tap on one of them.
    var asksToRemove: PermissionAsking?

    override func refresh() {
        super.refresh()
        asksToRemove?.follow()
        guard let presentation = model.presentation, presentation.key == key else { return leaving = [] }
        // What was taken away isn't in the connection's own list any more, once that's read again.
        let removals = model.removals, over = leaving.filter { removals[$0]?.isUnderWay != true }
        leaving = Set(removals.filter(\.value.isUnderWay).keys)
        if !over.isEmpty { model.reloadPolicies(for: key) }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = ConnectionPageLayout(width: width, category: category)
        guard model.selectedKey == key else { setBar(String(localized: .Connections.connTitleAll)); return [] }
        let computer = pairedComputerName()
        guard let presentation = model.presentation, let connection = model.selectedConnection else {
            lastSettings = nil
            renderedPresentation = nil
            revealedRule = nil
            setBar(String(localized: .Connections.connTitleAll))
            return unavailable(layout)
        }
        if renderedPresentation != presentation {
            renderedPresentation = presentation
            revealedRule = nil
        }
        setBar(connection.displayTitle)
        var boxes: [MenuBox] = []
        if layout.stacked {
            boxes.append(layout.body(connection.displayTitle, weight: .semibold).combined(connection.displayTitle, traits: .header))
        }
        if let computer {
            boxes.append(layout.body(String(localized: .Connections.connOnComputer(computer: computer)), color: PaperPalette.inkSoft))
        }
        if let state = connection.stateLine(computer: computer) {
            boxes.append(layout.body(state, color: PaperPalette.warning))
        }
        if let problem = connection.problemNote(on: computer) {
            boxes.append(problem.box(.body, PaperPalette.ink, width: width, category: category, places: places) { layout.body($0) })
        }
        if let missing = connection.missingPermissionLine { boxes.append(layout.body(missing, color: PaperPalette.warning)) }
        boxes += ConnectionAccessRows(layout: layout).missing(connection, computer: computer)
        boxes += asking(layout, on: connection, in: presentation)
        if connection.kind == "local", let computer {
            boxes += ConnectionSandboxRows(layout: layout, computer: computer).section(model.sandboxState(for: presentation)) {
                [weak self] in self?.model.refreshSandbox(for: presentation)
            }
        }
        boxes += waitingTools(layout, on: connection, in: presentation)
        boxes += settings(layout, in: presentation)
        boxes += rules(layout, in: presentation)
        boxes.append(layout.heading(String(localized: .Connections.connDoneHeading)))
        boxes += ConnectionHistoryRows(layout: layout, model: model).recent(model.recent, open: { [weak self] entry in
            guard let self, self.model.accepts(presentation),
                  let current = self.model.recent.entries.first(where: { $0.id == entry.id }) else { return }
            self.openEntry(presentation, current)
        }, retry: { [weak self] in self?.model.retryRecentHistory(presentation) })
        boxes.append(layout.link(String(localized: .Connections.connSeeAll), id: "connection-see-all", enabled: model.accepts(presentation)) { [weak self] in
            guard let self, self.model.accepts(presentation) else { return }
            self.openHistory(presentation)
        }.inset(top: 8))
        return boxes
    }

    /// How the last change ended. It stands below what was changed, so that
    /// nothing moves under the finger. The result of approving tools is shown
    /// beside the tools instead.
    private func result(_ layout: ConnectionPageLayout) -> [MenuBox] {
        guard model.feedbackOperation != .connectionsToolsApprove, let feedback = model.feedback, let status = ConnectionPageCopy.feedback(
            feedback, operation: model.feedbackOperation, computer: pairedComputerName() ?? "", fonsos: model.fonsoNames) else { return [] }
        return layout.feedback(status, id: "connection", places: places, refresh: { [weak self] in self?.model.refresh() }).map { $0.inset(top: 8) }
    }

    private func asking(_ layout: ConnectionPageLayout, on connection: ConnectionWire.Connection,
                        in presentation: ConnectionPresentation) -> [MenuBox] {
        guard let isOn = model.asksForAccess(in: presentation) else { return [] }
        if accessSwitch.isOn != isOn { accessSwitch.setOn(isOn, animated: viewIfLoaded?.window != nil) }
        accessSwitch.isEnabled = model.canSetAskForAccess(in: presentation)
        let change = model.accessChanges[presentation.key].flatMap { $0.isUnderWay ? nil : $0.feedback }
        return ConnectionAccessRows(layout: layout).asking(
            isOn: isOn, request: connection.accessRequest, toggle: accessSwitch,
            feedback: change.flatMap { ConnectionPageCopy.feedback($0, operation: .connectionsAskForAccessSet,
                                                                   computer: pairedComputerName() ?? "") },
            openCard: { [weak self] id in
                self?.isAtAccessCard = true
                self?.openCard(id)
            }, refresh: { [weak self] in self?.model.refresh() })
    }

    private func waitingTools(_ layout: ConnectionPageLayout, on connection: ConnectionWire.Connection,
                              in presentation: ConnectionPresentation) -> [MenuBox] {
        let feedback = model.feedbackOperation == .connectionsToolsApprove ? model.feedback : nil
        let computer = VisibleCodes.display(pairedComputerName() ?? "")
        let rows = ConnectionToolRows(layout: layout, computer: computer, cache: toolRows)
        let approval: ConnectionToolRows.Approval = if model.offersToolApproval {
            .offered(model.toolDecision(in: presentation).map { decision in { [weak self] in _ = self?.model.submit(decision) } })
        } else if model.isCheckingEditOperations, !connection.programChanged {
            .offered(nil)
        } else {
            .onTheComputer
        }
        return rows.section(model.toolReview, waiting: connection.waitingTools, approval: approval,
                            feedback: feedback.flatMap { ConnectionPageCopy.toolFeedback($0, computer: computer) }) { [weak self] in
            self?.model.reloadTools(for: presentation.key, evenIfNoneWait: true)
        }
    }

    private func unavailable(_ layout: ConnectionPageLayout) -> [MenuBox] {
        let message: String
        let retry: Bool
        var causes: Trouble.Causes?
        switch model.detailState {
        case .loading, .ready: return [layout.spinner()]
        case .unpaired: message = unpairedMessage; retry = false
        case .missing: message = ConnectionPageCopy.missing; retry = false
        case .offline:
            message = pairedComputerName().map(ConnectionPageCopy.offline) ?? unpairedMessage
            retry = true
        case .unreadable, .unavailable:
            (message, causes, retry) = (ConnectionPageCopy.policiesFailed, model.overviews[key.computerID]?.causes, true)
        }
        let note = ConnectionPageCopy.unread(causes, pairedComputerName() ?? "", message)
        return [layout.note(note)] + (retry ? [retryRead(layout)] : [])
    }

    private func retryRead(_ layout: ConnectionPageLayout) -> MenuBox {
        layout.link(String(localized: .Connections.tryAgain), id: "connection-retry") { [weak self] in self?.model.refresh() }.inset(top: 8)
    }

    private func settings(_ layout: ConnectionPageLayout, in presentation: ConnectionPresentation) -> [MenuBox] {
        var boxes = [layout.heading(String(localized: .Connections.connWhatFonsos))]
        switch model.policies {
        case .loading:
            if let (prior, list) = lastSettings, prior == presentation, model.pending[key] != nil, !list.orderedPolicies.isEmpty {
                boxes.append(policyGroup(list, layout: layout, in: presentation))
            } else {
                boxes.append(layout.spinner())
            }
        case .failed, .unavailable:
            lastSettings = nil
            boxes += [layout.note(ConnectionPageCopy.policiesFailed), retryRead(layout)]
        case .loaded(let list):
            lastSettings = (presentation, list)
            if !list.orderedPolicies.isEmpty { boxes.append(policyGroup(list, layout: layout, in: presentation)) }
            if list.hasUnreadableRows { boxes.append(layout.note(String(localized: .Connections.connPoliciesPartial)).inset(top: 8)) }
            if !model.isCheckingEditOperations, !model.operations.contains(.policiesSet), let computer = model.computerNames[key.computerID] {
                boxes.append(layout.note(ConnectionPageCopy.unavailable(computer, rules: false)).inset(top: 8))
            }
        }
        // While a setting is saved, its own button shows that.
        if model.feedbackOperation == .policiesSet, model.feedback != .saving { boxes += result(layout) }
        return boxes
    }

    private func policyGroup(_ list: ConnectionWire.PolicyList, layout: ConnectionPageLayout,
                             in presentation: ConnectionPresentation) -> MenuBox {
        let rows = list.orderedPolicies
        let unknown = String(localized: .Connections.connUnknown)
        return layout.group(rows.enumerated().map { index, policy in
            let origin = list.policyOrigin(policy)
            let display = policy.action == "*" && origin == .unknown ? unknown : policy.settingTitle
            let saved = policy.available ? nil : String(localized: .Connections.connUnavailableAllow)
            let enabled = model.canSet(policy.action, in: presentation)
            let owner = DeviceOwnerCheck.current()
            let choices = policy.settingChoices.map { effect in
                Self.toolMenuAction(effect.title, symbol: effect == .allow ? owner.symbol : nil,
                                    attributes: policy.setting == .explicit(effect) ? .disabled : [],
                                    state: display == effect.title ? .on : .off) { [weak self] in
                    guard let self, self.model.policyRow(for: policy.action) == policy,
                          let choice = self.model.policyDecision(policy.action, effect: effect, in: presentation) else { return }
                    self.model.submit(choice)
                }
            }
            let status = layout.note(display, width: max(1, (layout.stacked ? layout.inside : layout.inside / 2) - 24), color: PaperPalette.ink)
            let busy: Bool = if case .set(let action, _) = model.pending[key]?.edit {
                action.utf8.elementsEqual(policy.action.utf8) && model.feedback != .unconfirmed
            } else { false }
            let shown = busy ? MenuBox.positioned([], width: status.size.width, height: status.size.height) : status
            let control = shown.inset(x: 12, top: max(10, (44 - status.size.height) / 2),
                                       bottom: max(10, (44 - status.size.height) / 2),
                                       width: max(44, status.size.width + 24), centered: true)
                .card(.init(radius: 18, fill: PaperPalette.card,
                            border: .init(width: 1, color: PaperPalette.inkFaint.withAlphaComponent(0.6)), shadow: nil))
                .action(policy.displayTitle, value: busy ? String(localized: .Connections.connSaving) : saved ?? display, enabled: enabled, menu: UIMenu(children: choices))
            let button = layout.identify(control, "connection-setting-\(index)")
            // The spinner takes the choice's place inside its button, so that no row
            // grows. It lies above the button, whose own content fades while it waits.
            let spinner = MenuBox.spinner(category: layout.category)
            let tail = busy ? MenuBox.positioned([(button, .zero), (spinner, CGPoint(x: (button.size.width - spinner.size.width) / 2,
                                                                                      y: (button.size.height - spinner.size.height) / 2))],
                                                 width: button.size.width, height: button.size.height) : button
            let row = layout.pair(trailing: tail) { width in
                let originLabel: String? = switch origin {
                case _ where policy.sendsEmail && policy.available: String(localized: .Connections.connMailRules)
                case .otherActions(let otherActionsEffect):
                    policy.inForce == otherActionsEffect ? String(localized: .Connections.connSameOther) : nil
                case .catalogDefault: policy.action == "*" ? nil : String(localized: .Connections.connDefault)
                case .unknown: policy.setting == .unknown || display == unknown ? nil : unknown
                case .own: saved
                }
                return .column([layout.body(policy.displayTitle, width: width, weight: .semibold)] +
                    (originLabel.map { [layout.note($0, width: width)] } ?? []), gap: 3)
            }
            return layout.padded(row, divider: index < rows.count - 1)
        })
    }

    static func toolMenuAction(_ title: String, symbol: String?, attributes: UIMenuElement.Attributes = [],
                               state: UIMenuElement.State = .off, perform: @escaping () -> Void) -> UIAction {
        let action = UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) },
                              attributes: attributes, state: state) { _ in perform() }
        action.accessibilityLabel = VerificationWords.accessibilityLabel(for: title, symbol: symbol)
        return action
    }

    private func rules(_ layout: ConnectionPageLayout, in presentation: ConnectionPresentation) -> [MenuBox] {
        var boxes = [layout.heading(String(localized: .Connections.connRulesHeading))]
        if let list = model.policies.value {
            if list.showEmailException {
                boxes.append(layout.note(String(localized: .Connections.connMailApart)))
            } else if list.rules.isEmpty, list.isComplete {
                boxes.append(layout.note(String(localized: .Connections.connNoRules)))
            }
            let removals = model.accepts(presentation) ? model.removals : [:]
            for (index, rule) in list.rules.enumerated() {
                boxes.append(ruleRow(rule, index: index, removal: removals[rule.id], layout: layout, in: presentation).inset(top: index == 0 ? 0 : 8))
            }
            if (list.rulesOmitted ?? 0) > 0 { boxes.append(layout.note(String(localized: .Connections.connRulesNotAll)).inset(top: 8)) }
            if !model.isCheckingEditOperations, !model.operations.contains(.rulesAdd), let computer = model.computerNames[key.computerID] {
                boxes.append(layout.note(ConnectionPageCopy.unavailable(computer, rules: true)).inset(top: 8))
            }
        }
        if model.feedbackOperation != .policiesSet { boxes += result(layout) }
        boxes.append(layout.link(String(localized: .Connections.connOpenRuleSheet), symbol: "plus", id: "connection-add-rule",
                                 enabled: !model.addActions.isEmpty && model.canEdit(.rulesAdd, in: presentation)) { [weak self] in
            self?.showRuleDraft(in: presentation)
        }.inset(top: 10))
        return boxes
    }

    private func showRuleDraft(in presentation: ConnectionPresentation) {
        guard presentedViewController == nil, !model.addActions.isEmpty, model.canEdit(.rulesAdd, in: presentation),
              let id = model.openRuleDraft(presentation) else { return }
        let sheet = ConnectionRuleSheet(model: model, draftID: id)
        PaperSheetStyle.apply(to: sheet)
        present(sheet, animated: true)
    }
}
