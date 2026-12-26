import UIKit

/// The words a card's temporary preview section uses. Desktop shows the same
/// lines, with "this computer" where the phone says "this device".
enum TransientPreviewWords {
    static let shownHereSpoken = "shown only on this device while open"
    static let shownHere = " · " + shownHereSpoken
    static let opening = "Opening the preview…"
    static let changed = "This request changed. Review it again."
    static let failed = "The preview couldn't be opened. Nothing was approved."
    static let tryAgain = "Try again"
}

/// A card's temporary preview: its label in the section caption, then a box
/// holding the text, or the state of its open.
///
/// The text is shown whole, in a box that grows to its full height inside the
/// card's scrolling page. It can't be selected, copied, dragged or tapped, so
/// it never reaches the pasteboard. VoiceOver reads the caption, any line
/// about a changed request, and the box's contents as one element; a
/// "Try again" button is the only other element.
final class TransientPreviewSection: UIView {
    enum Body {
        case opening
        case text(String)
        case failed(retry: () -> Void)
    }

    private typealias Palette = AgentPagePalette.UIColors
    private let stack: AskPageColumn
    private let caption: UILabel
    private let box: UIView
    private let retry: AskPageButton?
    private lazy var reading = UIAccessibilityElement(accessibilityContainer: self)

    init(label: String, changed: Bool, body: Body, traits: UITraitCollection) {
        caption = Self.caption(label)
        let changedLine = changed
            ? AskPageUI.caption(TransientPreviewWords.changed, symbol: "exclamationmark.triangle",
                                font: AskPageFonts.body, color: Palette.amber)
            : nil
        let content: UIView
        let spoken: String
        switch body {
        case .opening:
            content = ApprovalUI.progress(TransientPreviewWords.opening)
            spoken = TransientPreviewWords.opening
            retry = nil
        case let .text(text):
            content = TransientPreviewTextView(text, font: Self.font(traits), ink: Palette.ink)
            spoken = text
            retry = nil
        case let .failed(action):
            let button = ApprovalUI.capsule(TransientPreviewWords.tryAgain, traits: traits, compact: true, action: action)
            content = AskPageColumn([.init(view: ApprovalUI.warning(TransientPreviewWords.failed)),
                                     .init(view: button, before: 10, fillsWidth: false)])
            spoken = TransientPreviewWords.failed
            retry = button
        }
        box = AskPageCard(content, radius: 18)
        var rows: [AskPageColumn.Row] = [.init(view: caption, inset: 2)]
        if let changedLine { rows.append(.init(view: changedLine, before: 8, inset: 2)) }
        rows.append(.init(view: box, before: 8))
        stack = AskPageColumn(rows)
        super.init(frame: .zero)
        addSubview(stack)
        reading.accessibilityTraits = .staticText
        reading.accessibilityLabel = (["\(label), \(TransientPreviewWords.shownHereSpoken)."]
            + (changed ? [TransientPreviewWords.changed] : []) + [spoken]).joined(separator: " ")
        accessibilityElements = [reading] + (retry.map { [$0] } ?? [])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// The size of the code-like text on approval cards, monospaced, grown
    /// with the reader's text size.
    static func font(_ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular), compatibleWith: traits)
    }

    /// The label in the section-caption style, then the note that the text is
    /// shown only here.
    private static func caption(_ label: String) -> UILabel {
        let caption = AskPageUI.section(label)
        let text = NSMutableAttributedString(string: label.uppercased(), attributes: [
            .font: AskPageFonts.section, .foregroundColor: Palette.inkSoft, .kern: 1.1,
        ])
        text.append(NSAttributedString(string: TransientPreviewWords.shownHere, attributes: [
            .font: AskPageFonts.meta, .foregroundColor: Palette.inkSoft,
        ]))
        caption.attributedText = text
        return caption
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { stack.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        stack.frame = bounds
        stack.layoutIfNeeded()
        reading.accessibilityFrameInContainerSpace = caption.frame.union(box.frame)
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

    override var canBecomeFirstResponder: Bool { false }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: max(0, size.width), height: super.sizeThatFits(size).height)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
}
