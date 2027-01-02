import SignedKit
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
        let other = String(localized: .Configuration.makeupOtherTools)
        var groups = Self.grouped(snapshot.capabilities, outside: snapshot.other?.capabilities ?? [], need: \.need, other: other)
        if groups.isEmpty { groups = [(String(localized: .Configuration.makeupTabTools), [])] }
        var views = groups.enumerated().map { index, group in
            let count = "\(group.items.count)"
            let rows = group.items.map(capability)
            guard index == 0 else { return V.group(group.title, count: count, rows: rows) }
            let help = V.disclosure(String(localized: .Configuration.makeupHelp), open: toolsHelpOpen) { [weak self] in self?.toggleToolsHelp() }
            return V.group(group.title, count: count, accessory: help, below: toolsHelpOpen ? [toolsHelp()] : [], rows: rows)
        }
        if !snapshot.alwaysOn.isEmpty {
            views.insert(alwaysOn(snapshot.alwaysOn), at: groups.count > 1 && groups.last?.title == other ? groups.count - 1 : groups.count)
        }
        return views
    }

    private func alwaysOn(_ items: [Wire.AlwaysOn]) -> UIView {
        let rows = items.map { item in
            let missing = item.missing
            let warning: String? = switch missing.count {
            case 0: nil
            case 1: String(localized: .Configuration.makeupToolMissing(tool: missing[0]))
            default: String(localized: .Configuration.makeupToolsMissing(tools: missing.formatted(.list(type: .and))))
            }
            return V.row(item.title.isEmpty ? item.tag : item.title, lines: [item.summary].compactMap(\.self), warning: warning)
        }
        return V.group(String(localized: .Configuration.makeupAlwaysOn), count: "\(rows.count)",
                       hint: String(localized: .Configuration.makeupAlwaysOnHint), rows: rows)
    }

    private func toolsHelp() -> UIView {
        let rows = Wire.Delivery.allCases.map { V.row($0.title, lines: [W.deliveryMeaning($0, name: fonsoName)]) }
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
            ("prefrontal/worker.swe@1", String(localized: .Configuration.workMasons), String(localized: .Configuration.makeupMasonsDo)),
            ("prefrontal/reader@1", String(localized: .Configuration.workSidekicks), String(localized: .Configuration.makeupSidekicksDo)),
            ("prefrontal/panelist@1", String(localized: .Configuration.makeupPanel), String(localized: .Configuration.makeupPanelDoes)),
        ]
        guard let roles = model.workers else { return V.group(String(localized: .Configuration.makeupWorkers), rows: [V.paragraph(String(localized: .Configuration.makeupUnread))]) }
        let rows = settings.map { contract, title, about in
            let role = roles.first { $0.contract == contract }
            let source: String
            switch role?.source {
            case "builtin": source = String(localized: .Configuration.makeupBuiltIn)
            case "computer": source = String(localized: .Configuration.makeupPickedFor(computer: model.computer))
            case "persona": source = String(localized: .Configuration.makeupFromPersona)
            default: source = String(localized: .Configuration.makeupUnread)
            }
            var detail = [about, source]
            if case let .catalog(package, version)? = role?.role {
                detail.append("\(ConfigurationModel.pluginTitle(package)) \(version)")
            }
            if role?.state == "invalid", contract == "prefrontal/worker.swe@1" {
                detail.append(String(localized: .Configuration.makeupNoMason))
            }
            return V.row(title, lines: detail)
        }
        return V.group(String(localized: .Configuration.makeupWorkers), count: "\(rows.count)", rows: rows)
    }

    private func memory() -> UIView {
        let title: String
        let lines: [String]
        switch model.memoryState {
        case .pack(let pack): title = pack.title; lines = [pack.detail]
        case .builtIn:
            title = String(localized: .Configuration.makeupBuiltInMemory)
            lines = [String(localized: .Configuration.makeupBuiltInMemoryText)]
        case .unread: title = String(localized: .Configuration.makeupUnread); lines = []
        case .failed: title = String(localized: .Configuration.makeupMemoryNotRead); lines = []
        case .unresolved:
            title = String(localized: .Configuration.makeupNoPack)
            lines = [String(localized: .Configuration.makeupNoPackText)]
        case .notInUse: title = String(localized: .Configuration.makeupPackNotUsed); lines = []
        case .noProject: title = String(localized: .Configuration.makeupNoProject); lines = []
        }
        return V.group(String(localized: .Configuration.makeupMemory), rows: [V.row(String(localized: .Configuration.makeupMemoryFrom), lines: [title] + lines, checked: true, locked: true)])
    }

    private func plugins() -> UIView {
        guard let plugins = model.plugins else { return V.group(String(localized: .Configuration.makeupTabPlugins), rows: [V.paragraph(String(localized: .Configuration.makeupUnread))]) }
        let computer = model.agent?.computer ?? HiringWords.unnamedComputer
        let rows = plugins.flatMap { item in
            let title = item.title ?? ConfigurationModel.pluginTitle(item.package)
            // Service Connections reserves this scope for servers added on a computer.
            let catalog = item.package.hasPrefix("@local/") ? nil : openCatalog
            let on = model.draft.plugins[item.package] ?? (item.state == "granted")
            let known = Wire.AccessState(rawValue: item.state) != nil
            let enabled = model.pluginAvailable && known && model.takesEdits && !model.unreachable && model.canSwitchPlugin(item)
            var lines = [String(localized: .Configuration.makeupPluginCountsUnknown)]
            if item.shared { lines.append(on ? W.onAllComputers : W.turnsOffEverywhere) }
            if model.isOnlyToSend(item.package) {
                lines.append(W.pluginOnlyToSend)
            } else if model.draft.plugins[item.package] == true {
                lines.append(String(localized: .Configuration.makeupPluginVerify(plugin: title, computer: computer)))
            }
            if !known { lines.append(W.pluginState(item.state)) }
            let state = model.pluginRemovals[item.package]?.line ?? model.pluginErrors[item.package]
                ?? (!model.pluginAvailable ? String(localized: .Configuration.makeupConnectionsNotRunning) : nil)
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
        let empty = [V.paragraph(String(localized: .Configuration.makeupNoPlugins(computer: computer)))]
            + (openCatalog.map { open in [V.row(String(localized: .Configuration.makeupOpenCatalog), tint: PaperPalette.info, open: { open(nil) })] } ?? [])
        let count = plugins.filter { model.draft.plugins[$0.package] ?? ($0.state == "granted") }.count
        return V.group(String(localized: .Configuration.makeupTabPlugins), count: String(localized: .Configuration.makeupPluginsOn(on: count, count: plugins.count)), hint: W.plugins(fonsoName), rows: rows.isEmpty ? empty : rows)
    }

    private func abilities() -> UIView {
        // Abilities run on the computer, never on the phone, so the heading names where.
        let heading = String(localized: .Configuration.connOnComputer(computer: model.computer))
        let abilities = model.abilities ?? []
        let count = abilities.filter(model.abilityOn).count
        let header = V.group(heading, count: model.abilities == nil ? nil : String(localized: .Configuration.makeupCountOn(on: count, count: abilities.count)),
                             hint: model.abilities == nil ? nil : W.abilities(fonsoName), rows: [])
        var lists: [String: ConfigurationAbilityPickList] = [:], fields: [String: ConfigurationAddressField] = [:]
        let rows = abilities.flatMap { ability($0, lists: &lists, fields: &fields) }
        abilityPickLists = lists
        abilityFields = fields
        let empty = model.abilities == nil ? String(localized: .Configuration.makeupUnread) : String(localized: .Configuration.makeupNoAbilities)
        V.update(abilityCard, with: V.divided(rows.isEmpty ? [V.paragraph(empty)] : rows))
        V.update(abilityGroup, with: [header, abilityCard])
        return abilityGroup
    }

    private func ability(_ item: Wire.Ability, lists: inout [String: ConfigurationAbilityPickList],
                         fields: inout [String: ConfigurationAddressField]) -> [UIView] {
        let id = item.ability
        let on = model.abilityOn(item)
        let known = Wire.AccessState(rawValue: item.state) != nil
        let enabled = model.abilityAvailable && known && model.takesEdits && !model.unreachable
        let toggleEnabled = enabled && model.recheckingAbility != id && (item.unavailable == nil || on)
        let edit = model.abilityEdits[id]
        let publisher = id.split(separator: "/").first.map(String.init)
        var lines = [[publisher, String(localized: .Configuration.makeupAbilityVersion(version: item.version)), W.abilityReach(item)]
            .compactMap { $0 }.joined(separator: " · ")]
        if !known { lines.append(W.plain(item.state)) }
        if item.state == "granted", on, let picks = model.savedPicks[id], let edit {
            let labels = edit.choices.sections.flatMap { section in
                if section.input != nil { return picks[section.key, default: []] }
                let selected = Set(picks[section.key, default: []])
                return section.options.filter { selected.contains($0.id) }.map(\.label)
            }
            lines.append(labels.isEmpty ? String(localized: .Configuration.makeupReadsNothing) : String(localized: .Configuration.makeupReads(names: labels.joined(separator: ", "))))
        }
        if let reason = item.unavailable { lines += abilityUnavailableLines(reason) }
        let withdrawal = model.abilityWithdrawalLine(item)
        let textProblem = model.showsChoices(id) ? model.textProblem(id) : nil
        let state = withdrawal ?? (textProblem == nil ? model.abilityErrors[id] : nil)
            ?? (!model.abilityAvailable ? String(localized: .Configuration.makeupComputerUseNotRunning) : nil)
            ?? (item.state == "granted" && on ? W.sourceState(edit?.choices.source_state, computer: model.computer) : nil)
        var rows = [V.row(item.title, lines: lines, state: state, checked: known ? on : nil, disabled: !toggleEnabled, muted: true,
                          toggle: toggleEnabled ? { [weak model] in model?.switchAbility(item) } : nil,
                          open: enabled && item.unavailable == nil && on && item.state == "granted" ? { [weak model] in model?.openChoices(item) } : nil)]
        if let changes = model.abilityChanges(item) {
            rows.append(ConfigurationAbilityChangesRow(checked: changes, kind: edit?.choices.sections.first?.key,
                fonso: fonsoName, enabled: enabled && item.unavailable == nil && edit != nil) { [weak model] in
                    model?.switchAbilityChanges(id)
                })
        }
        if withdrawal != nil {
            rows.append(V.button(String(localized: .Configuration.makeupCheckAgain), primary: false, enabled: enabled && model.recheckingAbility == nil) { [weak model] in
                Task { await model?.recheckAbility(id) }
            })
        }
        guard model.showsChoices(id) else { return rows }
        if model.choicesLoading == id { rows.append(V.paragraph(String(localized: .Configuration.makeupReachReading(ability: item.title)))); return rows }
        if let edit {
            for section in edit.choices.sections {
                if let input = section.input {
                    rows += addressRows(section, input, edit: edit, ability: id, problem: textProblem, enabled: enabled, fields: &fields)
                    continue
                }
                let hint = section.max == section.min ? String(localized: .Configuration.pickExactly(count: section.max)) : section.min <= 0
                    ? String(localized: .Configuration.pickUpTo(max: section.max)) : String(localized: .Configuration.pickBetween(min: section.min, max: section.max))
                rows.append(V.row(section.label, lines: [hint]))
                let ticked = edit.picks[section.key, default: []]
                let marks = section.ticks.state(ticked: ticked).rows
                let toggle: (String) -> Void = { [weak model] in model?.togglePick($0, section: section, ability: id) }
                let emptyLine = section.emptyLine
                if section.searchable == true && emptyLine == nil || marks.contains(where: { $0.within != nil })
                    || section.options.count > ConfigurationAbilityPickList.visibleRowLimit {
                    let key = "\(id)/\(section.key)"
                    let list = abilityPickLists[key].flatMap { $0.section == section ? $0 : nil }
                        ?? ConfigurationAbilityPickList(section: section)
                    list.configure(ticked: ticked, enabled: enabled, toggle: toggle)
                    lists[key] = list
                    rows.append(list)
                } else {
                    for (option, mark) in zip(section.options, marks.map(\.mark)) {
                        rows.append(ConfigurationAbilityPickList.row(option, mark: mark,
                                                                     round: section.max == 1, enabled: enabled,
                                                                     toggle: { toggle(option.id) }))
                    }
                }
                if let emptyLine { rows.append(V.paragraph(emptyLine)) }
                if let note = model.pickNote(id, section: section.key) { rows.append(V.paragraph(note)) }
            }
        }
        return rows
    }

    private func addressRows(_ section: Wire.Choices.Section, _ input: Wire.Choices.Section.Input, edit: ConfigurationAbilityEdit, ability id: String,
                             problem: String?, enabled: Bool, fields: inout [String: ConfigurationAddressField]) -> [UIView] {
        guard input.isEmailAddress else {
            return [V.row(section.label, lines: [String(localized: .Configuration.makeupUpdateForField)])]
        }
        // The service's hint is in English. The app has its own words for the ability that it knows.
        let isOneAddress = id == "@cortexkit/ability-mail-address"
        let key = "\(id)/\(section.key)"
        let field = abilityFields[key] ?? ConfigurationAddressField(
            title: isOneAddress ? String(localized: .Configuration.makeupAddressTitle) : section.label,
            hint: isOneAddress ? String(localized: .Configuration.makeupAddressHint) : input.hint)
        field.configure(address: edit.picks[section.key]?.first ?? "", problem: problem, enabled: enabled) { [weak model] in
            model?.enter($0, section: section, ability: id)
        }
        fields[key] = field
        return [field]
    }

    private func abilityUnavailableLines(_ reason: String) -> [String] {
        switch reason {
        case "ability_changed":
            [String(localized: .Configuration.makeupGoneChanging(computer: model.computer))]
        case "ability_host_unavailable":
            [String(localized: .Configuration.makeupGoneHost),
             String(localized: .Configuration.makeupGoneHostText)]
        case "ability_version_revoked":
            [String(localized: .Configuration.makeupGoneWithdrawn),
             String(localized: .Configuration.makeupGoneWithdrawnText)]
        case "platform_unlisted":
            [String(localized: .Configuration.makeupGonePlatform(computer: model.computer)),
             String(localized: .Configuration.makeupGonePlatformText)]
        case "reach_unenforceable":
            [String(localized: .Configuration.makeupGoneLimits(computer: model.computer)),
             String(localized: .Configuration.makeupGoneLimitsText)]
        default:
            [String(localized: .Configuration.makeupGoneOther)]
        }
    }
}
