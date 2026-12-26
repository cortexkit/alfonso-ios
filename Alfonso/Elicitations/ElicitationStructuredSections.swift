import UIKit

/// Producer text stays literal. The change token controls styling, never the
/// authority or meaning of the words supplied on the card.
@MainActor final class ElicitationStructuredSections {
    private var detailsExpanded = false
    private var sourceExpanded = false
    private var explanationExpanded = false

    func rows(_ record: ElicitationRecord, traits: UITraitCollection, computerNames: [String],
              relayout: @escaping (AskPageDisclosure) -> Void) -> [UIView] {
        let byline = AskAsker.moduleTitle(for: record, computerNames: computerNames)
            ?? "\(record.requesterName ?? record.subject.label) asks"
        var heading: [UIView] = [ApprovalUI.text(byline, AskPageFonts.option, ApprovalUI.Palette.inkSoft)]
        heading.append(ApprovalPrompt(record, traits: traits, showsTitleAsSection: true))
        if let target = record.target { heading.append(ApprovalUI.target(target)) }
        heading.append(contentsOf: Self.warningsSection(record))
        var rows: [UIView] = [ApprovalUI.column(heading, gap: 12)]
        if let comparison = Self.comparisonSection(record) { rows.append(comparison) }
        if record.comparison == nil, let changes = record.changes {
            rows.append(ElicitationAuthorTextBlock.views(changes))
        }
        if let capabilities = Self.capabilitiesSection(record) { rows.append(capabilities) }
        if let explanation = record.explanation {
            rows.append(ElicitationAuthorTextBlock.explanation(explanation, expanded: explanationExpanded,
                didToggle: { [weak self] in self?.explanationExpanded = $0 }, relayout: relayout))
        }
        if !record.facts.isEmpty || ElicitationCardPresentation.moduleLine(record) != nil
            || record.preview != nil || record.dryRun != nil || record.sourceCode != nil {
            let disclosure = ApprovalUI.disclosure("Details", expanded: detailsExpanded, makeBody: { [weak self] open in
                guard let self, open else { return nil }
                return ApprovalUI.column(details(record, relayout: relayout))
            }, didToggle: { [weak self] in self?.detailsExpanded = $0 }, relayout: relayout)
            rows.append(ApprovalUI.block(nil, [disclosure]))
        }
        return rows
    }

    private func details(_ record: ElicitationRecord, relayout: @escaping (AskPageDisclosure) -> Void) -> [UIView] {
        var rows = record.facts.map(Self.factRow)
        if let module = ElicitationCardPresentation.moduleLine(record) { rows.append(Self.rowLabel(module)) }
        if let preview = record.preview {
            rows += [Self.rowLabel(preview.label), ApprovalUI.selectable(preview.text)]
        }
        if let dryRun = record.dryRun {
            rows += [Self.rowLabel("Dry run"), ApprovalUI.selectable(dryRun.summary)]
            rows += dryRun.would.map { ApprovalUI.selectable($0) }
            rows += dryRun.problems.map { ApprovalUI.text($0, AskPageFonts.body, ApprovalUI.Palette.amber) }
        }
        if let source = record.sourceCode {
            rows.append(ApprovalUI.disclosure("Source", expanded: sourceExpanded, makeBody: { open in
                open ? ApprovalHorizontalSource(source.text) : nil
            }, didToggle: { [weak self] in self?.sourceExpanded = $0 }, relayout: relayout))
        }
        return rows
    }

    static func warningsSection(_ record: ElicitationRecord) -> [UIView] {
        (record.warnings ?? []).map { ApprovalUI.text($0, AskPageFonts.body, ApprovalUI.Palette.amber) }
    }

    static func comparisonSection(_ record: ElicitationRecord) -> UIView? {
        guard let comparison = record.comparison else { return nil }
        var rows: [UIView] = comparison.note.map { [ApprovalUI.selectable($0)] } ?? []
        rows += comparison.rows.map(ElicitationComparisonRow.view)
        rows.append(ApprovalUI.selectable("Everything else is the same as \(comparison.against)."))
        return ApprovalUI.block("What changed", rows)
    }

    static func capabilitiesSection(_ record: ElicitationRecord) -> UIView? {
        record.capabilities.map { ApprovalUI.block("What it can do", $0.rows.map(factRow)) }
    }

    private static func rowLabel(_ label: String) -> UIView {
        ApprovalUI.text(label, AskPageFonts.meta, ApprovalUI.Palette.inkSoft)
    }

    static func factRow(_ fact: ElicitationRecord.Fact) -> UIView {
        ApprovalUI.column([rowLabel(fact.label), ApprovalUI.selectable(fact.value)], gap: 2)
    }
}

struct ElicitationComparisonRow {
    let row: ElicitationComparison.Row

    @MainActor var value: NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        func append(_ text: String, old: Bool = false, struck: Bool = false) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: AskPageFonts.body,
                .foregroundColor: old ? ApprovalUI.Palette.inkSoft : ApprovalUI.Palette.ink,
            ]
            if struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        switch row.change {
        case "changed":
            if let before = row.before { append(before, old: true, struck: true); append(" ") }
            if let after = row.after { append(after) }
        case "added": if let after = row.after { append("+ \(after)") }
        case "removed": if let before = row.before { append("− \(before)", old: true) }
        default: append([row.before, row.after].compactMap { $0 }.joined(separator: " "))
        }
        return result
    }

    @MainActor static func view(_ row: ElicitationComparison.Row) -> UIView {
        let value = Self(row: row).value
        let literal = ApprovalUI.selectable(value.string)
        literal.attributedText = value
        let column = ApprovalUI.column([ApprovalUI.text(row.label, AskPageFonts.meta, ApprovalUI.Palette.inkSoft), literal], gap: 2)
        return ApprovalAXGroup(column, spoken: row.accessibilityLabel)
    }
}

final class ApprovalHorizontalSource: UIScrollView {
    private let code: ApprovalLiteralText

    init(_ text: String) {
        code = ApprovalUI.selectable(text, .monospacedSystemFont(ofSize: 13, weight: .regular), wraps: false)
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        addSubview(code)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: code.sizeThatFits(CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)).height + 8)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = code.sizeThatFits(CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude))
        code.frame = CGRect(x: 0, y: 4, width: size.width, height: size.height)
        if contentSize != CGSize(width: size.width, height: size.height + 8) {
            contentSize = CGSize(width: size.width, height: size.height + 8)
        }
    }
}
