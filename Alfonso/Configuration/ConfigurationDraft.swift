import Foundation

struct ConfigurationDraft {
    typealias Wire = ConfigurationWire
    var items: [Wire.ItemKey: Wire.Change] = [:]
    var plugins: [String: Bool] = [:]
    /// The exact plugin row each plugin edit was made against, by package. Save sends an edit only while the
    /// list still shows that row, `permission_id` bytes included, and a Turn off names only its ID.
    var pluginRows: [String: Wire.Plugin] = [:]
    var abilities: [String: ConfigurationClient.AbilityChange] = [:]
    var count: Int { items.count + plugins.count + abilities.count }
    var needsCheck: Bool { abilities.values.contains(where: \.on) }
    var hasSkillEdits: Bool { items.keys.contains { $0.kind == .skill } }
    func saveTitle() -> String { needsCheck ? VerificationWords.save : "Save" }

    mutating func set(_ key: Wire.ItemKey, in snapshot: Wire.Snapshot, _ edit: (inout Wire.Change) -> Void) {
        var change = items[key] ?? .init()
        edit(&change)
        if key.kind == .skill, let row = snapshot.skillInventory?.item(key), let delivery = change.delivery,
           !row.changes(with: delivery, pending: items[key]?.delivery) {
            items[key] = nil
            return
        }
        let remaining = snapshot.remaining(change, for: key)
        items[key] = remaining?.isEmpty == false ? remaining : nil
    }

    mutating func dropSkillEdits() { items = items.filter { $0.key.kind != .skill } }

    mutating func rebase(on snapshot: Wire.Snapshot) {
        items = items.reduce(into: [:]) { output, entry in
            if let remaining = snapshot.remaining(entry.value, for: entry.key), !remaining.isEmpty {
                output[entry.key] = remaining
            }
        }
    }
}

extension ConfigurationWire.Snapshot {
    func remaining(_ change: ConfigurationWire.Change, for key: ConfigurationWire.ItemKey) -> ConfigurationWire.Change? {
        var edit = change
        let checked: Bool
        switch key.kind {
        case .capability:
            guard let item = allCapabilities.first(where: { $0.key == key }) else { return nil }
            checked = item.checked
            if edit.delivery == item.delivery { edit.delivery = nil }
            if edit.servedBy == item.served_by { edit.servedBy = nil }
            let tools = item.tools(servedBy: edit.servedBy) ?? []
            if edit.untickedTools?.sorted() == tools.filter(\.unticked).map(\.name).sorted() { edit.untickedTools = nil }
            if edit.checked == checked { edit.checked = nil }
            // Its row can't be switched back, so an edit that isn't saved yet would hold every later Save.
            if !item.isOffered, !edit.isEmpty { return nil }
        case .flow:
            guard let item = allFlows.first(where: { $0.key == key }) else { return nil }
            // Drop a disallowed edit. If the reply to Save was lost, only a
            // new read showing the requested state confirms the edit took effect.
            if let requested = edit.checked, requested != item.checked, !item.editable { return nil }
            checked = item.checked
        case .skill:
            guard let item = skillInventory?.item(key), let delivery = edit.delivery else { return nil }
            if item.hasSaved(delivery) { return .init() }
            return item.permits(delivery) ? edit : nil
        }
        if edit.checked == checked { edit.checked = nil }
        return edit
    }

    func permits(_ change: ConfigurationWire.Change, for key: ConfigurationWire.ItemKey,
                 preserving held: ConfigurationWire.Change? = nil) -> Bool {
        switch key.kind {
        case .capability:
            guard let item = allCapabilities.first(where: { $0.key == key }), item.groupEditable else { return false }
            if item.catalogUnavailable {
                // A tap may change the switch without losing a detail edit from before the outage.
                // Save passes no held draft, so it only accepts a switch change on its own.
                var allowed = held ?? .init()
                allowed.checked = change.checked
                return change.checked != nil && change == allowed
            }
            return (change.delivery.map { item.deliveries.contains($0) } ?? true)
                && (change.servedBy.map { item.candidates.contains($0) } ?? true)
                && (change.untickedTools.map { names in
                    item.tools(servedBy: change.servedBy).map { Set(names).isSubset(of: $0.map(\.name)) } ?? false
                } ?? true)
        case .flow:
            guard let item = allFlows.first(where: { $0.key == key }), item.editable,
                  let requested = change.checked, !change.hasToolDetails else { return false }
            // Returning to the saved value cancels a draft, not a second write.
            return requested != item.checked || held?.checked == !item.checked
        case .skill:
            guard let item = skillInventory?.item(key), let delivery = change.delivery,
                  change.checked == nil, change.servedBy == nil, change.untickedTools == nil else { return false }
            return item.permits(delivery)
        }
    }
}

struct ConfigurationNameClash: Equatable {
    let name: String
    let firstModule: String
    let secondModule: String
    let firstTitle: String
    let secondTitle: String
    let keys: Set<ConfigurationWire.ItemKey>

    var detail: String {
        "\(firstModule)’s \(name) and \(secondModule)’s \(name) (\(secondTitle)) can’t both be in the tool list. Uncheck one."
    }
    var instruction: String { "Uncheck one \(name) first" }

    static func find(in snapshot: ConfigurationWire.Snapshot, draft: ConfigurationDraft) -> Self? {
        var byName: [String: (ConfigurationWire.Capability, String)] = [:]
        for item in snapshot.allCapabilities {
            let edit = draft.items[item.key]
            guard edit?.checked ?? item.checked,
                  (edit?.delivery ?? item.delivery) == "direct",
                  let module = edit?.servedBy ?? item.served_by,
                  let tools = item.tools(servedBy: edit?.servedBy) else { continue }
            let unticked = edit?.untickedTools ?? tools.filter(\.unticked).map(\.name)
            for tool in tools where !unticked.contains(tool.name) {
                if let (first, firstModule) = byName[tool.name], firstModule != module {
                    return .init(name: tool.name, firstModule: ModuleNames.name(for: firstModule),
                                 secondModule: ModuleNames.name(for: module), firstTitle: first.title,
                                 secondTitle: item.title, keys: [first.key, item.key])
                }
                byName[tool.name] = (item, module)
            }
        }
        return nil
    }
}

struct ConfigurationAbilityEdit {
    typealias Section = ConfigurationWire.Choices.Section
    let choices: ConfigurationWire.Choices
    private(set) var picks: [String: [String]] = [:]

    init(choices: ConfigurationWire.Choices, picks saved: [String: [String]], newGrant: Bool = false) {
        self.choices = choices
        for section in choices.sections {
            // A missing or no-longer-offered pick on an existing grant needs a new choice, not a default.
            let defaults = newGrant && choices.picks == nil ? section.default : nil
            guard let offered = saved[section.key] ?? defaults else { continue }
            let ids = Set(section.options.map(\.id))
            var seen = Set<String>()
            let selected = offered.filter { ids.contains($0) && seen.insert($0).inserted }
            // Don't guess which access was intended if a reply contains conflicting or too many picks.
            let exclusive = Set(section.exclusive ?? [])
            let conflict = selected.count > 1 && selected.contains(where: exclusive.contains)
            picks[section.key] = conflict || selected.count > section.max ? [] : selected
        }
    }

    var incomplete: String? {
        let sections = choices.sections
        if let missing = sections.first(where: { (picks[$0.key]?.count ?? 0) < $0.min }) {
            return "Choose at least \(missing.min == 1 ? "one" : String(missing.min)) \(missing.item_noun)\(missing.min == 1 ? "" : "s") first."
        }
        if let first = sections.first, picks.values.allSatisfy(\.isEmpty) {
            return "Choose at least one \(first.item_noun) first."
        }
        return nil
    }

    mutating func pick(_ id: String, in key: String) {
        guard let section = choices.sections.first(where: { $0.key == key }),
              section.options.contains(where: { $0.id == id }), section.max > 0 else { return }
        let exclusive = Set(section.exclusive ?? [])
        var values = picks[section.key, default: []]
        if values.contains(id) { values.removeAll { $0 == id } }
        else if section.max == 1 || exclusive.contains(id) { values = [id] }
        else {
            values.removeAll(where: exclusive.contains)
            if values.count < section.max { values.append(id) }
        }
        picks[section.key] = values
    }

    var change: ConfigurationClient.AbilityChange {
        .turnOn(reachDigest: choices.reach_digest, picks: picks.filter { !$0.value.isEmpty })
    }
}

extension ConfigurationWire.Choices.Section {
    /// `empty` while the section offers nothing but the picks that cover everything, such as "All chats".
    var emptyLine: String? {
        let covering = Set(exclusive ?? [])
        return options.allSatisfy { covering.contains($0.id) } ? empty : nil
    }

    func matchingOptions(_ query: String) -> [Option] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return options }
        let comparison: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return options.filter {
            $0.label.range(of: needle, options: comparison) != nil || $0.detail?.range(of: needle, options: comparison) != nil
        }
    }
}
