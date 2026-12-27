import UIKit

/// Typography for the ask page's controls and labels.
@MainActor enum AskPageFonts {
    static let option = rounded(16, .semibold)
    static let action = rounded(15, .semibold)
    static let body = AskPageProse.body.font
    static let meta = AgentBoardRow.Font.meta.ui
    static let section = rounded(12, .bold)
    static let question = AskPageProse.question.font

    private static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        return system.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? system
    }
}

/// Positions ask content without requesting text baselines. In particular, a
/// long Markdown body is measured at its available width, as an ordinary view.
final class AskPageColumn: UIView {
    struct Row {
        let view: UIView
        var before: CGFloat = 0
        var inset: CGFloat = 0
        var alignment: NSTextAlignment = .left
        var fillsWidth = true
    }

    private var rows: [Row] = []
    private let padding: UIEdgeInsets
    private var measured: (width: CGFloat, size: CGSize, frames: [CGRect])?

    init(_ rows: [Row] = [], padding: UIEdgeInsets = .zero) {
        self.padding = padding
        super.init(frame: .zero)
        setRows(rows)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func setRows(_ rows: [Row]) {
        let next = Set(rows.map { ObjectIdentifier($0.view) })
        subviews.filter { !next.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        self.rows = rows
        for row in rows where row.view.superview !== self { addSubview(row.view) }
        accessibilityElements = rows.map(\.view)
        invalidateMeasurements()
    }

    func invalidateMeasurements() {
        measured = nil
        setNeedsLayout()
    }

    func replaceTrailingRows(after count: Int, with tail: [Row]) {
        setRows(Array(rows.prefix(count)) + tail)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        measure(width: size.width).size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (row, frame) in zip(rows, measure(width: bounds.width).frames) { row.view.frame = frame }
    }

    private func measure(width: CGFloat) -> (width: CGFloat, size: CGSize, frames: [CGRect]) {
        if let measured, measured.width == width { return measured }
        var y = padding.top
        var frames: [CGRect] = []
        for row in rows {
            let available = max(0, width - padding.left - padding.right - row.inset * 2)
            let fitted = row.view.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
            let w = row.fillsWidth ? available : min(available, fitted.width)
            let space = available - w
            let x = padding.left + row.inset + (row.alignment == .right ? space : row.alignment == .center ? space / 2 : 0)
            y += row.before
            frames.append(CGRect(x: x, y: y, width: w, height: fitted.height))
            y += fitted.height
        }
        let result = (width, CGSize(width: width, height: y + padding.bottom), frames)
        measured = result
        return result
    }
}

/// A card surface for an ask section or control.
final class AskPageCard: UIView {
    private let content: UIView
    private let stroke: UIColor
    private let inset: CGFloat
    private let isCapsule: Bool

    init(_ content: UIView, radius: CGFloat, fill: UIColor = AgentPagePalette.UIColors.card,
         stroke: UIColor = AgentPagePalette.UIColors.hairline, inset: CGFloat = 14,
         castsShadow: Bool = true, isCapsule: Bool = false) {
        self.content = content
        self.stroke = stroke
        self.inset = inset
        self.isCapsule = isCapsule
        super.init(frame: .zero)
        backgroundColor = fill
        layer.cornerRadius = radius
        layer.cornerCurve = isCapsule ? .circular : .continuous
        layer.borderWidth = 0.75
        if castsShadow {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.045
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        addSubview(content)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = max(0, size.width - inset * 2)
        return CGSize(width: size.width, height: content.sizeThatFits(CGSize(width: width, height: size.height)).height + inset * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isCapsule { layer.cornerRadius = bounds.height / 2 }
        layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
        if layer.shadowOpacity > 0 { layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath }
        content.frame = bounds.insetBy(dx: inset, dy: inset)
    }
}

/// Keeps the header mounted and measures new copy at its final width before it becomes visible.
final class AskPageDisclosure: UIView {
    private let header: AskPageButton
    private let gap: CGFloat
    private let bodyFirst: Bool
    private let makeBody: (Bool) -> UIView?
    private let updateHeader: (AskPageButton, Bool) -> Void
    private let didToggle: (Bool) -> Void
    private let relayout: (AskPageDisclosure) -> Void
    private var body: UIView?
    private(set) var isOpen: Bool
    private var transitioning = false
    private var queuedToggle = false

    init(_ label: String, header content: UIView, isOpen: Bool, gap: CGFloat, bodyFirst: Bool = false,
         updateHeader: @escaping (AskPageButton, Bool) -> Void = { _, _ in },
         makeBody: @escaping (Bool) -> UIView?, didToggle: @escaping (Bool) -> Void,
         relayout: @escaping (AskPageDisclosure) -> Void) {
        var action: (() -> Void)?
        header = AskPageButton(label, content: content) { action?() }
        self.isOpen = isOpen
        self.gap = gap
        self.bodyFirst = bodyFirst
        self.updateHeader = updateHeader
        self.makeBody = makeBody
        self.didToggle = didToggle
        self.relayout = relayout
        super.init(frame: .zero)
        addSubview(header)
        action = { [weak self] in self?.toggle() }
        let body = makeBody(isOpen)
        if let body { addSubview(body) }
        install(body)
        updateHeader(header, isOpen)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func install(_ body: UIView?) {
        self.body?.removeFromSuperview()
        self.body = body
        if let body { accessibilityElements = bodyFirst ? [body, header] : [header, body] }
        else { accessibilityElements = [header] }
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let frames = self.frames(at: size.width, body: body)
        return CGSize(width: size.width, height: max(frames.header.maxY, frames.body.maxY))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frames = self.frames(at: bounds.width, body: body)
        header.frame = frames.header
        body?.frame = frames.body
    }

    private func frames(at width: CGFloat, body: UIView?) -> (header: CGRect, body: CGRect) {
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        let headerHeight = header.sizeThatFits(size).height
        let bodyHeight = body?.sizeThatFits(size).height ?? 0
        let spacing = body == nil ? 0 : gap
        return (CGRect(x: 0, y: bodyFirst ? bodyHeight + spacing : 0, width: width, height: headerHeight),
                CGRect(x: 0, y: bodyFirst ? 0 : headerHeight + spacing, width: width, height: bodyHeight))
    }

    private func toggle() {
        if transitioning {
            queuedToggle.toggle()
            return
        }
        transitioning = true
        let opening = !isOpen
        let previousBody = body
        let nextBody = makeBody(opening)
        let animated = window != nil && bounds.width > 0 && UIView.areAnimationsEnabled
            && !UIAccessibility.isReduceMotionEnabled
        let bodyAcceptsTouches = nextBody?.isUserInteractionEnabled ?? false
        let hidesBodyAccessibility = nextBody?.accessibilityElementsHidden ?? false
        didToggle(opening)
        UIView.performWithoutAnimation {
            if let nextBody {
                nextBody.alpha = animated ? 0 : 1
                if animated {
                    nextBody.isUserInteractionEnabled = false
                    nextBody.accessibilityElementsHidden = true
                }
                nextBody.frame = frames(at: bounds.width, body: nextBody).body
                addSubview(nextBody)
                nextBody.layoutIfNeeded()
            }
        }
        let layout = {
            self.isOpen = opening
            self.install(nextBody)
            self.updateHeader(self.header, opening)
            self.relayout(self)
        }
        guard animated else {
            UIView.performWithoutAnimation(layout)
            finishToggle()
            return
        }
        // Fade the copy at full height, not while the space for it is changing.
        // A text line never has to pass through a moving clip edge.
        let resize = {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .curveEaseInOut],
                           animations: layout) { _ in
                guard let nextBody else { self.finishToggle(); return }
                UIView.animate(withDuration: 0.05, delay: 0, options: .allowUserInteraction) {
                    nextBody.alpha = 1
                } completion: { _ in
                    nextBody.isUserInteractionEnabled = bodyAcceptsTouches
                    nextBody.accessibilityElementsHidden = hidesBodyAccessibility
                    self.finishToggle()
                }
            }
        }
        if let previousBody {
            previousBody.isUserInteractionEnabled = false
            previousBody.accessibilityElementsHidden = true
            UIView.animate(withDuration: 0.05, delay: 0, options: .allowUserInteraction) {
                previousBody.alpha = 0
            } completion: { _ in resize() }
        } else { resize() }
    }

    private func finishToggle() {
        transitioning = false
        if queuedToggle {
            queuedToggle = false
            toggle()
        }
    }
}

/// The layout uses the symbol's unrotated size so the header text does not shift as it turns.
final class AskPageDisclosureChevron: UIView {
    private let image: UIImageView
    private let angle: CGFloat

    init(_ symbol: String, angle: CGFloat, color: UIColor) {
        image = AskPageUI.symbol(symbol, font: AskPageFonts.meta, color: color)
        self.angle = angle
        super.init(frame: .zero)
        addSubview(image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func setOpen(_ isOpen: Bool) { image.transform = isOpen ? CGAffineTransform(rotationAngle: angle) : .identity }

    override func sizeThatFits(_ size: CGSize) -> CGSize { image.image?.size ?? .zero }

    override func layoutSubviews() {
        super.layoutSubviews()
        image.bounds = CGRect(origin: .zero, size: image.image?.size ?? .zero)
        image.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// A control with separately drawn content, so neither images nor labels
/// intercept the tap. Its accessibility representation is the whole control.
final class AskPageButton: UIControl {
    private let content: UIView
    private let fixedSize: CGSize?
    private let action: () -> Void
    private let disabledOpacity: CGFloat

    init(_ label: String, content: UIView, size: CGSize? = nil, enabled: Bool = true,
         traits: UIAccessibilityTraits = [], disabledOpacity: CGFloat = 1, action: @escaping () -> Void) {
        self.content = content
        self.fixedSize = size
        self.action = action
        self.disabledOpacity = disabledOpacity
        super.init(frame: .zero)
        addSubview(content)
        content.isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = label
        accessibilityTraits = [.button, traits]
        setEnabled(enabled)
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) }
        content.alpha = enabled ? 1 : disabledOpacity
    }

    override var isHighlighted: Bool {
        didSet { content.alpha = isHighlighted ? 0.7 : (isEnabled ? 1 : disabledOpacity) }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        action()
        return true
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { fixedSize ?? content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}

@MainActor enum AskPageUI {
    typealias Palette = AgentPagePalette.UIColors
    typealias Row = AskPageColumn.Row

    static func text(_ text: String, _ font: UIFont = AskPageFonts.body, _ color: UIColor = Palette.ink) -> UILabel {
        let view = UILabel()
        view.text = text
        view.font = font
        view.textColor = color
        view.numberOfLines = 0
        view.lineBreakStrategy = .standard
        return view
    }

    static func section(_ text: String) -> UILabel {
        let label = Self.text(text.uppercased(), AskPageFonts.section, Palette.inkSoft)
        label.attributedText = NSAttributedString(string: text.uppercased(), attributes: [.kern: 1.1])
        return label
    }

    static func nameProse(in view: UIView) {
        guard !view.isAccessibilityElement else { return }
        var replacesChild = false
        let originalChildren: [Any] = if view is MarkdownProseView || view is AskDiagramProseView || view is MentionProseView
            || view is AskPageInlineProse { view.subviews }
            else { view.accessibilityElements ?? view.subviews }
        let elements = originalChildren.map { child -> Any in
            guard let child = child as? UIView else { return child }
            if let prose = child as? SelectableMarkdownTextView, !prose.textStorage.string.isEmpty {
                let label = MentionDraft.plainText(of: prose.textStorage)
                if ChatLinks.targets(in: prose.textStorage).isEmpty {
                    let text = UIAccessibilityElement(accessibilityContainer: view)
                    text.accessibilityLabel = label
                    text.accessibilityTraits = .staticText
                    let scale = max(view.traitCollection.displayScale, 1)
                    let size = CGSize(width: ceil(prose.frame.width * scale) / scale, height: ceil(prose.frame.height * scale) / scale)
                    text.accessibilityFrameInContainerSpace = CGRect(origin: prose.frame.origin, size: size)
                    replacesChild = true
                    return text
                }
                prose.accessibilityLabel = label
                return prose
            }
            nameProse(in: child)
            return child
        }
        if replacesChild { view.accessibilityElements = elements }
    }

    static func markdown(_ text: String, style: ProseStyle, project: ProjectInformation?, mentions: MentionDisplaySnapshot,
                         virtualizesParagraphs: Bool = true, linkScope: ChatLinkScope? = nil,
                         diagrams: AskProseDiagrams? = nil) -> UIView {
        let linked = TextReferenceLinks.markdown(text, project: project)
        if let diagrams {
            return AskDiagramProseView(markdown: linked, measurementMarkdown: text, diagrams: diagrams,
                                       mentions: mentions, style: .page(style), linkScope: linkScope)
        }
        if linked == text, !text.contains("@"), !text.contains("]("), !text.contains("<") {
            let blocks = MarkdownBlock.parse(text, lineBreaks: .kept)
            let paragraphs = blocks.compactMap { block -> String? in
                if case let .paragraph(text) = block { return text }
                return nil
            }
            if paragraphs.count == blocks.count, !paragraphs.isEmpty {
                if virtualizesParagraphs, paragraphs.count >= 12, style.font != AskPageFonts.question {
                    return AskPageParagraphsView(paragraphs, style: style, mentions: mentions)
                }
                var strings: [String: NSAttributedString] = [:]
                let labels = paragraphs.map { paragraph -> UIView in
                    if strings[paragraph] == nil {
                        strings[paragraph] = standardParagraphs(MarkdownAttributedText.inline(paragraph, font: style.font,
                            lineSpacing: style.lineSpacing, keepingLinks: true, mentions: mentions, color: style.color,
                            linkColor: style.linkColor, underlineLinks: true, preservingBaseFont: true))
                    }
                    let label = AskPageProseLabel()
                    label.numberOfLines = 0
                    label.font = style.font
                    label.balancesLines = style.font == AskPageFonts.question
                    label.lineBreakStrategy = .standard
                    label.attributedText = strings[paragraph]
                    return label
                }
                return column(labels, gap: MarkdownProseView.blockSpacing)
            }
        }
        return MarkdownProseView(markdown: linked, measurementMarkdown: text, mentions: mentions, style: .page(style), linkScope: linkScope)
    }

    nonisolated static func standardParagraphs(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            paragraph.lineBreakStrategy = .standard
            result.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
        return result
    }

    static func rows(_ views: [UIView], gap: CGFloat, inset: CGFloat = 0, alignment: NSTextAlignment = .left,
                     fillsWidth: Bool = false) -> [Row] {
        views.enumerated().map { i, view in Row(view: view, before: i == 0 ? 0 : gap, inset: inset,
            alignment: alignment, fillsWidth: fillsWidth || !(view is UILabel || view is AskPageCaption)) }
    }

    static func column(_ views: [UIView], gap: CGFloat = 10) -> AskPageColumn {
        AskPageColumn(rows(views, gap: gap))
    }

    static func block(_ title: String?, _ views: [UIView]) -> AskPageColumn {
        let card = AskPageCard(column(views), radius: 18)
        let rows = title.map { [Row(view: section($0), inset: 2, fillsWidth: false), Row(view: card, before: 8)] }
        return AskPageColumn(rows ?? [Row(view: card)])
    }

    static func symbol(_ name: String, font: UIFont, color: UIColor) -> UIImageView {
        // A font that grows with the person's text size makes the symbol grow once more when it is drawn, over the words beside it.
        let fixed = UIFont(descriptor: font.fontDescriptor, size: font.pointSize)
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: fixed)))
        image.tintColor = color
        image.contentMode = .center
        image.isAccessibilityElement = false
        return image
    }

    /// A symbol, or while its action is on its way a spinner of the glyph's
    /// size in its place, so the line keeps its measure. The spinner is no
    /// taller than the font's line, which a glyph can exceed by a fraction of
    /// a point; it would otherwise draw past the row's top.
    static func mark(_ symbol: String, font: UIFont, color: UIColor, sending: Bool) -> UIView {
        let icon = Self.symbol(symbol, font: font, color: color)
        guard sending else { return icon }
        let size = icon.image?.size ?? .zero
        return AskSendIndicator(color: color, diameter: min(size.width, size.height, font.lineHeight))
    }

    static func caption(_ text: String, symbol: String, font: UIFont = AskPageFonts.meta,
                        color: UIColor = Palette.inkSoft, gap: CGFloat = 6, sending: Bool = false,
                        sendingText: String? = nil) -> UIView {
        let label = sendingText.map { AskSendingLabel($0, measuring: text, font: font, color: color) }
            ?? Self.text(text, font, color)
        let icon = Self.symbol(symbol, font: font, color: color)
        let glyphSize = icon.image?.size ?? .zero
        let mark: UIView = sending ? AskSendIndicator(color: color, diameter: min(glyphSize.width, glyphSize.height)) : icon
        return AskPageCaption(label: label, icon: mark, symbol: symbol, width: glyphSize.width,
                              gap: gap, font: font, text: sendingText ?? text)
    }

    /// The primary action at the bottom of an ask section.
    static func capsule(_ label: String, armed: Bool = false, enabled: Bool, sending: Bool = false,
                        showsSendingLabel: Bool = false, action: @escaping () -> Void) -> AskPageButton {
        let ink = armed ? Palette.onAmber : Palette.paper
        let text = text(label, AskPageFonts.action, ink)
        let size = text.sizeThatFits(CGSize(width: 480, height: 100))
        let drawing: UIView = if sending { AskSendingCapsuleContent(color: ink, showsLabel: showsSendingLabel) } else { text }
        let content = AskPageCard(drawing, radius: (size.height + 18) / 2,
                                  fill: armed ? Palette.amber : Palette.ink, stroke: .clear, inset: 0,
                                  castsShadow: false, isCapsule: true)
        // Fade the ink and the label separately so the disabled label reads
        // as faded on its own capsule, not as paper over the page.
        content.layer.allowsGroupOpacity = false
        text.textAlignment = .center
        let spoken = sending ? (showsSendingLabel ? String(localized: .Asks.actionSendingAccessibility) : String(localized: .Asks.answerSendingAccessibility)) : label
        return AskPageButton(spoken, content: content, size: CGSize(width: size.width + 32, height: size.height + 18),
                              enabled: enabled, disabledOpacity: sending ? 1 : 0.35, action: action)
    }
}

/// Keep the original line's measurement when the sending text replaces it.
private final class AskSendingLabel: UILabel {
    private let resting: UILabel

    init(_ text: String, measuring: String, font: UIFont, color: UIColor) {
        resting = AskPageUI.text(measuring, font, color)
        super.init(frame: .zero)
        self.text = text
        self.font = font
        textColor = color
        numberOfLines = 0
    }

    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize { resting.sizeThatFits(size) }
}

private final class AskSendingCapsuleContent: UIView {
    private let spinner: AskSendIndicator
    private let label: UILabel?

    init(color: UIColor, showsLabel: Bool) {
        spinner = AskSendIndicator(color: color, diameter: 16)
        label = showsLabel ? AskPageUI.text(String(localized: .Asks.actionSending), AskPageFonts.action, color) : nil
        super.init(frame: .zero)
        addSubview(spinner)
        if let label { addSubview(label) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = label?.sizeThatFits(bounds.size) ?? .zero
        let x = bounds.midX - (16 + (label == nil ? 0 : 6 + size.width)) / 2
        spinner.frame = CGRect(x: x, y: 0, width: 16, height: bounds.height)
        label?.frame = CGRect(x: x + 22, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

private final class AskSendIndicator: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(color: UIColor, diameter: CGFloat) {
        super.init(frame: .zero)
        spinner.color = color
        spinner.sizeToFit()
        let scale = diameter / max(1, spinner.bounds.width)
        spinner.transform = CGAffineTransform(scaleX: scale, y: scale)
        spinner.accessibilityElementsHidden = true
        addSubview(spinner)
        spinner.startAnimating()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

private final class AskPageCaption: UIView {
    private let line: AskPageLine
    private let symbol: String
    private let iconWidth: CGFloat

    init(label: UILabel, icon: UIView, symbol: String, width: CGFloat, gap: CGFloat, font: UIFont, text: String) {
        self.symbol = symbol
        iconWidth = width
        let alignedIcon = AskPageFixedView(icon, width: width, height: font.lineHeight)
        line = AskPageLine(leading: alignedIcon, body: label, gap: gap, fitsContent: true)
        super.init(frame: .zero)
        addSubview(line)
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private var opticalInset: CGFloat { symbol == "hand.raised" ? 2.5 : min(iconWidth / 10, 1.5) }
    private var topSpace: CGFloat { symbol == "hand.raised" ? 1.5 : 0 }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = line.sizeThatFits(CGSize(width: max(0, size.width - opticalInset), height: size.height))
        return CGSize(width: fitted.width + opticalInset, height: fitted.height + topSpace)
    }

    override var accessibilityFrame: CGRect {
        get {
            UIAccessibility.convertToScreenCoordinates(line.frame, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        line.frame = CGRect(x: opticalInset, y: topSpace, width: max(0, bounds.width - opticalInset), height: bounds.height - topSpace)
    }
}

final class AskPageProseLabel: UILabel {
    var balancesLines = false

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        var preferred = super.sizeThatFits(size)
        let scale = max(traitCollection.displayScale, 1)
        if balancesLines, preferred.height > font.lineHeight * 1.5, size.width < CGFloat(Int.max) / scale {
            // Use the narrowest measure that fits the same number of lines,
            // rather than leaving one short word alone on the last line.
            var floor = 0, ceiling = Int(ceil(size.width * scale))
            while floor + 1 < ceiling {
                let middle = (ceiling + floor) / 2
                let test = super.sizeThatFits(CGSize(width: CGFloat(middle) / scale, height: size.height))
                if test.height <= preferred.height { ceiling = middle } else { floor = middle }
            }
            preferred = super.sizeThatFits(CGSize(width: CGFloat(ceiling) / scale, height: size.height))
        }
        return CGSize(width: ceil(preferred.width * scale) / scale, height: ceil(preferred.height * scale) / scale)
    }
}

/// A row with an optional leading mark and trailing affordance. The body can
/// wrap without narrowing to the mark's or the trailing affordance's width.
final class AskPageLine: UIView {
    private var leading: UIView?
    private var body: UIView
    private var trailing: UIView?
    private var gap: CGFloat
    private let fitsContent: Bool
    private let topAligned: Bool
    private let naturalBody: Bool
    private let alignsTextBaseline: Bool

    init(leading: UIView? = nil, body: UIView, trailing: UIView? = nil, gap: CGFloat = 8, fitsContent: Bool = false,
         topAligned: Bool = false, naturalBody: Bool = true, alignsTextBaseline: Bool = false) {
        self.leading = leading
        self.body = body
        self.trailing = trailing
        self.gap = gap
        self.fitsContent = fitsContent
        self.topAligned = topAligned
        self.naturalBody = naturalBody
        self.alignsTextBaseline = alignsTextBaseline
        super.init(frame: .zero)
        for child in [leading, body, trailing].compactMap({ $0 }) { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func setParts(leading: UIView? = nil, body: UIView, trailing: UIView? = nil, gap: CGFloat) {
        for child in subviews where child !== leading && child !== body && child !== trailing { child.removeFromSuperview() }
        self.leading = leading
        self.body = body
        self.trailing = trailing
        self.gap = gap
        for (index, child) in [leading, body, trailing].compactMap({ $0 }).enumerated() where child.superview !== self {
            insertSubview(child, at: index)
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { arrange(size.width, place: false) }

    override func layoutSubviews() {
        super.layoutSubviews()
        _ = arrange(bounds.width, place: true)
    }

    private func arrange(_ width: CGFloat, place: Bool) -> CGSize {
        let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
        let left = leading?.sizeThatFits(proposal) ?? .zero
        let right = trailing?.sizeThatFits(proposal) ?? .zero
        let start = left.width + (leading == nil ? 0 : gap)
        let end = right.width + (trailing == nil ? 0 : gap)
        let available = max(0, width - start - end)
        let middle = body.sizeThatFits(CGSize(width: available, height: proposal.height))
        let baselineOffset: CGFloat?
        if alignsTextBaseline, let title = body as? UILabel, let detail = trailing as? UILabel {
            baselineOffset = max(0, title.font.ascender - detail.font.ascender)
        } else { baselineOffset = nil }
        let height = max(left.height, right.height + (baselineOffset ?? 0), middle.height)
        let usedWidth = fitsContent ? start + middle.width + end : width
        if place {
            func position(_ view: UIView?, _ x: CGFloat, _ size: CGSize) {
                view?.frame = CGRect(x: x, y: topAligned ? 0 : (height - size.height) / 2, width: size.width, height: size.height)
            }
            position(leading, 0, left)
            let width = fitsContent || (naturalBody && body is UILabel) ? min(middle.width, available) : available
            position(body, start, CGSize(width: width, height: middle.height))
            if let baselineOffset {
                trailing?.frame = CGRect(x: usedWidth - right.width, y: baselineOffset, width: right.width, height: right.height)
            } else { position(trailing, usedWidth - right.width, right) }
        }
        return CGSize(width: usedWidth, height: height)
    }
}

/// Replaces a control without moving its surrounding rows or neighboring views.
final class AskPageControlSlot: UIView {
    private var control: UIView?

    func show(_ control: UIView) {
        self.control?.removeFromSuperview()
        self.control = control
        addSubview(control)
        accessibilityElements = [control]
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { control?.sizeThatFits(size) ?? .zero }

    override func layoutSubviews() {
        super.layoutSubviews()
        control?.frame = bounds
    }
}

final class AskPageFixedView: UIView {
    private let content: UIView
    private var measuredSize: CGSize

    init(_ content: UIView, width: CGFloat? = nil, height: CGFloat) {
        self.content = content
        measuredSize = CGSize(width: width ?? .greatestFiniteMagnitude, height: height)
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func resize(toWidth width: CGFloat) -> Bool {
        guard width != measuredSize.width else { return false }
        measuredSize.width = width
        return true
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: min(size.width, measuredSize.width), height: measuredSize.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
}

/// The paper behind the ask page, with the asker's colour washed over the top.
final class AskPagePaper: UIView {
    private let wash = CAGradientLayer()
    var tint: CreatureTint = .neutral { didSet { setNeedsLayout() } }
    var washOffset: CGFloat = 0 { didSet { if oldValue != washOffset { setNeedsLayout() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AgentPagePalette.UIColors.paper
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.addSublayer(wash)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection)
        wash.frame = CGRect(x: 0, y: washOffset, width: bounds.width, height: 420)
        wash.colors = [tint.washColor.resolvedColor(with: traitCollection).cgColor, paper.cgColor]
    }
}

/// Names the asker and closes the page back into the note it opened from.
final class AskPageHeader: UIView {
    static let footHeight: CGFloat = 18

    /// Leave space below the drag handle when the page fills a sheet.
    static func topPadding(underSheetHandle: Bool) -> CGFloat { underSheetHandle ? 20 : 6 }
    let closeButton: AskPageButton
    private let backing = AskPagePaper()
    private let fade = CAGradientLayer()
    private let face = UIImageView()
    private let title = AskPageUI.text("", AskPageFonts.option)
    private var asker: AskAsker?
    private let underSheetHandle: Bool
    var safeTop: CGFloat = 0
    var contentHeight: CGFloat { Self.topPadding(underSheetHandle: underSheetHandle) + 38 + Self.footHeight }

    init(underSheetHandle: Bool, close: @escaping () -> Void) {
        self.underSheetHandle = underSheetHandle
        let symbol = AskPageUI.symbol("xmark", font: .systemFont(ofSize: 15, weight: .semibold), color: AskPageUI.Palette.ink)
        closeButton = AskPageButton(String(localized: .Asks.askPageClose), content: AskPageCard(symbol, radius: 19, inset: 0, castsShadow: false),
                                    size: CGSize(width: 38, height: 38), action: close)
        super.init(frame: .zero)
        backing.layer.mask = fade
        addSubview(backing)
        addSubview(face)
        addSubview(title)
        addSubview(closeButton)
        face.isAccessibilityElement = false
        face.contentMode = .scaleAspectFit
        title.numberOfLines = 1
        title.isHidden = true
        face.isHidden = true
        accessibilityElements = [title, closeButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ asker: AskAsker?) {
        guard self.asker != asker else { return }
        self.asker = asker
        backing.tint = asker?.tint ?? .neutral
        title.text = asker?.title
        title.isHidden = asker == nil
        face.isHidden = asker == nil
        if let creature = asker?.creature {
            face.image = creature
            face.contentMode = .scaleAspectFit
            face.backgroundColor = .clear
        } else {
            face.image = UIImage(systemName: "bubble.left.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.6, weight: .semibold))
            face.tintColor = asker?.tint.accentColor
            face.contentMode = .center
            face.backgroundColor = AskPageUI.Palette.card
            face.layer.cornerRadius = 17
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = safeTop + Self.topPadding(underSheetHandle: underSheetHandle)
        closeButton.frame = CGRect(x: bounds.width - 56, y: top, width: 38, height: 38)
        face.frame = CGRect(x: 18, y: top + 2, width: 34, height: 34)
        let available = max(0, closeButton.frame.minX - 70)
        let size = title.sizeThatFits(CGSize(width: available, height: 38))
        title.frame = CGRect(x: 62, y: top + (38 - size.height) / 2, width: min(available, size.width), height: size.height)
        backing.frame = bounds
        fade.frame = bounds
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: 1 - Double(Self.footHeight / max(1, bounds.height))), 1]
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { closeButton.frame.contains(point) }
}

/// Measures and draws selectable inline prose on the same pixel grid as the labels beside it.
final class AskPageInlineProse: UIView {
    private let body = SelectableMarkdownTextView()
    private let attributed: NSAttributedString
    private let style: MarkdownProseStyle
    private let intrinsicWidth: CGFloat?
    private let orphanWidths: (whole: CGFloat, beforeLast: CGFloat, beforePair: CGFloat, space: CGFloat)?

    init(text: String, style: ProseStyle, mentions: MentionDisplaySnapshot, verbatim: Bool = false,
         fitsWidth: Bool = false, avoidsOrphans: Bool = false, linkScope: ChatLinkScope? = nil) {
        let styled = verbatim
            ? MentionVerbatimProse.attributed(text, style: style, mentions: mentions, deferImages: true)
            : MarkdownAttributedText.inline(text, font: style.font, lineSpacing: style.lineSpacing, keepingLinks: true,
                mentions: mentions, color: style.color, linkColor: style.linkColor, underlineLinks: true,
                preservingBaseFont: true, deferMentionImages: true)
        let paragraphs = AskPageUI.standardParagraphs(styled)
        attributed = paragraphs
        self.style = .page(style)
        intrinsicWidth = fitsWidth ? paragraphs.size().width : nil
        let words = text.split(separator: " ")
        if avoidsOrphans, words.count > 3, !text.contains("\n") {
            func width(_ words: ArraySlice<Substring>) -> CGFloat {
                (words.joined(separator: " ") as NSString).size(withAttributes: [.font: style.font]).width
            }
            orphanWidths = (width(words[...]), width(words.dropLast()), width(words.dropLast(2)),
                            (" " as NSString).size(withAttributes: [.font: style.font]).width)
        } else { orphanWidths = nil }
        super.init(frame: .zero)
        addSubview(body)
        body.linkScope = linkScope
        updateProse()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.updateProse() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let scale = max(traitCollection.displayScale, 1)
        let width = fittingWidth(size.width, scale: scale)
        let fit = RoomMarkdownDrawing.attributed(attributed, width: width, style: style).frame
        return CGSize(width: width, height: ceil(fit.height * scale) / scale)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = fittingWidth(bounds.width, scale: max(1, traitCollection.displayScale))
        var frame = RoomMarkdownDrawing.attributed(attributed, width: width, style: style).frame
        // The selectable area includes the space at a wrapped line's end.
        if width < bounds.width, intrinsicWidth == nil { frame.size.width = width }
        body.frame = frame
    }

    private func updateProse() {
        body.setLinkedText(DeferredMentionChip.displaying(attributed, traits: traitCollection), retention: .transient)
    }

    private func fittingWidth(_ proposed: CGFloat, scale: CGFloat) -> CGFloat {
        if let orphanWidths, orphanWidths.whole > proposed, orphanWidths.beforeLast <= proposed {
            return min(proposed, ceil((orphanWidths.beforePair + orphanWidths.space) * scale) / scale)
        }
        return min(proposed, intrinsicWidth.map { ceil($0 * scale) / scale } ?? proposed)
    }
}
