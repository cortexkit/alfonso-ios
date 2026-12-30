import UIKit

@MainActor
enum BellDrawing {
    typealias Ink = AgentPagePalette.UIColors
    static let meta = AgentBoardRow.Font.meta.ui
    static let question = AgentBoardRow.Font.question.ui
    static let heading = AgentBoardRow.Font.title.ui

    private enum SymbolStyle: Hashable {
        case font(UIFont)
        case points(CGFloat, UIImage.SymbolWeight, UIImage.SymbolScale)

        var configuration: UIImage.SymbolConfiguration {
            switch self {
            case .font(let font): .init(font: font)
            case let .points(size, weight, scale): .init(pointSize: size, weight: weight, scale: scale)
            }
        }
    }

    private struct SymbolKey: Hashable {
        let name: String
        let style: SymbolStyle
        let displayScale: CGFloat
    }

    // Keep the shared images as templates; each row still supplies its tint.
    private static var symbols: [SymbolKey: UIImage] = [:]

    static func image(_ name: String, font: UIFont) -> UIImage? { image(name, style: .font(font)) }

    static func image(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight, symbolScale: UIImage.SymbolScale) -> UIImage? {
        image(name, style: .points(pointSize, weight, symbolScale))
    }

    private static func image(_ name: String, style: SymbolStyle) -> UIImage? {
        let key = SymbolKey(name: name, style: style, displayScale: scale)
        if let image = symbols[key] { return image }
        guard let image = UIImage(systemName: name, withConfiguration: style.configuration) else { return nil }
        if symbols.count >= 256 { symbols.removeAll(keepingCapacity: true) }
        symbols[key] = image
        return image
    }

    static var scale: CGFloat {
        let scale = UITraitCollection.current.displayScale
        return scale > 0 ? scale : 3
    }
    static func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.up) / scale }
    static func line(_ font: UIFont) -> CGFloat { snap(font.lineHeight) }

    static func size(_ string: String, _ font: UIFont, _ width: CGFloat, tracking: CGFloat = 0) -> CGSize {
        let size = PaperText.size(string, font: font, width: width, tracking: tracking)
        let height = size.height <= PaperText.lineHeight(font) ? line(font) : snap(size.height)
        return CGSize(width: min(width, snap(size.width)), height: height)
    }

    static func label(_ string: String, font: UIFont, color: UIColor = Ink.ink,
                      frame: CGRect, traits: UIAccessibilityTraits = .staticText) -> UILabel {
        let label = PaperText.label(string, color: color)
        label.font = font
        label.frame = frame
        label.lineBreakStrategy = .standard
        label.accessibilityTraits = traits
        return label
    }

    static func button(_ title: String, font: UIFont, color: UIColor = Ink.inkSoft,
                       frame: CGRect, symbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.frame = frame
        button.setTitle(title, for: .normal)
        button.setTitleColor(color, for: .normal)
        button.tintColor = color
        button.titleLabel?.font = font
        if let symbol {
            button.setImage(image(symbol, font: font), for: .normal)
        }
        button.accessibilityLabel = title
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    static func symbol(_ name: String, font: UIFont, color: UIColor, frame: CGRect) -> UIImageView {
        let view = UIImageView(frame: frame)
        view.image = image(name, font: font)
        view.tintColor = color
        view.contentMode = .center
        view.isAccessibilityElement = false
        return view
    }

    /// The icon and text keep their own measured frames. UIButton's image
    /// and title insets would subtract from the text's wrapping width.
    static func labelledSymbolButton(_ title: String, font: UIFont, color: UIColor = Ink.inkSoft,
                                     frame: CGRect, symbol: String, iconFrame: CGRect, titleFrame: CGRect,
                                     multiline: Bool, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.frame = frame
        button.accessibilityLabel = title
        button.accessibilityTraits = .button
        button.isAccessibilityElement = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        let picture = Self.symbol(symbol, font: font, color: color, frame: iconFrame)
        picture.isUserInteractionEnabled = false
        let text = label(title, font: font, color: color, frame: titleFrame)
        text.numberOfLines = multiline ? 0 : 1
        text.isAccessibilityElement = false
        button.addSubview(picture)
        button.addSubview(text)
        return button
    }

    static func prose(_ text: String, project: ProjectInformation?, font: UIFont, color: UIColor,
                      spacing: CGFloat = 0, underlined: Bool = false) -> NSAttributedString {
        standardLineBreaks(MarkdownAttributedText.inline(TextReferenceLinks.markdown(text, project: project), font: font,
            lineSpacing: spacing, keepingLinks: true, color: color, linkColor: color,
            underlineLinks: underlined, preservingBaseFont: true))
    }

    /// Preserve inline styling and spacing while using the system's standard
    /// wrapping strategy, including its push-out of a lone last word.
    nonisolated static func standardLineBreaks(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            paragraph.lineBreakStrategy = .standard
            result.addAttribute(.paragraphStyle, value: paragraph.copy(), range: range)
        }
        return NSAttributedString(attributedString: result)
    }

    static func proseSize(_ text: NSAttributedString, width: CGFloat, font: UIFont,
                          lines: Int = 0, spacing: CGFloat = 0) -> CGSize {
        let rect = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let h = lines == 0 ? rect.height : min(rect.height, CGFloat(lines) * line(font) + CGFloat(lines - 1) * spacing)
        var textWidth = rect.width
        if lines > 0 && rect.height > h {
            let storage = NSTextStorage(attributedString: text)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = lines
            container.lineBreakMode = .byTruncatingTail
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            textWidth = manager.usedRect(for: container).width
        }
        return CGSize(width: min(width, snap(textWidth)), height: max(line(font), snap(h)))
    }

    static func hasLinks(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }
}

/// Prose wraps at the offered width. Its accessibility frame encloses only
/// the measured text, rather than the unused space at the end of the row.
final class BellProseLabel: UILabel {
    private let textWidth: CGFloat

    init(text: NSAttributedString, font: UIFont, measuredFrame frame: CGRect, layoutWidth: CGFloat, lines: Int) {
        textWidth = frame.width
        super.init(frame: CGRect(x: frame.minX, y: frame.minY, width: layoutWidth, height: frame.height))
        self.font = font
        numberOfLines = lines
        lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
        lineBreakStrategy = .standard
        attributedText = text
        // The text brings its own paragraph style, which would end a cut line without a sign that more follows.
        if lines != 0 { lineBreakMode = .byTruncatingTail }
        accessibilityLabel = text.string
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not from a nib") }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(CGRect(origin: .zero, size: CGSize(width: textWidth, height: bounds.height)), in: self) }
        set {}
    }
}

/// Send inline links through the app's shared link dispatcher.
/// A card remains tappable outside linked glyphs, and an expanded notice lets
/// the reader select its body even where there is no link.
final class BellProseView: UITextView, UITextViewDelegate {
    private let allowsSelection: Bool

    init(text: NSAttributedString, frame: CGRect, lines: Int = 0, allowsSelection: Bool = false, layoutWidth: CGFloat? = nil) {
        self.allowsSelection = allowsSelection
        super.init(frame: frame, textContainer: nil)
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.maximumNumberOfLines = lines
        textContainer.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
        if let layoutWidth {
            textContainer.widthTracksTextView = false
            textContainer.size = CGSize(width: layoutWidth, height: .greatestFiniteMagnitude)
        }
        isScrollEnabled = false
        isEditable = false
        isSelectable = true
        attributedText = text
        isAccessibilityElement = true
        accessibilityLabel = text.string
        accessibilityTraits = .staticText
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not from a nib") }

    override var accessibilityValue: String? { get { nil } set {} }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds, in: self) }
        set {}
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        if allowsSelection { return true }
        return link(at: point)
    }

    func link(at point: CGPoint) -> Bool {
        guard let range = characterRange(at: point) else { return false }
        let index = offset(from: beginningOfDocument, to: range.start)
        return index < attributedText.length && attributedText.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return nil }
        let words = textView.attributedText.attributedSubstring(from: textItem.range).string
        return UIAction { [weak textView] _ in ChatLinks.shared.open(ChatLinkTarget(url), words: words, source: textView) }
    }
}

/// A heading of the bell. The small button in it takes a finger that lands beside it, also outside the row.
final class BellHeadingView: UIView {
    weak var button: UIButton?

    private func isAtButton(_ point: CGPoint) -> Bool { button?.frame.insetBy(dx: -12, dy: -12).contains(point) == true }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || isAtButton(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { isAtButton(point) ? button : super.hitTest(point, with: event) }
}
