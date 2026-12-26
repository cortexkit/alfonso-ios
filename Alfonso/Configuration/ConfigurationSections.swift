import UIKit

extension ConfigurationPage {
    /// The tabs this Alfonso's page shows, in the desktop's order. A preview shows only what a persona
    /// brings; Memory belongs to an Alfonso that lives on this computer.
    var availableTabs: [ConfigurationTab] {
        ConfigurationTab.allCases.filter { tab in
            switch tab {
            case .tools: true
            // A live Alfonso always has the Flows tab, for the flows that run for it even when its settings
            // list none. A flow's detail sheet can open this page before its first read, or after the flow has
            // gone; keep that destination rather than switching to Tools.
            case .flows: !model.readOnly || initialTab == .flows || model.snapshot?.allFlows.isEmpty == false
            case .skills: !model.readOnly || model.snapshot?.skillInventory != nil
            case .workers, .plugins, .abilities: !model.readOnly
            case .memory: !model.readOnly && model.agent?.elsewhere == false
            }
        }
    }

    func content(for tab: ConfigurationTab) -> [UIView] {
        switch tab {
        case .tools: model.snapshot.map(tools) ?? []
        case .flows: flowsContent()
        case .skills: [skills()]
        case .workers: [workers()]
        case .plugins: [plugins()]
        case .abilities: [abilities()]
        case .memory: [memory()]
        }
    }

    /// Groups items by what the persona says of them, in the computer's order within each group:
    /// Mandatory, Recommended, Optional, then any need this app doesn't know under its own name, then
    /// persona items with no need stated together with the items the persona doesn't list. Whether an
    /// item is checked today never moves it.
    static func grouped<Item>(_ persona: [Item], outside: [Item], need: (Item) -> String?, other: String) -> [(title: String, items: [Item])] {
        var order = [Wire.Need.mandatory, .recommended, .optional].map(\.rawValue)
        var groups: [String: [Item]] = [:]
        var rest: [Item] = []
        for item in persona {
            guard let raw = need(item) else { rest.append(item); continue }
            if !order.contains(raw) { order.append(raw) }
            groups[raw, default: []].append(item)
        }
        var result = order.compactMap { raw in groups[raw].map { (title: W.need(raw), items: $0) } }
        rest += outside
        if !rest.isEmpty { result.append((other, rest)) }
        return result
    }

    private func tools(_ snapshot: Wire.Snapshot) -> [UIView] {
        var groups = Self.grouped(snapshot.capabilities, outside: snapshot.other?.capabilities ?? [], need: \.need, other: "Other tools")
        if groups.isEmpty { groups = [("Tools", [])] }
        return groups.enumerated().map { index, group in
            let count = "\(group.items.count)"
            let rows = group.items.map(capability)
            guard index == 0 else { return V.group(group.title, count: count, rows: rows) }
            let help = V.disclosure("How tools work", open: toolsHelpOpen) { [weak self] in self?.toggleToolsHelp() }
            return V.group(group.title, count: count, accessory: help, below: toolsHelpOpen ? [toolsHelp()] : [], rows: rows)
        }
    }

    private func toolsHelp() -> UIView {
        let rows = Wire.Delivery.allCases.map { V.row($0.title, lines: [W.deliveryMeaning($0, name: displayName)]) }
        return V.card([V.stack(rows + [V.paragraph(W.notAPermission)])])
    }

    private func capability(_ item: Wire.Capability) -> UIView {
        let edit = model.draft.items[item.key]
        let catalogUnavailable = item.catalogUnavailable && !model.readOnly
        let on = edit?.checked ?? item.checked
        let delivery = (catalogUnavailable ? nil : edit?.delivery) ?? item.delivery
        let locked = item.locked || item.need == "mandatory"
        let canEdit = item.groupEditable && !model.readOnly && !model.unreachable && model.takesEdits
        let known = Wire.Delivery(rawValue: delivery)
        let knownState = catalogUnavailable || Wire.ItemState(rawValue: item.state) != nil
        let knownNeed = item.need.map { Wire.Need(rawValue: $0) != nil } ?? true
        var lines = [item.summary].compactMap { $0 }
        if known == nil { lines.append(W.plain(delivery)) }
        return V.row(item.title.isEmpty ? item.tag : item.title, lines: lines, state: capabilityState(item),
                     checked: known != nil && knownState && knownNeed ? on : nil,
                     locked: locked, disabled: !catalogUnavailable && !Wire.ItemState.isEditable(item.state),
                     value: !locked && on ? known?.title : nil,
                     toggle: canEdit ? { [weak model] in model?.change(item.key) { $0.checked = !on } } : nil,
                     open: { [weak self] in self?.showCapability(item.key) })
    }

    /// What to say when a capability or its tool list isn't available.
    func capabilityState(_ item: Wire.Capability) -> String? {
        if item.catalogUnavailable, !model.readOnly { return W.toolListUnavailable }
        // One capability without a provider says nothing about whether its module runs here.
        if item.state == Wire.ItemState.provider_missing.rawValue { return W.unavailableHere(model.computer) }
        let provider = item.served_by ?? item.candidates.first ?? Self.provider(for: item.tag)
        return W.moduleState(item.state, module: provider, computer: model.computer)
    }

    private static func provider(for tag: String) -> String? {
        guard let prefix = tag.split(separator: ":").first, tag.contains(":"),
              ModuleNames.knownName(for: String(prefix)) != nil else { return nil }
        return String(prefix)
    }

    private func workers() -> UIView {
        let settings = [
            ("prefrontal/worker.swe@1", "Masons", "Edit files in their own copies of the project."),
            ("prefrontal/reader@1", "Sidekicks", "Look things up and review comments. They can’t change files."),
            ("prefrontal/panelist@1", "Athena panel", "Several models give independent verdicts."),
        ]
        guard let roles = model.workers else { return V.group("Workers it starts", rows: [V.paragraph("Not read yet")]) }
        let rows = settings.map { contract, title, about in
            let role = roles.first { $0.contract == contract }
            let source: String
            switch role?.source {
            case "builtin": source = "Built in"
            case "computer": source = "Picked for \(model.computer)"
            case "persona": source = "From its persona"
            default: source = "Not read yet"
            }
            var detail = [about, source]
            if case let .catalog(package, version)? = role?.role {
                detail.append("\(ConfigurationModel.pluginTitle(package)) \(version)")
            }
            if role?.state == "invalid", contract == "prefrontal/worker.swe@1" {
                detail.append("This role failed its check, so no mason starts. Pick another role in the Catalog.")
            }
            return V.row(title, lines: detail)
        }
        return V.group("Workers it starts", count: "\(rows.count)", rows: rows)
    }

    private func memory() -> UIView {
        let title: String
        let lines: [String]
        switch model.memoryState {
        case .pack(let pack): title = pack.title; lines = [pack.detail]
        case .builtIn:
            title = "Built-in memory"
            lines = ["Magic Context uses the built-in memory pack for software projects."]
        case .unread: title = "Not read yet"; lines = []
        case .failed: title = "The memory pack can't be read right now."; lines = []
        case .unresolved:
            title = "No memory pack for this kind of project"
            lines = ["Saved memories stay and can be searched. New ones are not saved until a pack for this kind of project is installed."]
        case .notInUse: title = "No memory pack in use"; lines = []
        case .noProject: title = "This Fonso has no project, so it has no project memory pack."; lines = []
        }
        return V.group("Memory profile", rows: [V.row("From the project", lines: [title] + lines, checked: true, locked: true)])
    }

    private func plugins() -> UIView {
        guard let plugins = model.plugins else { return V.group("Plugins", rows: [V.paragraph("Not read yet")]) }
        let computer = model.agent?.computer ?? HiringWords.unnamedComputer
        let rows = plugins.flatMap { item in
            let title = item.title ?? ConfigurationModel.pluginTitle(item.package)
            // Service Connections reserves this scope for servers added on a computer.
            let catalog = item.package.hasPrefix("@local/") ? nil : openCatalog
            let on = model.draft.plugins[item.package] ?? (item.state == "granted")
            let known = Wire.AccessState(rawValue: item.state) != nil
            let enabled = model.pluginAvailable && known && model.takesEdits && !model.unreachable && model.canSwitchPlugin(item)
            var lines = ["Reads – · Changes –"]
            if item.shared { lines.append(on ? W.onAllComputers : W.turnsOffEverywhere) }
            if model.isOnlyToSend(item.package) {
                lines.append(W.pluginOnlyToSend)
            } else if model.draft.plugins[item.package] == true {
                lines.append("Verify it’s you before \(computer) can use \(title).")
            }
            if !known { lines.append(W.pluginState(item.state)) }
            let state = model.pluginRemovals[item.package]?.line ?? model.pluginErrors[item.package]
                ?? (!model.pluginAvailable ? "Service Connections isn’t running right now." : nil)
            var rows = [V.row(title, lines: lines, state: state, checked: known ? on : nil,
                              disabled: !enabled, muted: true, toggle: enabled ? { [weak model] in model?.switchPlugin(item) } : nil,
                              open: catalog.map { open in { open(item.package) } })]
            if model.canSendPluginAgain(item.package) {
                rows.append(V.button(PermissionSigningWords.tryAgain, primary: false, enabled: enabled) { [weak model] in
                    Task { await model?.sendPluginAgain(item.package) }
                })
            }
            return rows
        }
        let empty = [V.paragraph("No plugin is installed on \(computer) yet. Plugins come from the Catalog.")]
            + (openCatalog.map { open in [V.row("Open the Catalog", tint: PaperPalette.info, open: { open(nil) })] } ?? [])
        let count = plugins.filter { model.draft.plugins[$0.package] ?? ($0.state == "granted") }.count
        return V.group("Plugins", count: "\(count) of \(plugins.count)", hint: W.plugins(displayName), rows: rows.isEmpty ? empty : rows)
    }

    private func abilities() -> UIView {
        // Abilities run on the computer, never on the phone, so the heading names where.
        let heading = "On \(model.computer)"
        let abilities = model.abilities ?? []
        let count = abilities.filter(model.abilityOn).count
        let header = V.group(heading, count: model.abilities == nil ? nil : "\(count) of \(abilities.count) on",
                             hint: model.abilities == nil ? nil : W.abilities(displayName), rows: [])
        var lists: [String: ConfigurationAbilityPickList] = [:]
        let rows = abilities.flatMap { ability($0, lists: &lists) }
        abilityPickLists = lists
        let empty = model.abilities == nil ? "Not read yet" : "No ability is installed yet."
        V.update(abilityCard, with: V.divided(rows.isEmpty ? [V.paragraph(empty)] : rows))
        V.update(abilityGroup, with: [header, abilityCard])
        return abilityGroup
    }

    private func ability(_ item: Wire.Ability, lists: inout [String: ConfigurationAbilityPickList]) -> [UIView] {
        let id = item.ability
        let on = model.abilityOn(item)
        let known = Wire.AccessState(rawValue: item.state) != nil
        let enabled = model.abilityAvailable && known && model.takesEdits && !model.unreachable
        let toggleEnabled = enabled && model.recheckingAbility != id && (item.unavailable == nil || on)
        let edit = model.abilityEdits[id]
        let publisher = id.split(separator: "/").first.map(String.init)
        var lines = [[publisher, "version \(item.version)", item.acts ? "It can read and make changes." : "It can read."]
            .compactMap { $0 }.joined(separator: " · ")]
        if !known { lines.append(W.plain(item.state)) }
        if item.state == "granted", on, let picks = model.savedPicks[id], let edit {
            let labels = edit.choices.sections.flatMap { section in
                let selected = Set(picks[section.key, default: []])
                return section.options.filter { selected.contains($0.id) }.map(\.label)
            }
            lines.append(labels.isEmpty ? "Reads nothing now." : "Reads: \(labels.joined(separator: ", "))")
        }
        if let reason = item.unavailable { lines += abilityUnavailableLines(reason) }
        let withdrawal = model.abilityWithdrawalLine(item)
        let state = withdrawal ?? model.abilityErrors[id] ?? (!model.abilityAvailable ? "Browser and Computer Use isn’t running right now." : nil)
        var rows = [V.row(item.title, lines: lines, state: state, checked: known ? on : nil, disabled: !toggleEnabled, muted: true,
                          toggle: toggleEnabled ? { [weak model] in model?.switchAbility(item) } : nil,
                          open: enabled && item.unavailable == nil && on && item.state == "granted" ? { [weak model] in model?.openChoices(item) } : nil)]
        if withdrawal != nil {
            rows.append(V.button("Check again", primary: false, enabled: enabled && model.recheckingAbility == nil) { [weak model] in
                Task { await model?.recheckAbility(id) }
            })
        }
        guard model.showsChoices(id) else { return rows }
        if model.choicesLoading == id { rows.append(V.paragraph("Reading what \(item.title) may reach…")); return rows }
        if let edit {
            for section in edit.choices.sections {
                let hint = section.max == section.min ? "Choose \(section.max)" : section.min <= 0
                    ? "Choose up to \(section.max)" : "Choose \(section.min) to \(section.max)"
                rows.append(V.row(section.label, lines: [hint]))
                let picked = Set(edit.picks[section.key, default: []])
                let toggle: (String) -> Void = { [weak model] in model?.togglePick($0, section: section, ability: id) }
                let emptyLine = section.emptyLine
                if section.searchable == true && emptyLine == nil
                    || section.options.count > ConfigurationAbilityPickList.visibleRowLimit {
                    let key = "\(id)/\(section.key)"
                    let list = abilityPickLists[key].flatMap { $0.section == section ? $0 : nil }
                        ?? ConfigurationAbilityPickList(section: section)
                    list.configure(picked: picked, enabled: enabled, toggle: toggle)
                    lists[key] = list
                    rows.append(list)
                } else {
                    for option in section.options {
                        rows.append(ConfigurationAbilityPickList.row(option, picked: picked.contains(option.id),
                                                                     round: section.max == 1, enabled: enabled,
                                                                     toggle: { toggle(option.id) }))
                    }
                }
                if let emptyLine { rows.append(V.paragraph(emptyLine)) }
            }
        }
        return rows
    }

    private func abilityUnavailableLines(_ reason: String) -> [String] {
        switch reason {
        case "ability_changed":
            ["This ability is being replaced or removed on \(model.computer). Try again in a moment."]
        case "ability_host_unavailable":
            ["Installed abilities aren't available in this build of Browser and Computer Use.",
             "Use a built-in ability, or update Browser and Computer Use."]
        case "ability_version_revoked":
            ["The publisher withdrew this version.",
             "Remove it, or install a fixed version from the Catalog page."]
        case "platform_unlisted":
            ["The publisher doesn't list support for \(model.computer)'s platform.",
             "Use this ability on a computer that it supports."]
        case "reach_unenforceable":
            ["Browser and Computer Use can't enforce this ability's access limits on \(model.computer).",
             "Use this ability on a computer where Browser and Computer Use can enforce its access limits."]
        default:
            ["This ability can't be used right now."]
        }
    }
}
