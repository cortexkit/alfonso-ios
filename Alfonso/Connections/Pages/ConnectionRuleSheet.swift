import AvatarKit
import SignedKit
import UIKit

final class ConnectionRuleSheet: MenuScrollPage, GuardedPageDismissal {
    private let model: ConnectionsModel
    private let draftID: UUID
    private let input = UITextField()
    private let keyboardEdge = UIView()
    private var switchMessage: String?
    private var submitted: ConnectionRuleDraft?
    private var preparation: Task<Void, Never>?
    private var preparationMessage: String?
    private var localScope: String?
    private var seenShared: [ConnectionWire.RuleAdd] = []
    /// The rule of which the sheet has said that it counts on this computer only. Pressing Add again takes it like that.
    private var seenLocal: ConnectionWire.RuleAdd?
    private var isDismissing = false
    private var avatarRequests: [AvatarRenderer.Request] = []
    private lazy var unsaved = UnsavedForm(self) { [weak self] in self?.holdsInput == true }

    init(model: ConnectionsModel, draftID: UUID) {
        self.model = model
        self.draftID = draftID
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var sides: CGFloat { 20 }
    override var bottomPadding: CGFloat { 20 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.keyboardDismissMode = .interactive
        input.accessibilityIdentifier = "connection-rule-input"
        input.autocapitalizationType = .none
        input.autocorrectionType = .no
        input.spellCheckingType = .no
        input.smartDashesType = .no
        input.smartQuotesType = .no
        input.clearButtonMode = .whileEditing
        input.addAction(UIAction { [weak self] _ in self?.inputChanged() }, for: .editingChanged)
        input.addAction(UIAction { [weak self] _ in self?.input.resignFirstResponder() }, for: .editingDidEndOnExit)
        keyboardEdge.isHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        let edge = keyboardEdge.frame.minY
        let bottom = edge > content.minY ? min(content.maxY, edge) : content.maxY
        let width = min(content.width, 600)
        return CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: bottom - content.minY)
    }

    override func viewDidLayoutSubviews() {
        let height = scroll.bounds.height
        super.viewDidLayoutSubviews()
        if input.isFirstResponder, scroll.bounds.height < height {
            scroll.scrollRectToVisible(input.convert(input.bounds.insetBy(dx: 0, dy: -12), to: scroll), animated: false)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update()
    }

    func attemptedGuardedDismissal() { unsaved.close() }

    /// Nothing is lost once the rule is on its way.
    private var holdsInput: Bool {
        guard !isClosing, let draft = model.draft, draft.id == draftID, submissionFeedback != .saving, submissionFeedback != .checking
        else { return false }
        return draft.who != nil || !draft.trimmedInput.isEmpty || draft.effect != .allow
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            preparation?.cancel()
            model.closeRuleDraft(draftID)
        }
    }

    private var submissionFeedback: ConnectionMutationFeedback? {
        submitted != nil && model.feedbackOperation == .rulesAdd ? model.feedback : nil
    }

    private var didSave: Bool {
        let feedback = submissionFeedback
        return feedback == .saved || feedback == .savedRefreshUnavailable
    }

    private var isClosing: Bool { isDismissing || isBeingDismissed || didSave }

    private var canSubmit: Bool {
        !isClosing && preparation == nil && submissionFeedback != .unchanged && model.canAdd(in: draftID)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = ConnectionPageLayout(width: width, category: category)
        unsaved.update()
        guard let draft = model.draft, draft.id == draftID, model.presentation == draft.presentation else {
            scheduleDismiss()
            return [header(layout)]
        }
        let sent = submissionFeedback
        let refusedEmail = if case .failed("email_rule_required", _, _)? = sent { sent } else { nil as ConnectionMutationFeedback? }
        let current = draft.requiresAccount ? refusedEmail ?? .failed(code: "email_rule_required", field: nil) : sent
        if didSave { scheduleDismiss() }
        let enabled = !isClosing && model.canEdit(.rulesAdd, in: draft.presentation)
        let computer = model.computerNames[draft.presentation.key.computerID]
        let status = current.flatMap { result in
            ConnectionPageCopy.feedback(result, operation: .rulesAdd, computer: computer ?? "", draft: submitted, fonsos: model.fonsoNames)
        }
        let choices = model.addActions
        warmMenuAvatars()
        let selected = draft.needsActionSelection ? nil : choices.first { $0.action == draft.action }
        var boxes = [header(layout, busy: current == .saving || current == .checking)]
        if let connection = model.selectedConnection {
            boxes.append(layout.body(connection.displayTitle, weight: .semibold))
        }
        if let computer { boxes.append(layout.body(String(localized: .Connections.connOnComputer(computer: computer)), color: PaperPalette.inkSoft)) }
        boxes.append(effectChoices(draft.effect, layout: layout, enabled: enabled).inset(top: 8))
        boxes += [layout.heading(String(localized: .Connections.connLabelWho), top: 16), whoMenu(draft, layout: layout, enabled: enabled)]
        boxes += [layout.heading(String(localized: .Connections.connLabelWhat), top: 16), actionMenu(selected: selected, choices: choices, layout: layout, enabled: enabled)]
        let supported = selected?.supportedTargetKinds ?? []
        if draft.kind != nil || !supported.isEmpty {
            boxes.append(layout.heading(String(localized: .Connections.connLabelTo), top: 16))
            if supported.count > 1 || draft.needsKindSelection && !supported.isEmpty {
                boxes.append(kindMenu(draft, choices: supported, layout: layout, enabled: enabled))
            }
            if let kind = draft.kind {
                if supported.count > 1 { boxes.append(.empty(8)) }
                boxes.append(inputRow(draft, kind: kind, layout: layout, enabled: enabled).retainingView(for: "rule-input-row"))
                if let status, status.underField { boxes.append(layout.noted(status.note, color: PaperPalette.brick).inset(top: 6)) }
                boxes.append(domainRow(draft, kind: kind, layout: layout, enabled: enabled && draft.canUseDomain))
            }
        }
        if let switchMessage { boxes.append(layout.note(switchMessage, color: PaperPalette.warning).inset(top: 6)) }
        boxes.append(layout.heading(String(localized: .Connections.connRuleHeading), top: 16))
        if let preview = model.rulePreview(for: draftID) { boxes.append(layout.body(preview)) }
        else if draft.who == nil { boxes.append(layout.body(String(localized: .Connections.connMissingWho), color: PaperPalette.inkSoft)) }
        else if selected == nil { boxes.append(layout.body(String(localized: .Connections.connChooseAction), color: PaperPalette.inkSoft)) }
        // A refusal about the typed value is shown under the field instead, so it isn't repeated here.
        if let status, !status.underField {
            boxes += layout.feedback(status, id: "connection-rule-feedback", refresh: { [weak self] in self?.model.refresh() })
                .map { $0.inset(top: 8) }
        }
        if preparation != nil { boxes.append(layout.note(PermissionSigningWords.reading).inset(top: 8)) }
        if let preparationMessage { boxes.append(layout.note(preparationMessage, color: PaperPalette.brick).inset(top: 8)) }
        if let localScope { boxes.append(layout.note(localScope).inset(top: 8)) }
        if !model.isCheckingEditOperations, !model.operations.contains(.rulesAdd), let computer {
            boxes.append(layout.note(ConnectionPageCopy.unavailable(computer, rules: true)).inset(top: 8))
        }
        boxes.append(addButton(layout, enabled: canSubmit).inset(top: 16))
        if !draft.requiresAccount, let owner = model.ruleOwnerCheck(in: draftID) {
            let check = MenuBox.icon(owner.symbol, size: 15)
            let note = layout.note(VerificationWords.title, width: max(1, width - check.size.width - 6))
            boxes.append(MenuBox.line([check, note], gap: 6).inset(top: 6, width: width, centered: true))
        }
        return boxes
    }

    private func header(_ layout: ConnectionPageLayout, busy: Bool = false) -> MenuBox {
        let close = PaperSheetBarView.Action(title: busy ? String(localized: .Connections.verifyClose) : String(localized: .Connections.cancel), symbol: "xmark") { [weak self] in self?.unsaved.close() }
        let width = layout.width
        let height = PaperSheetBarView.height(title: String(localized: .Connections.connSheetTitle), width: width, category: layout.category, trailing: close)
        return MenuBox(size: CGSize(width: width, height: height)) {
            let header = PaperSheetBarView(title: String(localized: .Connections.connSheetTitle), trailing: close)
            header.hairline.isHidden = true
            return header
        }
    }

    private func effectChoices(_ effect: ConnectionWire.RuleEffect, layout: ConnectionPageLayout, enabled: Bool) -> MenuBox {
        let stacked = layout.stacked
        let width = stacked ? layout.width : (layout.width - 6) / 2
        let options: [(ConnectionWire.RuleEffect, String)] = [(.allow, String(localized: .Connections.connEffectAllow)), (.deny, String(localized: .Connections.connDenyChoice))]
        let boxes = options.map { choice, title in
            let style = PaperButton.Style(kind: effect == choice ? .primary : .quiet)
            let height = max(44, PaperButton.size(for: title, width: width, category: layout.category, style: style).height)
            return MenuBox(size: CGSize(width: width, height: height)) { [weak self] in
                let button = PaperButton(title, style: style) { [weak self] in
                    self?.edit { $0.chooseRuleEffect(choice, in: $1) }
                }
                if effect == choice { button.accessibilityTraits.insert(.selected) }
                button.isEnabled = enabled
                button.accessibilityIdentifier = choice == .allow ? "connection-rule-allow" : "connection-rule-deny"
                return button
            }
        }
        return stacked ? .column(boxes, gap: 6, width: layout.width) : .line(boxes, gap: 6)
    }

    private func chooser(_ title: String, caption: String, options: [UIAction], id: String,
                         layout: ConnectionPageLayout, enabled: Bool, placeholder: Bool) -> MenuBox {
        let arrow = MenuBox.icon("chevron.up.chevron.down", size: 12)
        let row = layout.pair(trailing: arrow) { width in
            layout.body(title, width: width, color: placeholder ? PaperPalette.inkSoft : PaperPalette.ink)
        }
        return layout.identify(layout.padded(row).card(.paper).action(caption, value: title, enabled: enabled && !options.isEmpty,
                                                                       menu: UIMenu(children: options)), id)
    }

    private func whoMenu(_ draft: ConnectionRuleDraft, layout: ConnectionPageLayout, enabled: Bool) -> MenuBox {
        func holder(_ choice: ConnectionWire.AddHolder) -> ConnectionWire.Holder {
            switch choice {
            case .agent(let id): .agent(id)
            case .anyLocal: .anyLocal
            }
        }
        let options = model.whoChoices.map { choice in
            let image: UIImage? = if case .agent(let id) = choice, let request = avatarRequest(model.agent(id)?.displayAvatar) {
                AvatarRenderer.shared.image(request)?.withRenderingMode(.alwaysOriginal) ?? UIImage(systemName: "person")
            } else { UIImage(systemName: "person.2") }
            return UIAction(title: model.holderName(holder(choice)), image: image, state: draft.who == choice ? .on : .off) { [weak self] _ in
                self?.edit { $0.chooseWho(choice, in: $1) }
            }
        }
        let title = draft.who.map { model.holderName(holder($0)) } ?? String(localized: .Connections.connChooseFonso)
        return chooser(title, caption: String(localized: .Connections.connLabelWho), options: options, id: "connection-rule-who", layout: layout, enabled: enabled,
                       placeholder: draft.who == nil)
    }

    private func actionMenu(selected: ConnectionWire.Policy?, choices: [ConnectionWire.Policy],
                            layout: ConnectionPageLayout, enabled: Bool) -> MenuBox {
        let excludingEmail = model.draft?.effect == .allow && model.policies.value?.showEmailException == true
        let options = choices.map { policy in
            UIAction(title: policy.addTitle(excludingEmail: excludingEmail), state: selected == policy ? .on : .off) { [weak self] _ in
                self?.switchChoice { $0.chooseAction(policy.action, in: $1) }
            }
        }
        return chooser(selected?.addTitle(excludingEmail: excludingEmail) ?? String(localized: .Connections.connChooseAction), caption: String(localized: .Connections.connLabelWhat), options: options, id: "connection-rule-what",
                       layout: layout, enabled: enabled, placeholder: selected == nil)
    }

    private func kindMenu(_ draft: ConnectionRuleDraft, choices: [ConnectionWire.TargetKind],
                          layout: ConnectionPageLayout, enabled: Bool) -> MenuBox {
        let options = choices.map { kind in
            UIAction(title: kind.fieldTitle, state: draft.kind == kind && !draft.needsKindSelection ? .on : .off) { [weak self] _ in
                self?.switchChoice { $0.chooseTargetKind(kind, in: $1) }
            }
        }
        return chooser(draft.kind?.fieldTitle ?? choices[0].fieldTitle, caption: String(localized: .Connections.connLabelTo), options: options, id: "connection-rule-kind",
                       layout: layout, enabled: enabled, placeholder: draft.needsKindSelection)
    }

    private func inputRow(_ draft: ConnectionRuleDraft, kind: ConnectionWire.TargetKind, layout: ConnectionPageLayout,
                          enabled: Bool) -> MenuBox {
        let font = PaperText.font(.body, category: layout.category)
        input.font = font
        input.textColor = PaperPalette.ink
        input.placeholder = kind.fieldTitle
        input.accessibilityLabel = kind.fieldTitle
        input.isEnabled = enabled
        if input.text != draft.input { input.text = draft.input }
        let keyboard: UIKeyboardType = kind == .email && !draft.domain ? .emailAddress : .URL
        if input.keyboardType != keyboard {
            input.keyboardType = keyboard
            if input.isFirstResponder { input.reloadInputViews() }
        }
        return MenuBox(size: CGSize(width: layout.width, height: max(50, ceil(font.lineHeight) + 26))) { [input] in
            PaperSurface(style: .paper, content: input, insets: UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16))
        }
    }

    private func domainRow(_ draft: ConnectionRuleDraft, kind: ConnectionWire.TargetKind, layout: ConnectionPageLayout,
                           enabled: Bool) -> MenuBox {
        let control = MenuBox(size: CGSize(width: 56, height: 44)) { [weak self] in
            let toggle = UISwitch()
            toggle.setOn(draft.domain && draft.canUseDomain, animated: false)
            toggle.isEnabled = enabled
            toggle.accessibilityLabel = kind.domainTitle
            toggle.accessibilityIdentifier = "connection-rule-domain"
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                self?.edit { $0.chooseDomain(toggle.isOn, in: $1) }
            }, for: .valueChanged)
            return toggle
        }
        return layout.padded(layout.pair(trailing: control) { width in
            let label = layout.body(kind.domainTitle, width: width)
            return MenuBox(size: label.size) {
                let view = label.make()
                view.accessibilityElementsHidden = true
                return view
            }
        })
    }

    private func addButton(_ layout: ConnectionPageLayout, enabled: Bool) -> MenuBox {
        let style = PaperButton.Style(kind: .primary)
        let height = max(44, PaperButton.size(for: String(localized: .Connections.connRuleSubmit), width: layout.width, category: layout.category, style: style).height)
        return MenuBox(size: CGSize(width: layout.width, height: height)) { [weak self] in
            let button = PaperButton(String(localized: .Connections.connRuleSubmit), style: style) { [weak self] in self?.submit() }
            button.isEnabled = enabled
            button.accessibilityIdentifier = "connection-rule-submit"
            return button
        }
    }

    private func inputChanged() {
        let text = input.text ?? ""
        edit { $0.updateRuleInput(text, in: $1) }
    }

    private func edit(_ change: (ConnectionsModel, UUID) -> Void) {
        guard !isClosing, let draft = model.draft, draft.id == draftID, model.canEdit(.rulesAdd, in: draft.presentation) else { return }
        let priorRequest = model.addRequest(for: draftID)
        switchMessage = nil
        change(model, draftID)
        // Reselecting a choice or changing only trimmed whitespace does not change the rule.
        if model.addRequest(for: draftID) != priorRequest {
            submitted = nil
            preparationMessage = nil
            localScope = nil
        }
        refresh()
    }

    private func switchChoice(_ select: (ConnectionsModel, UUID) -> ConnectionDraftSwitch) {
        edit { model, id in switchMessage = select(model, id).message }
    }

    private func submit() {
        guard canSubmit, let draft = model.draft, let decision = model.ruleDecision(in: draftID) else { return }
        switchMessage = nil
        input.resignFirstResponder()
        guard decision.request.effect == .allow else {
            if model.submit(decision) { submitted = draft; refresh() }
            return
        }
        guard let computer = model.source(for: decision.presentation.key) else { return }
        submitted = nil
        preparationMessage = nil
        if seenLocal != decision.request { localScope = nil }
        let phone = model.ruleSigningPhone
        preparation = Task { [weak self] in
            let reading = await ConnectionRuleSigning.read(decision, on: computer, phone: phone)
            guard !Task.isCancelled, let self else { return }
            preparation = nil
            guard !isClosing, viewIfLoaded?.window != nil, model.isCurrentRule(decision) else {
                preparationMessage = ConnectionRuleSigning.notAdded(PermissionSigningWords.changed)
                return refresh()
            }
            apply(reading, to: decision, draft: draft, on: computer)
        }
        refresh()
    }

    private func apply(_ read: ConnectionRuleSigning.Reading, to decision: ConnectionRuleDecision,
                       draft: ConnectionRuleDraft, on computer: PermissionsComputer) {
        switch read {
        case .local(let reason, let fromMs):
            if seenShared.contains(decision.request) {
                preparationMessage = ConnectionRuleSigning.notAdded(PermissionSigningWords.changed)
            } else {
                localScope = Self.localScopeLine(reason, fromMs: fromMs, now: model.ruleSigningPhone.now())
                // The person reads this before the rule exists, and decides with it.
                guard localScope == nil || seenLocal == decision.request else {
                    seenLocal = decision.request
                    UIAccessibility.post(notification: .announcement, argument: localScope)
                    break
                }
                if model.submit(decision) { submitted = draft }
            }
        case .shared(let access):
            let signing = ConnectionRuleSigning(decision, on: computer, model: model)
            signing.review(access)
            guard signing.stage == .ready else {
                preparationMessage = ConnectionRuleSigning.notAdded(PermissionSigningWords.unreadable)
                return refresh()
            }
            seenShared.append(decision.request)
            signing.onClose = { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
            model.mutationFeedback[decision.presentation.key] = nil
            submitted = draft
            PermissionSigningSheet(signing, names: { [weak model] in
                .init(names: model?.computerNames ?? [:], machineIDs: model?.ruleSigningPhone.machineIDs() ?? [:])
            }, unnamedComputer: String(localized: .Connections.connWhoOtherComputer)).present(from: self)
        case .refused(let error):
            submitted = draft
            model.ruleSigningFinished(.refused(error), for: decision)
        case .unreadable:
            preparationMessage = ConnectionRuleSigning.notAdded(PermissionSigningWords.unreadable)
        case .timedOut:
            preparationMessage = ConnectionRuleSigning.notAdded(PermissionSigningWords.notReached(computer.name))
        }
        refresh()
    }

    static func localScopeLine(_ reason: RuleAccess.OnlyHereReason?, fromMs: Int64?, now: Date) -> String? {
        guard reason != .thisComputerOnly else { return nil }
        if let fromMs {
            let time = Date(timeIntervalSince1970: ceil(Double(fromMs) / 60_000) * 60)
            return String(localized: .Connections.connRuleOnlyHereFrom(time: SentenceValues(now: now).moment(time)))
        }
        return reason == .staysHere ? String(localized: .Connections.connRuleOnlyHere) : nil
    }

    private func scheduleDismiss() {
        guard !isDismissing, presentedViewController == nil else { return }
        isDismissing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.model.closeRuleDraft(self.draftID)
            self.dismiss(animated: true)
        }
    }

    private func avatarRequest(_ avatar: ResolvedAgentAvatar?) -> AvatarRenderer.Request? {
        guard let avatar else { return nil }
        return .init(avatar: avatar, size: CGSize(width: 28, height: 28),
                     scale: max(1, traitCollection.displayScale), mood: .neutral, withoutGroundShadow: false)
    }

    private func warmMenuAvatars() {
        let requests = (model.roster.value ?? []).compactMap { avatarRequest($0.displayAvatar) }
        guard avatarRequests != requests else { return }
        avatarRequests = requests
        Task { @MainActor [weak self] in
            await AvatarRenderer.shared.prepare(requests)
            self?.refresh()
        }
    }
}
