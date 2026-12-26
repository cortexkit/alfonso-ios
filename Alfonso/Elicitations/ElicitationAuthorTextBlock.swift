import UIKit

/// Producer prose is literal, without interpreting markup or endorsing it.
@MainActor enum ElicitationAuthorTextBlock {
    static func views(_ block: ElicitationRecord.AuthorText) -> UIView {
        ApprovalUI.block(block.label, [ApprovalUI.selectable(block.text)])
    }

    static func explanation(_ block: ElicitationRecord.AuthorText, expanded: Bool,
                            didToggle: @escaping (Bool) -> Void, relayout: @escaping (AskPageDisclosure) -> Void) -> UIView {
        ApprovalUI.block(block.label, [ApprovalExplanation(block.text, expanded: expanded, didToggle: didToggle, relayout: relayout)])
    }
}

/// Measure at the card's actual width so a short explanation needs no button.
private final class ApprovalExplanation: UIView {
    private let full: ApprovalLiteralText
    private let unbounded: UILabel
    private let excerpt: UILabel
    private let disclosure: UIView
    private var displayed: UIView?

    init(_ text: String, expanded: Bool, didToggle: @escaping (Bool) -> Void, relayout: @escaping (AskPageDisclosure) -> Void) {
        full = ApprovalUI.selectable(text)
        unbounded = ApprovalUI.text(text)
        let excerpt = ApprovalUI.text(text)
        excerpt.numberOfLines = 4
        excerpt.lineBreakMode = .byTruncatingTail
        self.excerpt = excerpt
        disclosure = ApprovalUI.textDisclosure(expanded: expanded,
            makeBody: { $0 ? ApprovalUI.selectable(text) : excerpt }, didToggle: didToggle, relayout: relayout)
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
