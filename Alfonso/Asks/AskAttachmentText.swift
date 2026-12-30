import UIKit

/// Selectable text with no extra insets. Its enclosing reader owns scrolling.
final class AskAttachmentTextView: WholeTextView {
    var exposesFullTextExtent = false

    init(text: String, font: UIFont, color: UIColor) {
        super.init()
        self.text = text
        self.font = font
        textColor = color
        isSelectable = true
        accessibilityLabel = text
        accessibilityTraits = .staticText
        isAccessibilityElement = true
    }

    override var accessibilityValue: String? {
        get { nil }
        set { }
    }

    override var accessibilityFrame: CGRect {
        get { exposesFullTextExtent ? UIAccessibility.convertToScreenCoordinates(bounds, in: self) : super.accessibilityFrame }
        set { super.accessibilityFrame = newValue }
    }
}

final class AskAttachmentLiteralScroll: UIScrollView {
    enum Kind {
        case plain, columnar, source(line: Int?)
    }

    enum Layout { case attachment, chat }

    private let kind: Kind
    private let layout: Layout
    private let toolFile: Bool
    private let body: AskAttachmentTextView
    private var numbers: UILabel?
    private var note: UILabel?
    private var markedIndex: Int?
    private var pendingInitialPosition = true
    private var lastViewportSize: CGSize?

    /// `language` names the language of code, so that it gets its colors.
    init(text: String, kind: Kind, layout: Layout = .attachment, language: String? = nil, toolFile: Bool = false) {
        self.kind = kind
        self.layout = layout
        self.toolFile = toolFile
        let palette = AgentPagePalette.UIColors.self
        switch kind {
        case .plain:
            body = AskAttachmentTextView(text: text, font: .systemFont(ofSize: 17), color: palette.ink)
        case .columnar:
            body = AskAttachmentTextView(text: text, font: Self.mono, color: palette.ink)
            if language != nil {
                let colored = NSMutableAttributedString(string: text, attributes: [.font: Self.mono, .foregroundColor: palette.ink])
                CodeInk.color(colored, language: language, limit: 1 << 19)
                body.attributedText = colored
            }
        case .source(let line):
            let window = SourceWindow(text: text, line: line, toolFile: toolFile)
            let string = window.lines.joined(separator: "\n")
            body = AskAttachmentTextView(text: string, font: Self.mono, color: palette.ink)
            body.exposesFullTextExtent = layout == .chat
            numbers = AskPageUI.text(window.numbers, Self.mono, palette.inkFaint)
            numbers?.isAccessibilityElement = false
            note = window.note.map { AskPageUI.text($0, AskPageFonts.meta, palette.inkSoft) }
            markedIndex = window.markedIndex
            if let markedIndex = window.markedIndex {
                let start = window.lines.prefix(markedIndex).reduce(0) { $0 + $1.utf16.count + 1 }
                let styled = NSMutableAttributedString(string: string, attributes: [.font: Self.mono, .foregroundColor: palette.ink])
                styled.addAttribute(.backgroundColor, value: palette.amberWash,
                    range: NSRange(location: start, length: window.lines[markedIndex].utf16.count))
                body.attributedText = styled
                if toolFile, let numbers {
                    let gutter = NSMutableAttributedString(string: window.numbers, attributes: [
                        .font: Self.mono, .foregroundColor: palette.inkFaint
                    ])
                    let rows = window.numbers.split(separator: "\n")
                    let offset = rows.prefix(markedIndex).reduce(0) { $0 + $1.utf16.count + 1 }
                    gutter.addAttribute(.backgroundColor, value: palette.amberWash,
                        range: NSRange(location: offset, length: rows[markedIndex].utf16.count))
                    numbers.attributedText = gutter
                }
            }
        }
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        if let note { addSubview(note) }
        if let numbers { addSubview(numbers) }
        addSubview(body)
    }

    required init?(coder: NSCoder) { nil }

    private static var mono: UIFont { .monospacedSystemFont(ofSize: 13, weight: .regular) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewport = layout == .chat ? bounds.inset(by: adjustedContentInset).size : bounds.size
        guard viewport.width > 0, viewport.height > 0, viewport != lastViewportSize else { return }
        lastViewportSize = viewport
        let padding: CGFloat = switch kind { case .plain: 20; default: 16 }
        let available = CGSize(width: max(1, bounds.width - padding * 2), height: .greatestFiniteMagnitude)
        let plain = if case .plain = kind { true } else { false }
        let proposal = plain ? available : CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        let textSize = body.sizeThatFits(proposal)
        let numberSize = numbers?.sizeThatFits(proposal) ?? .zero
        let noteSize = note?.sizeThatFits(proposal) ?? .zero
        let numberWidth = numbers == nil ? 0 : numberSize.width + 12
        let noteHeight = note == nil ? 0 : noteSize.height + 8
        let width = max(noteSize.width, numberWidth + textSize.width)
        let height = noteHeight + textSize.height
        let x = plain ? padding : max(padding, (bounds.width - width) / 2)
        let y = plain ? 18 : max(padding, (viewport.height - height) / 2)
        note?.frame = CGRect(origin: CGPoint(x: x, y: y), size: noteSize)
        numbers?.frame = CGRect(origin: CGPoint(x: x, y: y + noteHeight), size: numberSize)
        body.frame = CGRect(origin: CGPoint(x: x + numberWidth, y: y + noteHeight), size: textSize)
        contentSize = CGSize(width: max(bounds.width, width + padding * 2), height: max(viewport.height, height + (plain ? 36 : 32)))
        if pendingInitialPosition {
            pendingInitialPosition = false
            if let markedIndex {
                let desired = toolFile
                    ? body.frame.minY + CGFloat(markedIndex) * Self.mono.lineHeight - viewport.height / 3
                    : CGFloat(max(0, markedIndex - 4)) * Self.mono.lineHeight + (note == nil ? 0 : 24)
                contentOffset.y = min(max(0, desired), contentSize.height - viewport.height)
            }
        }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        if layout == .chat, scrollReaderPage(for: direction) { return true }
        return super.accessibilityScroll(direction)
    }
}

extension UIScrollView {
    /// Uses the visible area inside the adjusted content insets for each
    /// scroll step, so a line at the edge is never skipped.
    func scrollReaderPage(for direction: UIAccessibilityScrollDirection, overlap: CGFloat = 20) -> Bool {
        let inset = adjustedContentInset
        let size = bounds.inset(by: inset).size
        let first = CGPoint(x: -inset.left, y: -inset.top)
        let last = CGPoint(x: max(first.x, contentSize.width - bounds.width + inset.right),
                           y: max(first.y, contentSize.height - bounds.height + inset.bottom))
        let stepX = max(size.width / 2, size.width - overlap)
        let stepY = max(size.height / 2, size.height - overlap)
        var next = contentOffset
        switch direction {
        case .down, .next: next.y = min(last.y, next.y + stepY)
        case .up, .previous: next.y = max(first.y, next.y - stepY)
        case .left: next.x = min(last.x, next.x + stepX)
        case .right: next.x = max(first.x, next.x - stepX)
        @unknown default: return false
        }
        guard next != contentOffset else { return false }
        setContentOffset(next, animated: false)
        setNeedsLayout()
        layoutIfNeeded()
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }
}
