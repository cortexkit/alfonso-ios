import UIKit

/// A kept draft can be read and copied without reopening the ask's editors.
final class AskDraftCard: UIView {
    private let actions: AskPageControlSlot
    private let actionColumn = AskPageColumn()
    private let bodyColumn: AskPageColumn
    private let content: AskPageCard
    private let copy: () -> Void
    private let discard: () -> Void
    private let relayout: (UIView) -> Void
    private let traits: UITraitCollection

    init(text: String, traits: UITraitCollection, copy: @escaping () -> Void,
         discard: @escaping () -> Void, relayout: @escaping (UIView) -> Void) {
        self.traits = traits
        self.copy = copy
        self.discard = discard
        self.relayout = relayout
        let actions = AskPageControlSlot()
        self.actions = actions
        let heading = AskPageUI.text(String(localized: .Asks.draftHeading), .preferredFont(forTextStyle: .headline, compatibleWith: traits))
        heading.accessibilityTraits.insert(.header)
        let body = AskPageUI.text(text, .preferredFont(forTextStyle: .body, compatibleWith: traits))
        let bodyColumn = AskPageUI.column([heading, body, actions], gap: 12)
        self.bodyColumn = bodyColumn
        content = AskPageCard(bodyColumn, radius: 18)
        super.init(frame: .zero)
        addSubview(content)
        showActions(confirming: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func showActions(confirming: Bool) {
        let first = button(confirming ? String(localized: .Asks.draftCancel) : String(localized: .Asks.draftCopy)) { [weak self] in
            guard let self else { return }
            if confirming { showActions(confirming: false) } else { copy() }
        }
        let second = button(confirming ? String(localized: .Asks.draftConfirmDiscard) : String(localized: .Asks.draftDiscard), destructive: true) { [weak self] in
            guard let self else { return }
            if confirming { discard() } else { showActions(confirming: true) }
        }
        let row: UIView
        if traits.preferredContentSizeCategory.isAccessibilityCategory {
            actionColumn.setRows([.init(view: first, fillsWidth: false), .init(view: second, before: 4, fillsWidth: false)])
            row = actionColumn
        } else {
            row = AskPageLine(leading: first, body: second, gap: 8, fitsContent: true)
        }
        actions.show(row)
        bodyColumn.invalidateMeasurements()
        relayout(actions)
    }

    private func button(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> AskPageButton {
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let label = AskPageUI.text(title, font, destructive ? AskPageUI.Palette.brick : AskPageUI.Palette.ink)
        label.textAlignment = .center
        let size = label.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
        let drawing = AskPageCard(label, radius: 12, fill: .secondarySystemFill, stroke: .clear, inset: 4, castsShadow: false)
        return AskPageButton(title, content: drawing,
                             size: CGSize(width: ceil(size.width) + 24, height: max(44, ceil(size.height) + 8)), action: action)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}

/// A lost or unreachable ask has no record to draw, but its local draft still does.
final class AskDraftFallback: UIScrollView {
    private let column = AskPageColumn(padding: .init(top: 6, left: 18, bottom: 24, right: 18))

    init(draft: PreservedDraft, traits: UITraitCollection, copy: @escaping () -> Void, discard: @escaping () -> Void) {
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        let question = AskPageUI.text(draft.question, .preferredFont(forTextStyle: .title3, compatibleWith: traits))
        let card = AskDraftCard(text: draft.text, traits: traits, copy: copy, discard: discard) { [weak self] _ in
            self?.column.invalidateMeasurements()
            self?.setNeedsLayout()
        }
        column.setRows([.init(view: question), .init(view: card, before: 22)])
        addSubview(column)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = column.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        column.frame = CGRect(origin: .zero, size: size)
        if contentSize != size { contentSize = size }
    }
}
