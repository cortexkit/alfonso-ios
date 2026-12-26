import UIKit

/// A selection made on the phone, paired with the digest of the displayed lists.
struct ElicitationPicksAnswer: Equatable, Sendable {
    let selections: [String: [String]]
    let digest: String

    func changeLine(from previous: ElicitationRecord, to current: ElicitationRecord) -> String {
        let gone = (previous.supportedPicks?.sections ?? []).flatMap { section in
            let kept = current.supportedPicks?.sections.first { $0.key == section.key }?.options.map(\.id) ?? []
            let selected = selections[section.key, default: []]
            return section.options.filter { selected.contains($0.id) && !kept.contains($0.id) }.map(\.label)
        }
        let changed = "This request changed while you were choosing."
        guard !gone.isEmpty else { return changed }
        let names = gone.map { "“\($0)”" }.joined(separator: ", ")
        return "\(changed) \(names) \(gone.count == 1 ? "is" : "are") gone; your other choices are kept."
    }
}

extension ElicitationRecord {
    var supportedPicks: CardPicks? {
        guard kind == "consent", !inputsUnreadable, sealedTextInput == nil,
              let picksDigest, !picksDigest.isEmpty else { return nil }
        return cardPicks
    }

    func acceptsPicks(_ answer: ElicitationPicksAnswer?) -> Bool {
        guard asksForPicks else { return answer == nil }
        guard let picks = supportedPicks, let answer, answer.digest == picksDigest,
              picks.sections.count == answer.selections.count else { return false }
        return picks.sections.allSatisfy { section in
            guard let ids = answer.selections[section.key], section.allowsCount(ids.count) else { return false }
            let selected = Set(ids)
            return selected.count == ids.count && selected.isSubset(of: section.options.map(\.id))
        }
    }
}

extension ElicitationRecord.CardPicks.Section {
    func allowsCount(_ count: Int) -> Bool { min <= Int64(count) && Int64(count) <= max }

    var limitLine: String {
        switch (min, max) {
        case (0, 0): return "Choose none"
        case (0, _): return "Choose up to \(max)"
        case let (lower, upper) where lower == upper: return "Choose \(min)"
        case (1, 2): return "Choose 1 or 2"
        case (_, let max) where max == Int64(options.count): return "Choose at least \(min)"
        default: return "Choose \(min) to \(max)"
        }
    }

    var needsChoiceLine: String {
        guard let itemNoun else { return "Choose in “\(label)” first." }
        return max == 1 ? "Choose one \(itemNoun) first." : "Choose at least one \(itemNoun) first."
    }
}

@MainActor enum ElicitationPicksUI {
    private typealias Palette = ApprovalUI.Palette
    typealias Section = ElicitationRecord.CardPicks.Section

    static func section(_ section: Section, selection: ElicitationPicksSelection, enabled: Bool,
                        flagged: Bool, traits: UITraitCollection, toggle: @escaping (String) -> Void) -> UIView {
        let title = ApprovalUI.text(section.label, AskPageFonts.option)
        title.accessibilityTraits.insert(.header)
        let hint = ApprovalUI.text(section.limitLine, AskPageFonts.meta, flagged ? Palette.amber : Palette.inkSoft)
        let heading: UIView = traits.preferredContentSizeCategory.isAccessibilityCategory
            ? ApprovalUI.column([title, hint], gap: 2)
            : AskPageLine(body: title, trailing: hint, gap: 10, alignsTextBaseline: true)
        let rows: [UIView] = section.options.map { option in
            let selected = selection.contains(option.id, in: section)
            let symbol = section.max == 1 ? (selected ? "largecircle.fill.circle" : "circle")
                : (selected ? "checkmark.square.fill" : "square")
            let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.body, compatibleWith: traits)
            let mark = AskPageUI.symbol(symbol, font: font, color: selected ? Palette.ink : Palette.inkFaint)
            mark.accessibilityIdentifier = symbol
            let label = ApprovalUI.text(option.label, font)
            let row = ApprovalIconRow(mark, content: label, width: max(ceil(font.pointSize), mark.image?.size.width ?? 0),
                                      gap: 8, iconHeight: ceil(font.lineHeight), centered: true)
            let button = AskPageButton(option.label, content: ApprovalOffsetRow(row, top: 8, bottom: 8),
                enabled: enabled && selection.canToggle(option.id, in: section), traits: selected ? .selected : []) {
                toggle(option.id)
            }
            return button
        }
        return AskPageCard(ApprovalUI.column([heading, ApprovalUI.column(rows, gap: 0)], gap: 2),
                           radius: 18, stroke: flagged ? Palette.amberLine : Palette.hairline, inset: 12)
    }
}

/// Choices are local to the open card; identifiers never come from labels or kinds.
struct ElicitationPicksSelection {
    private(set) var chosen: [String: Set<String>] = [:]

    init(opening record: ElicitationRecord? = nil) {
        for section in record?.supportedPicks?.sections ?? [] { chosen[section.key] = Set(section.preselected) }
    }

    func contains(_ id: String, in section: ElicitationRecord.CardPicks.Section) -> Bool {
        chosen[section.key]?.contains(id) == true
    }

    func canToggle(_ id: String, in section: ElicitationRecord.CardPicks.Section) -> Bool {
        contains(id, in: section) || section.max == 1 || Int64(chosen[section.key, default: []].count) < section.max
    }

    mutating func toggle(_ id: String, in section: ElicitationRecord.CardPicks.Section) {
        guard canToggle(id, in: section) else { return }
        if contains(id, in: section) { chosen[section.key]?.remove(id) }
        else if section.max == 1 { chosen[section.key] = [id] }
        else { chosen[section.key, default: []].insert(id) }
    }

    /// Keeps the person's own ticks across a newer read of the same card. Only a list that wasn't on it before
    /// starts with its preselected options.
    mutating func retainOptions(from record: ElicitationRecord, previous: ElicitationRecord) {
        let shown = Set((previous.supportedPicks?.sections ?? []).map(\.key))
        var kept: [String: Set<String>] = [:]
        for section in record.supportedPicks?.sections ?? [] {
            kept[section.key] = shown.contains(section.key)
                ? chosen[section.key]?.intersection(section.options.map(\.id)) : Set(section.preselected)
        }
        chosen = kept
    }

    func answer(for record: ElicitationRecord) -> ElicitationPicksAnswer? {
        guard let picks = record.supportedPicks, let digest = record.picksDigest else { return nil }
        let selections = Dictionary(uniqueKeysWithValues: picks.sections.map { section in
            (section.key, section.options.map(\.id).filter { contains($0, in: section) })
        })
        let answer = ElicitationPicksAnswer(selections: selections, digest: digest)
        return record.acceptsPicks(answer) ? answer : nil
    }

    func incompleteLine(for record: ElicitationRecord) -> String? {
        for section in record.supportedPicks?.sections ?? [] {
            let count = Int64(chosen[section.key, default: []].count)
            if count < section.min { return section.needsChoiceLine }
            if count > section.max { return section.limitLine + "." }
        }
        return nil
    }
}
