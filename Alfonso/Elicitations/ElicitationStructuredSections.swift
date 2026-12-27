import UIKit

/// Producer text stays literal. The change token controls styling, never the
/// authority or meaning of the words supplied on the card.
@MainActor enum ElicitationStructuredSections {
    static func warningsSection(_ record: ElicitationRecord) -> [UIView] {
        (record.warnings ?? []).map { ApprovalUI.text($0, AskPageFonts.body, ApprovalUI.Palette.amber) }
    }

    static func comparisonSection(_ record: ElicitationRecord) -> UIView? {
        guard let comparison = record.comparison else { return nil }
        var rows: [UIView] = comparison.note.map { [ApprovalUI.selectable($0)] } ?? []
        rows += comparison.rows.map(ElicitationComparisonRow.view)
        rows.append(ApprovalUI.selectable(String(localized: .Elicitations.approvalComparedWith(name: comparison.against))))
        return ApprovalUI.block(String(localized: .Elicitations.approvalChangedTitle), rows)
    }

    static func capabilitiesSection(_ record: ElicitationRecord) -> UIView? {
        record.capabilities.map { ApprovalUI.block(String(localized: .Elicitations.approvalCapabilities), $0.rows.map(factRow)) }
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

    @MainActor static func view(_ row: ElicitationComparison.Row) -> UIView { view(row, spoken: row.accessibilityLabel) }

    @MainActor static func view(_ row: ElicitationComparison.Row, spoken: String) -> UIView {
        let value = Self(row: row).value
        let literal = ApprovalUI.selectable(value.string)
        literal.attributedText = value
        let column = ApprovalUI.column([ApprovalUI.text(row.label, AskPageFonts.meta, ApprovalUI.Palette.inkSoft), literal], gap: 2)
        return ApprovalAXGroup(column, spoken: spoken)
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
