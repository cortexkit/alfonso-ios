import UIKit

/// What the person opened or closed on the Flows tab. Headings start open, the kinds under Available start
/// closed, and each flow starts folded; each choice is independent of the others and survives a redraw.
struct ConfigurationFlowsState {
    var closedSections = Set<String>()
    var openGroups = Set<String>()
    var openCopies = Set<String>()
}

extension ConfigurationPage {
    typealias Facts = ConfigurationFlowFacts

    /// The facts the Flows tab shows now.
    func flowFacts(now: Date = .now) -> Facts {
        Facts(.init(agentID: model.agent?.id ?? "", agentDisplayName: displayName, snapshot: model.snapshot,
                    personaTitle: model.agent?.persona, flows: flows?.phase, copies: flows?.flows ?? [],
                    lastReadFailed: flows?.lastReadFailed ?? false, membershipUnavailable: flows?.membershipUnavailable ?? false,
                    templates: model.flowTemplates, computerName: model.agent?.computer,
                    dates: FlowDateText(now: now, zoneID: flowZoneID()), now: now,
                    agentName: { [weak self] in self?.flowAgentName($0) }))
    }

    /// An agent's name: this Alfonso's own, or one the phone's directory knows.
    func flowAgentName(_ id: String) -> String? {
        if id == model.agent?.id { return model.agent?.name }
        return AgentCreatureDirectory.shared.entry(agentID: id)?.name
    }

    /// The creature of a Fonso the tab names. This page's own Fonso is pictured at the top, so its name stands alone.
    func otherFlowCreature(_ id: String) -> UIImage? {
        id == model.agent?.id ? nil : AgentCreatureDirectory.creature(of: id)
    }

    func flowsContent() -> [UIView] {
        let facts = flowFacts()
        var parts: [UIView] = []
        if facts.reading != .notRead { parts.append(activeFlows(facts)) }
        if !facts.notActive.isEmpty {
            parts.append(flowSection("not-active", String(localized: .Configuration.makeupNotActive), count: facts.hasCompleteList ? facts.notActive.count : nil,
                                     rows: [V.card(facts.notActive.map(flowCopy))]))
        }
        if !facts.readyToAdd.isEmpty {
            parts.append(flowSection("ready", String(localized: .Configuration.makeupReady), count: facts.readyToAdd.count,
                                     rows: [V.card(facts.readyToAdd.flatMap { flowSetting($0, lines: [$0.purpose ?? model.flowTemplates[$0.package]?.purpose]) })]))
        }
        if !facts.available.isEmpty {
            let total = facts.available.reduce(0) { $0 + $1.settings.count }
            parts.append(flowSection("available", String(localized: .Configuration.makeupAvailableTo(name: fonsoName)), count: total,
                                     rows: [V.card(facts.available.flatMap(flowGroup))]))
        } else if model.snapshot != nil && facts.readyToAdd.isEmpty {
            parts.append(V.paragraph(String(localized: .Configuration.makeupNoFlowSettings)))
        }
        return parts
    }

    // MARK: Copies

    private func activeFlows(_ facts: Facts) -> UIView {
        var rows: [UIView] = []
        let computer = model.agent?.computer
        switch facts.reading {
        case .notRead: break
        case .unread(failed: false): rows.append(V.paragraph(String(localized: .Configuration.makeupReadingFlows)))
        case .unread(failed: true): rows += [V.paragraph(String(localized: .Configuration.makeupFlowsNotRead)), retryFlows()]
        case .unavailable: rows.append(V.paragraph(String(localized: .Configuration.makeupFlowsNotShared(computer: computer))))
        case let .read(stale, incomplete):
            if !facts.active.isEmpty { rows.append(V.card(facts.active.map(flowCopy))) }
            if !incomplete && facts.active.isEmpty && facts.notActive.isEmpty { rows.append(V.paragraph(String(localized: .Configuration.makeupNoFlows))) }
            if incomplete { rows.append(V.paragraph(FlowsPage.membershipNote(computerName: model.agent?.computer))) }
            if stale { rows += [V.paragraph(String(localized: .Configuration.makeupFlowsOld)), retryFlows()] }
        }
        // The count waits for a list: an unread or refused list isn't an empty one.
        let count = facts.hasCompleteList ? facts.active.count : nil
        return flowSection("active", String(localized: .Configuration.makeupActiveFor(name: fonsoName)), count: count, rows: rows)
    }

    private func retryFlows() -> UIView {
        let button = V.button(String(localized: .Configuration.tryAgain), primary: false) { [weak self] in
            guard let flows = self?.flows else { return }
            Task { await flows.refresh() }
        }
        let line = V.stack([button, UIView()], axis: .horizontal)
        return V.inset(line, .init(top: 0, left: 14, bottom: 6, right: 14))
    }

    private func flowCopy(_ copy: Facts.Copy) -> UIView {
        let open = flowsState.openCopies.contains(copy.id)
        let header = V.flowCopyHeader(copy, open: open, creature: otherFlowCreature) { [weak self] in
            guard let self else { return }
            if flowsState.openCopies.remove(copy.id) == nil { flowsState.openCopies.insert(copy.id) }
            fill(.flows)
        }
        guard open else { return header }
        var facts: [UIView] = []
        if let purpose = copy.purpose { facts.append(V.flowFact(String(localized: .Configuration.makeupFlowDoes), purpose)) }
        if let version = copy.currentVersion {
            facts.append(V.flowFact(String(localized: .Configuration.makeupFlowVersion), "\(version)", update: copy.update))
        } else if let update = copy.update {
            facts.append(V.flowFact(String(localized: .Configuration.makeupFlowUpdate), nil, update: update))
        }
        if let schedule = copy.schedule { facts.append(V.flowFact(String(localized: .Configuration.pkgRuns), schedule)) }
        if let stops = copy.stops { facts.append(V.flowFact(String(localized: .Configuration.flowStops), stops)) }
        if let expires = copy.expires { facts.append(V.flowFact(String(localized: .Configuration.makeupFlowExpires), expires)) }
        facts.append(V.flowFact(String(localized: .Configuration.makeupFlowLastRun), copy.lastRun, color: copy.lastRunFailed ? PaperPalette.brick : PaperPalette.ink))
        if copy.flow.projected != true {
            facts.append(V.link(String(localized: .Configuration.makeupFlowDetails)) { [weak self] in self?.presentFlowDetails(copy.flow) })
        }
        let body = V.stack(facts, gap: 8)
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        return V.stack([header, V.inset(body, .init(top: 0, left: large ? 14 : 58, bottom: 8, right: 14))])
    }

    /// Whether a staged or unconfirmed settings change could still alter this copy: a save or its check is
    /// running, or the template the copy names has a change waiting.
    func flowChangePending(_ flow: FlowSummary) -> Bool {
        guard model.takesEdits else { return true }
        guard let template = flow.template else { return false }
        let key = Wire.ItemKey(kind: .flow, id: template)
        return model.draft.items[key] != nil || model.isWaitingForFlowSetup(key)
    }

    /// Opens the same page the menu's Flows list opens. It doesn't link back to these settings, which are
    /// already behind it.
    func presentFlowDetails(_ flow: FlowSummary) {
        guard flow.projected != true, let flows, presentedViewController == nil, view.window != nil else { return }
        let name: (String) -> String? = { [weak self] in self?.flowAgentName($0) }
        let agentID = model.agent?.id ?? ""
        // A settings change that is still on its way could alter the copy, so its page has no buttons until then.
        let changes = !flowChangePending(flow)
        let uninstall: (() async -> FlowUninstallOutcome)? = changes ? { await flows.uninstall(flowID: flow.flowId) } : nil
        let sheet = FlowSheet(flow: flow, audience: FlowPresentation.agentAudience(of: flow, agentID: agentID, agentName: name),
                              computerName: model.agent?.computer, showsComputer: false, ownerName: flow.owner.flatMap(name),
                              agentName: name, creature: { AgentCreatureDirectory.creature(of: $0) },
                              template: flow.displayTemplateKey.flatMap { model.flowTemplates[$0] },
                              zoneID: flowZoneID, showsClose: true,
                              loadDetails: { try await flows.details(flowID: flow.flowId) }, uninstall: uninstall)
        if changes { sheet.controls = flows.controls(flowID: flow.flowId) }
        PaperSheetStyle.apply(to: sheet)
        present(sheet, animated: true)
    }

    // MARK: Settings

    private func flowGroup(_ group: Facts.Group) -> [UIView] {
        let id = group.kind.rawValue
        let open = flowsState.openGroups.contains(id)
        let (title, hint): (String, String?) = switch group.kind {
        case .automatic: (String(localized: .Configuration.makeupAutomatic), W.automaticFlows(fonsoName))
        case .onDemand: (String(localized: .Configuration.makeupOnDemand), W.onDemandFlows(fonsoName))
        case .other: (String(localized: .Configuration.makeupOtherFlows), nil)
        }
        let header = V.flowGroupHeader(title, count: group.settings.count, hint: hint,
                                       active: group.active.map(W.active), open: open) { [weak self] in
            guard let self else { return }
            if flowsState.openGroups.remove(id) == nil { flowsState.openGroups.insert(id) }
            fill(.flows)
        }
        guard open else { return [header] }
        return [header] + group.settings.flatMap { setting in
            let package = setting.item.title.isEmpty || setting.item.title == setting.item.package ? nil : setting.item.package
            return flowSetting(setting.item, lines: [package], value: setting.active.map(W.active))
        }
    }

    /// One flow setting with its check box or lock. It can change only where the settings allow, and not while
    /// the computer is out of reach, a save is running, or its turn-on is still waiting for setup.
    private func flowSetting(_ item: Wire.Flow, lines: [String?], value: String? = nil) -> [UIView] {
        let edit = model.draft.items[item.key]
        let on = edit?.checked ?? item.checked
        let canEdit = item.editable && !model.readOnly && !model.unreachable && model.takesEdits
            && !model.isWaitingForFlowSetup(item.key)
        let module = item.requires?.modules.last
        let state = item.state == "needs_setup" ? String(localized: .Configuration.makeupNeedsSetup) : W.moduleState(item.state, module: module, computer: model.computer)
        // An older, off copy doesn't have the lock to mark it as mandatory.
        let showNeed = item.need.flatMap(Wire.Need.init(rawValue:)) == nil || (item.mandatory && !item.switchLocked)
        let need = showNeed ? W.need(item.need) : nil
        var rows = [V.row(item.title.isEmpty ? item.package : item.title, lines: (lines + [need, W.comesWith(item, abilities: model.abilities)]).compactMap { $0 },
                          state: state, checked: on, locked: item.switchLocked, disabled: !item.editable,
                          value: value,
                          toggle: canEdit ? { [weak model] in model?.change(item.key) { $0.checked = !on } } : nil)]
        if item.state == "provider_missing", let module, let openCatalog, !model.readOnly {
            rows.append(V.row(String(localized: .Configuration.makeupInstallPart), tint: PaperPalette.info, open: { openCatalog(module) }))
        }
        return rows
    }

    // MARK: Headings

    /// A heading that folds what is under it. A count is shown only once it is known.
    private func flowSection(_ id: String, _ title: String, count: Int?, rows: [UIView]) -> UIView {
        let open = !flowsState.closedSections.contains(id)
        let header = V.flowSectionHeader(title, count: count.map(String.init), open: open) { [weak self] in
            guard let self else { return }
            if flowsState.closedSections.remove(id) == nil { flowsState.closedSections.insert(id) }
            fill(.flows)
        }
        return V.stack([header] + (open ? rows : []), gap: 7)
    }
}

@MainActor
extension ConfigurationViews {
    /// The chevron that says whether a fold is open, mirrored for right-to-left text.
    static func foldChevron(open: Bool, large: Bool) -> UIImageView {
        let size = large ? UIImage.SymbolConfiguration(pointSize: 18) : UIImage.SymbolConfiguration(textStyle: .caption1)
        let image = UIImage(systemName: open ? "chevron.down" : "chevron.right", withConfiguration: size)?
            .imageFlippedForRightToLeftLayoutDirection()
        let arrow = UIImageView(image: image)
        arrow.contentMode = .center
        arrow.tintColor = PaperPalette.inkFaint
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        return arrow
    }

    /// A control at least 44 points tall that holds `content` and reads as one button. `identifier` names what kind
    /// of fold it is.
    static func foldControl(_ content: UIView, label: String, open: Bool, identifier: String, header: Bool = false,
                            action: @escaping () -> Void) -> UIControl {
        let control = UIControl()
        control.accessibilityIdentifier = identifier
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            content.topAnchor.constraint(equalTo: control.topAnchor),
            content.bottomAnchor.constraint(equalTo: control.bottomAnchor),
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        control.isAccessibilityElement = true
        control.accessibilityTraits = header ? [.button, .header] : .button
        control.accessibilityLabel = label
        control.accessibilityValue = open ? String(localized: .Configuration.makeupExpanded) : String(localized: .Configuration.makeupCollapsed)
        control.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return control
    }

    /// A Flows tab heading in the page's group style, with its count, that opens and closes what is under it.
    static func flowSectionHeader(_ title: String, count: String?, open: Bool, action: @escaping () -> Void) -> UIControl {
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let text = [large ? title : title.uppercased(), count].compactMap { $0 }.joined(separator: "  ")
        let heading = label(text, style: .caption1, weight: .semibold, color: PaperPalette.inkSoft)
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let line = stack([heading, foldChevron(open: open, large: large)], axis: .horizontal, gap: 8)
        line.alignment = .center
        return foldControl(line, label: [title, count].compactMap { $0 }.joined(separator: ", "), open: open,
                           identifier: "flow-section", header: true, action: action)
    }

    /// The first line of a kind of flow setting under Available: its name and count, a hint, and the active copies.
    static func flowGroupHeader(_ title: String, count: Int, hint: String?, active: String?, open: Bool,
                                action: @escaping () -> Void) -> UIControl {
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let main = stack([label("\(title)  \(count)", style: .subheadline, weight: .semibold)], gap: 3)
        if let hint { main.addArrangedSubview(label(hint, style: .footnote, color: PaperPalette.inkSoft)) }
        let line = stack([main], axis: .horizontal, gap: 8)
        line.alignment = .center
        if let active {
            let value = label(active, style: .footnote, color: PaperPalette.moss)
            value.setContentHuggingPriority(.required, for: .horizontal)
            value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            line.addArrangedSubview(value)
        }
        line.addArrangedSubview(foldChevron(open: open, large: large))
        let spoken = ["\(title), \(count)", hint, active].compactMap { $0 }.joined(separator: ", ")
        return foldControl(inset(line, .init(top: 10, left: 14, bottom: 10, right: 14)), label: spoken, open: open,
                           identifier: "flow-group", action: action)
    }

    /// One flow copy's folded row: its icon, name, why it isn't running when it isn't, and where it came from.
    static func flowCopyHeader(_ copy: ConfigurationFlowFacts.Copy, open: Bool, creature: (String) -> UIImage?,
                               action: @escaping () -> Void) -> UIControl {
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let main = stack([label(copy.name, style: .subheadline, weight: .semibold)], gap: 3)
        func line(_ words: AgentNameLine, _ color: UIColor) -> UILabel {
            let line = label(words.text, style: .footnote, color: color)
            let side = InlineCreature.scaled(InlineCreature.side, .footnote, UITraitCollection.current.preferredContentSizeCategory)
            InlineCreature.show(words, in: line, side: side, creature: creature)
            return line
        }
        if let state = copy.stateLine { main.addArrangedSubview(line(state, copy.tone.color)) }
        let schedule = open ? nil : copy.schedule
        if let schedule { main.addArrangedSubview(label(schedule, style: .footnote, color: PaperPalette.inkSoft)) }
        if let origin = copy.originLine { main.addArrangedSubview(line(origin, PaperPalette.inkSoft)) }
        let row = stack([iconTile(copy.flow.icon), main, foldChevron(open: open, large: large)], axis: .horizontal, gap: 12)
        row.alignment = .center
        let spoken = [copy.name, copy.state, schedule, copy.origin].compactMap { $0 }.joined(separator: ", ")
        return foldControl(inset(row, .init(top: 10, left: 14, bottom: 10, right: 14)), label: spoken, open: open,
                           identifier: "flow-copy", action: action)
    }

    /// The flow's own icon on a small rounded tile, or the Flows mark when it has none. It keeps its size at
    /// every text size.
    static func iconTile(_ name: String?) -> UIView {
        let tile = UIView()
        tile.backgroundColor = PaperPalette.info.withAlphaComponent(0.12)
        tile.layer.cornerRadius = 8
        tile.layer.cornerCurve = .continuous
        let image = FlowIcons.image(name) ?? UIImage(systemName: "flowchart", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15))
        let icon = UIImageView(image: image?.withRenderingMode(.alwaysTemplate))
        icon.tintColor = PaperPalette.info
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        tile.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 32), tile.heightAnchor.constraint(equalToConstant: 32),
            icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor), icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
        tile.isAccessibilityElement = false
        return tile
    }

    /// One fact of an opened flow: its label beside the value, or above it at accessibility text sizes. A pending
    /// update sits under the version that serves now, and VoiceOver reads the fact as one line.
    static func flowFact(_ title: String, _ value: String?, update: FlowPresentation.UpdateNotice? = nil,
                         color: UIColor = PaperPalette.ink) -> UIView {
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let name = label(title, style: .footnote, color: PaperPalette.inkSoft)
        var values: [UIView] = value.map { [label($0, style: .footnote, color: color)] } ?? []
        if let update {
            values.append(label(update.text, style: .footnote, color: update.tone == .warning ? PaperPalette.warning : PaperPalette.brick))
        }
        let details = stack(values, gap: 3)
        let row: UIStackView
        if large {
            row = stack([name, details], gap: 2)
        } else {
            name.widthAnchor.constraint(equalToConstant: 92).isActive = true
            name.setContentHuggingPriority(.required, for: .horizontal)
            row = stack([name, details], axis: .horizontal, gap: 12)
            row.alignment = .firstBaseline
        }
        row.isAccessibilityElement = true
        row.accessibilityLabel = ([title, value, update?.text].compactMap { $0 }).joined(separator: ", ")
        return row
    }

    /// A text link at least 44 points tall.
    static func link(_ title: String, action: @escaping () -> Void) -> UIButton {
        var appearance = UIButton.Configuration.plain()
        appearance.attributedTitle = AttributedString(NSAttributedString(string: title, attributes: [
            .font: PaperText.font(.footnote, category: UITraitCollection.current.preferredContentSizeCategory, weight: .medium),
        ]))
        appearance.baseForegroundColor = PaperPalette.info
        appearance.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
        let button = UIButton(configuration: appearance, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = title
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}
