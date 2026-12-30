import UIKit

/// The semantic fonts used by the vault list, form and confirmations. Width
/// and height are measured with the category of the window drawing the page.
@MainActor
enum SecretTypography {
    case title, cardTitle, row, body, detail, field, chip, action, meta, section

    func font(_ category: UIContentSizeCategory) -> UIFont {
        switch self {
        case .title: PaperText.font(.title2, category: category, weight: .semibold, design: .rounded)
        case .cardTitle: PaperText.font(.title3, category: category, weight: .semibold, design: .rounded)
        case .row, .action: PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        case .body: PaperText.font(.subheadline, category: category)
        case .detail: PaperText.font(.footnote, category: category)
        case .field: PaperText.font(.body, category: category)
        case .chip: PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)
        case .meta: PaperText.font(PaperText.font(.caption1, category: category).pointSize,
                                  weight: .medium, design: .rounded, monoDigits: true)
        case .section: PaperText.font(.caption1, category: category, weight: .bold, design: .rounded)
        }
    }
}

@MainActor
struct SecretLayout {
    typealias Palette = AgentPagePalette.UIColors
    enum Action { case plain, primary, secondary, destructive }

    let category: UIContentSizeCategory

    func text(_ string: String, _ style: SecretTypography, _ color: UIColor = Palette.ink,
              width: CGFloat, lines: Int = 0, tracking: CGFloat = 0, header: Bool = false,
              alignment: NSTextAlignment = .natural, selectable: Bool = false, font: UIFont? = nil) -> MenuBox {
        let font = font ?? style.font(category)
        let original = MenuBox.text(string, font, color, width: width, lines: lines, tracking: tracking,
                                    header: header, alignment: alignment, selectable: selectable)
        let scale = max(1, UITraitCollection.current.displayScale)
        let firstLine = ceil(font.lineHeight * scale) / scale
        let pitch: CGFloat? = if category.isAccessibilityCategory {
            style == .cardTitle ? floor(firstLine) : nil
        } else {
            switch style {
            case .body: (20.0 / 15.0) * font.pointSize
            case .meta: (16.0 / 12.0) * font.pointSize
            case .detail: (18.0 / 13.0) * font.pointSize
            default: nil
            }
        }
        let lineCount = lines == 1 ? 1 : max(1, (original.size.height / firstLine).rounded())
        let height = pitch.map { firstLine + (lineCount - 1) * $0 } ?? original.size.height
        return MenuBox(size: CGSize(width: original.size.width, height: height)) {
            let view: UIView
            if selectable {
                let text = SecretSelectableWords()
                text.backgroundColor = .clear
                text.textContainerInset = .zero
                text.textContainer.lineFragmentPadding = 0
                text.textContainer.maximumNumberOfLines = lines
                text.textContainer.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
                text.isScrollEnabled = false
                text.isEditable = false
                text.attributedText = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
                text.accessibilityLabel = string
                text.accessibilityTraits = .staticText
                view = text
            } else {
                let label = original.make()
                if tracking != 0, lineCount > 1, let tracked = label as? UILabel {
                    // Leave room for the typesetter's trailing tracking, but
                    // report the bounds of the words that actually draw.
                    let words = SecretTrackedLabel()
                    words.trailingSpace = 1 / scale
                    words.attributedText = tracked.attributedText
                    words.textColor = tracked.textColor
                    words.numberOfLines = tracked.numberOfLines
                    words.lineBreakStrategy = tracked.lineBreakStrategy
                    words.lineBreakMode = tracked.lineBreakMode
                    view = words
                } else { view = label }
            }
            if header { view.accessibilityTraits.insert(.header) }
            if let pitch, lineCount > 1 {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = max(0, pitch - font.lineHeight)
                paragraph.alignment = alignment
                paragraph.lineBreakStrategy = .standard
                var attributes = PaperText.attributes(font: font, tracking: tracking)
                attributes[.paragraphStyle] = paragraph
                attributes[.foregroundColor] = color
                let text = NSAttributedString(string: string, attributes: attributes)
                (view as? UILabel)?.attributedText = text
                (view as? UITextView)?.attributedText = text
            }
            return view
        }
    }

    /// A symbol. With a `site`, the website's own icon replaces the symbol
    /// once `siteIcons` has it, drawn inside the symbol's frame so the line
    /// never moves when the icon arrives.
    func icon(_ name: String, size: CGFloat, color: UIColor, weight: UIImage.SymbolWeight = .regular,
              label: String? = nil, site: String? = nil, siteIcons: SiteIconStore? = nil) -> MenuBox {
        guard let label else { return .icon(name, size: size, weight: weight, color: color) }
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        return MenuBox(size: image?.size ?? .zero) {
            let view = SiteIconSymbol(image: image, glyphSize: size)
            view.tintColor = color
            view.accessibilityLabel = label
            if let site, let siteIcons { view.show(site: site, from: siteIcons) }
            return view
        }
    }

    func button(_ title: String, _ kind: Action, width: CGFloat, compact: Bool = false, fullWidth: Bool = false,
                enabled: Bool = true, leading: MenuBox? = nil, trailing: MenuBox? = nil,
                accessibilityLabel: String? = nil, gap: CGFloat = 8, oneLineRadius: Bool = false,
                perform: @escaping () -> Void) -> MenuBox {
        let x: CGFloat = kind == .plain ? 0 : compact ? 12 : 18
        let y: CGFloat = kind == .plain ? 0 : compact ? 6 : 12
        let detail = compact ? SecretTypography.chip : .action
        let color: UIColor = switch kind {
        case .plain: Palette.inkSoft
        case .primary: Palette.paper
        case .secondary: Palette.ink
        case .destructive: Palette.brick
        }
        let accessories = [leading, trailing].compactMap { $0 }
        let accessoryWidth = accessories.reduce(0) { $0 + $1.size.width + gap }
        let label = text(title, detail, color, width: max(1, width - 2 * x - accessoryWidth), alignment: .center)
        let line = MenuBox.line([leading, label, trailing].compactMap { $0 }, gap: gap)
        let height = kind == .plain ? max(44, line.size.height) : line.size.height + 2 * y
        let content = line.inset(x: x, top: (height - line.size.height) / 2, bottom: (height - line.size.height) / 2,
                                 width: fullWidth ? width : nil, centered: true)
        let body: MenuBox
        if kind == .plain { body = content }
        else {
            let edge: UIColor = kind == .destructive ? Palette.brick.withAlphaComponent(0.45) : Palette.inkFaint.withAlphaComponent(0.6)
            // A label that wraps keeps the corners a one-line button has,
            // rather than turning into a tall pill.
            let oneLine = accessories.map(\.size.height).reduce(ceil(detail.font(category).lineHeight), max) + 2 * y
            let radius = oneLineRadius ? min(height, oneLine) / 2 : height / 2
            body = content.card(.init(radius: radius, fill: kind == .primary ? Palette.ink : Palette.card,
                                      border: .init(width: kind == .primary ? 0 : 1, color: edge), shadow: nil))
        }
        return body.secretAction(accessibilityLabel ?? title, enabled: enabled, perform: perform)
    }

    func chips<Value: Hashable>(_ label: String, choices: [Value], selected: Value, title: (Value) -> String,
                                width: CGFloat, enabled: Bool, choose: @escaping (Value) -> Void) -> MenuBox {
        let font = SecretTypography.chip.font(category)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var pieces: [(MenuBox, CGPoint)] = []
        for choice in choices {
            let isSelected = choice == selected
            let words = title(choice)
            let available = max(1, width - 28)
            let titleWidth = (words as NSString).size(withAttributes: [.font: font]).width
            // A single line that reaches the chip's edge ends on the last
            // glyph that fits next to the ellipsis, not at the row edge.
            let clipped = titleWidth > available ? Self.truncatedWidth(words, font: font, limit: available) : available
            let text = MenuBox.text(words, font, isSelected ? Palette.ink : Palette.inkSoft,
                                    width: clipped, lines: 1)
            let capsule = text.inset(x: 14, top: 8, bottom: 8)
            let button = capsule.card(.init(radius: capsule.size.height / 2,
                fill: isSelected ? Palette.ink.withAlphaComponent(0.14) : Palette.card,
                border: .init(width: isSelected ? 1 : 0.75,
                              color: isSelected ? Palette.ink.withAlphaComponent(0.4) : Palette.hairline), shadow: nil))
                .secretAction(words, enabled: enabled) { choose(choice) }
                .modifyingSecretView { if isSelected { $0.accessibilityTraits.insert(.selected) } }
            if x > 0, x + button.size.width > width {
                x = 0
                y += rowHeight + 8
                rowHeight = 0
            }
            pieces.append((button, CGPoint(x: x, y: y)))
            x += button.size.width + 8
            rowHeight = max(rowHeight, button.size.height)
        }
        return MenuBox.positioned(pieces, width: width, height: y + rowHeight).modifyingSecretView {
            $0.accessibilityContainerType = .semanticGroup
            $0.accessibilityLabel = label
        }
    }

    private static func truncatedWidth(_ text: String, font: UIFont, limit: CGFloat) -> CGFloat {
        var prefix = text[...]
        while !prefix.isEmpty {
            prefix = prefix.dropLast()
            let width = ((String(prefix) + "…") as NSString).size(withAttributes: [.font: font]).width
            if width <= limit { return min(limit, PaperText.drawingWidth(width)) }
        }
        return limit
    }

    func divider(width: CGFloat) -> MenuBox {
        let thickness = category.isAccessibilityCategory ? 1 : 1 / max(1, UITraitCollection.current.displayScale)
        return MenuBox(size: CGSize(width: width, height: thickness)) {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = Palette.hairline
            return view
        }
    }

    /// The lines saying where a secret is used. `sites` holds, in order, the
    /// website each `.destination` line names (nil for one with no website
    /// to ask), whose icon then stands in for the line's network symbol.
    func scopedDetails(_ details: [SecretScopeDetail], width: CGFloat, sites: [String?] = [],
                       siteIcons: SiteIconStore = .shared) -> MenuBox {
        let metrics = UIFontMetrics(forTextStyle: .subheadline)
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let iconWidth = metrics.scaledValue(for: 18, compatibleWith: traits)
        let gap = metrics.scaledValue(for: 8, compatibleWith: traits)
        var destinations = 0
        func line(_ words: String, detail: SecretScopeDetail, site: String? = nil) -> MenuBox {
            guard let symbol = detail.systemImage else { return text(words, .body, Palette.inkSoft, width: width) }
            let font = SecretTypography.body.font(category)
            let image = icon(symbol, size: font.pointSize, color: Palette.inkSoft, label: symbol == "network" ? "network" : nil,
                             site: site, siteIcons: siteIcons)
            let mark = image.inset(top: max(0, (font.lineHeight - image.size.height) / 2) + (category.isAccessibilityCategory ? 0 : 0.25),
                                   width: iconWidth, centered: true)
            return .line([mark, text(words, .body, Palette.inkSoft, width: width - iconWidth - gap)], gap: gap, centered: false)
        }
        let rows = details.map { detail in
            switch detail {
            case let .destination(words, explanation):
                let site = destinations < sites.count ? sites[destinations] : nil
                destinations += 1
                let destination = line(words, detail: detail, site: site)
                guard let explanation else { return destination }
                return MenuBox.column([destination, text(explanation, .detail, Palette.inkSoft, width: width - iconWidth - gap)
                    .inset(x: iconWidth + gap, width: width)], gap: 3, width: width)
            case let .location(words):
                return text(words, .body, Palette.inkSoft, width: width).inset(top: 4, width: width)
            case let .methods(words), let .program(words): return line(words, detail: detail)
            case let .unreadable(words): return text(words, .body, Palette.inkSoft, width: width)
            }
        }
        return .column(rows, gap: 8, width: width)
    }

    func warning(_ words: String, color: UIColor, width: CGFloat, selectable: Bool = false, bold: Bool = false) -> MenuBox {
        labeledSymbol("exclamationmark.triangle.fill", words: words, color: color, width: width, selectable: selectable, bold: bold)
    }

    /// A sentence that can be selected, beside its symbol, or the computer's reason in its place.
    func noted(_ symbol: String, _ note: TroubleNote, color: UIColor, width: CGFloat) -> MenuBox {
        guard note.trouble() != nil else {
            return labeledSymbol(symbol, words: note.text, color: color, width: width, selectable: true)
        }
        let icon = self.icon(symbol, size: PaperText.font(.subheadline, category: category).pointSize, color: color)
        let words = width - icon.size.width - 8
        let box = note.box(.subheadline, Palette.ink, width: words, category: category) {
            text($0, .body, Palette.ink, width: words, selectable: true)
        }
        return .line([icon, box], gap: 8, centered: false)
    }

    func labeledSymbol(_ symbol: String, words: String, color: UIColor, width: CGFloat, selectable: Bool,
                       bold: Bool = false) -> MenuBox {
        let font = PaperText.font(.subheadline, category: category, weight: bold ? .medium : .regular)
        let icon = self.icon(symbol, size: font.pointSize, color: color)
        let wordsBox = text(words, .body, selectable ? Palette.ink : color, width: width - icon.size.width - 8,
                            selectable: selectable, font: font)
        let line = MenuBox.line([icon, wordsBox], gap: 8, centered: false)
        return line.modifyingSecretView { view in
            // Read the sentence only once; the symbol is decorative.
            let glyphInset = symbol == "exclamationmark.triangle.fill" ? font.pointSize * 0.09 : max(0, (font.pointSize - 8) / 9)
            let frame = CGRect(x: glyphInset, y: 0, width: line.size.width - glyphInset, height: line.size.height)
            if selectable, let textView = view.subviews.last as? SecretSelectableWords {
                textView.readingFrame = frame
            } else {
                let reading = UIAccessibilityElement(accessibilityContainer: view)
                reading.accessibilityLabel = words
                reading.accessibilityTraits = .staticText
                reading.accessibilityFrameInContainerSpace = frame
                view.accessibilityElements = [reading]
            }
        }
    }
}

private final class SecretTrackedLabel: UILabel {
    var trailingSpace: CGFloat = 0
    override var accessibilityFrame: CGRect {
        get {
            let textBounds = CGRect(origin: bounds.origin, size: CGSize(width: max(0, bounds.width - trailingSpace), height: bounds.height))
            return UIAccessibility.convertToScreenCoordinates(textBounds, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

private final class SecretSelectableWords: UITextView {
    var readingFrame: CGRect?
    override var accessibilityValue: String? { get { nil } set { } }
    override var accessibilityFrame: CGRect {
        get {
            guard let readingFrame, let superview else { return super.accessibilityFrame }
            return UIAccessibility.convertToScreenCoordinates(readingFrame, in: superview)
        }
        set { super.accessibilityFrame = newValue }
    }
}

@MainActor
extension MenuBox {
    func modifyingSecretView(_ modify: @escaping (UIView) -> Void) -> Self {
        Self(size: size) {
            let view = make()
            modify(view)
            return view
        }
    }

    func secretAction(_ label: String, enabled: Bool = true, perform: @escaping () -> Void) -> Self {
        Self(size: size) {
            let button = SecretActionButton(type: .custom)
            let content = make()
            content.frame.size = size
            content.isUserInteractionEnabled = false
            button.setDrawing(content)
            button.accessibilityLabel = label
            button.isEnabled = enabled
            button.alpha = enabled ? 1 : 0.35
            button.setPress(perform)
            return button
        }
    }
}

class SecretActionButton: UIButton {
    /// Which of a row's buttons this is, when it has several. A drawn button
    /// takes over a new title and press only from one with the same id, so a
    /// finger that is already down never presses something else than it touched.
    var actionID: AnyHashable?
    private var press: (() -> Void)?
    private var drawing: UIView?

    func setDrawing(_ drawing: UIView?) {
        self.drawing?.removeFromSuperview()
        self.drawing = drawing
        if let drawing { addSubview(drawing) }
    }

    func setPress(_ press: (() -> Void)?) {
        if self.press == nil && press != nil {
            addTarget(self, action: #selector(pressed), for: .touchUpInside)
        } else if self.press != nil && press == nil {
            removeTarget(self, action: #selector(pressed), for: .touchUpInside)
        }
        self.press = press
    }

    func update(from button: SecretActionButton) {
        accessibilityLabel = button.accessibilityLabel
        accessibilityValue = button.accessibilityValue
        accessibilityTraits = button.accessibilityTraits
        isEnabled = button.isEnabled
        alpha = button.alpha
        setPress(button.press)
        setDrawing(button.drawing)
    }

    @objc private func pressed() {
        if isEnabled { press?() }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

/// A symbol, or the icon of the website it stands for once the store has it.
final class SiteIconSymbol: UIImageView, SiteIconWatcher {
    private let glyphSize: CGFloat
    private var symbol: UIImage?
    private var site: String?
    private weak var siteIcons: SiteIconStore?
    private var scrollWatch: NSKeyValueObservation?

    init(image: UIImage?, glyphSize: CGFloat) {
        self.glyphSize = glyphSize
        symbol = image
        super.init(image: image)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { nil }

    /// Shows `site`'s icon in place of the symbol whenever the store has
    /// it, and asks for it once this view is on screen. A view built after
    /// the icon arrived shows it at once, so a redraw never flashes the
    /// symbol.
    func show(site: String, from store: SiteIconStore) {
        self.site = site
        siteIcons = store
        store.watch(site, self)
        siteIconChanged()
    }

    func siteIconChanged() {
        guard let site, let icon = siteIcons?.image(for: site) else {
            image = symbol
            layer.cornerRadius = 0
            return
        }
        // The icon fits inside the symbol's frame, which the layout already
        // measured, so the row keeps its height and position.
        contentMode = .scaleAspectFit
        image = icon.withRenderingMode(.alwaysOriginal)
        layer.cornerRadius = 3
        layer.cornerCurve = .continuous
        clipsToBounds = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scrollWatch = nil
        guard window != nil, site != nil, !askIfVisible() else { return }
        // Mounted but scrolled out of sight: ask once the scroll brings it
        // into the window, so only icons a person can see are fetched.
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        guard let scroll = ancestor as? UIScrollView else { return }
        scrollWatch = scroll.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.askIfVisible() else { return }
                self.scrollWatch = nil
            }
        }
    }

    private func askIfVisible() -> Bool {
        guard let window, let site, let siteIcons else { return false }
        guard window.bounds.intersects(convert(bounds, to: window)) else { return false }
        siteIcons.want(site)
        return true
    }

    override var accessibilityIdentifier: String? { get { nil } set {} }
    override var accessibilityFrame: CGRect {
        get {
            UIAccessibility.convertToScreenCoordinates(CGRect(x: (bounds.width - glyphSize) / 2,
                y: (bounds.height - glyphSize) / 2, width: glyphSize, height: glyphSize), in: self)
        }
        set { }
    }
}

/// A native text input that exposes the placeholder as its value when empty.
/// Password characters never become an accessibility label or value.
final class SecretTextField: UITextField {
    var formLabel: String?

    override var accessibilityLabel: String? {
        get { formLabel }
        set { }
    }

    override var accessibilityValue: String? {
        get {
            guard let text, !text.isEmpty else { return placeholder }
            return isSecureTextEntry ? String(repeating: "•", count: text.count) : text
        }
        set { }
    }

    init(prompt: String, secure: Bool, form: Bool, contentType: UITextContentType? = nil) {
        super.init(frame: .zero)
        isSecureTextEntry = secure
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        if form, !secure { keyboardType = .asciiCapable }
        textContentType = contentType
        textColor = AgentPagePalette.UIColors.ink
        tintColor = AgentPagePalette.UIColors.ink
        attributedPlaceholder = NSAttributedString(string: prompt, attributes: [.foregroundColor: AgentPagePalette.UIColors.inkFaint])
        backgroundColor = .clear
        borderStyle = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Fields are built by the form.") }
}
