import UIKit

/// Measure at the card's actual width so a short explanation needs no button.
final class ApprovalExplanation: UIView {
    private let full: ApprovalLiteralText
    private let unbounded: UILabel
    private let excerpt: UILabel
    private let disclosure: UIView
    private var displayed: UIView?

    init(_ text: String, spoken: NSAttributedString?, expanded: Bool, didToggle: @escaping (Bool) -> Void, relayout: @escaping (AskPageDisclosure) -> Void) {
        @MainActor func selectable() -> ApprovalLiteralText {
            let view = ApprovalUI.selectable(text)
            if let spoken { view.accessibilityAttributedLabel = spoken }
            return view
        }
        full = selectable()
        unbounded = ApprovalUI.text(text)
        let excerpt = ApprovalUI.text(text)
        if let spoken { excerpt.accessibilityAttributedLabel = spoken }
        excerpt.numberOfLines = 4
        excerpt.lineBreakMode = .byTruncatingTail
        self.excerpt = excerpt
        disclosure = ApprovalUI.textDisclosure(expanded: expanded,
            makeBody: { $0 ? selectable() : excerpt }, didToggle: didToggle, relayout: relayout)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func content(for width: CGFloat) -> UIView {
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        return unbounded.sizeThatFits(size).height > excerpt.sizeThatFits(size).height ? disclosure : full
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content(for: size.width).sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let next = content(for: bounds.width)
        if displayed !== next {
            displayed?.removeFromSuperview()
            addSubview(next)
            accessibilityElements = [next]
            displayed = next
        }
        next.frame = bounds
        next.layoutIfNeeded()
    }
}
