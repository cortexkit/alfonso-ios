import UIKit

/// A request's private text below its label. VoiceOver reads both as one element, and nothing of the text while the text is covered.
final class TransientPreviewBlock: UIView {
    private let label: String, text: TransientPreviewTextView, content: UIView

    init(label: String, text: TransientPreviewTextView) {
        (self.label, self.text, content) = (label, text, ApprovalUI.block(label, [text]))
        super.init(frame: .zero)
        addSubview(content)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var accessibilityLabel: String? {
        get { text.isHidden ? label : "\(label). \(text.text ?? "")" }
        set {}
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
        content.layoutIfNeeded()
    }
}

/// A temporary preview's text, exactly as opened: monospaced, with tabs as
/// visible indents and line breaks kept, wrapping long lines. It takes no
/// touches at all, so the text can't be selected, copied, dragged, looked up
/// or opened as a link, and nothing in it is detected as data.
final class TransientPreviewTextView: WholeTextView {
    init(_ value: String, font: UIFont, ink: UIColor) {
        super.init()
        isSelectable = false
        isUserInteractionEnabled = false
        isFindInteractionEnabled = false
        dataDetectorTypes = []
        textDragInteraction?.isEnabled = false
        textContainer.lineBreakMode = .byWordWrapping
        isAccessibilityElement = false
        // A tab advances to the next multiple of four characters, as code
        // editors show it, rather than collapsing to one space.
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
        paragraph.lineBreakMode = .byWordWrapping
        attributedText = NSAttributedString(string: value, attributes: [
            .font: font, .foregroundColor: ink, .paragraphStyle: paragraph,
        ])
    }

    /// The size of the code-like text on approval cards, grown with the reader's text size.
    static func font(_ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular), compatibleWith: traits)
    }

    override var canBecomeFirstResponder: Bool { false }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: max(0, size.width), height: super.sizeThatFits(size).height)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
}
