import Observation
import UIKit

/// The card and the top bar share the page's safe area, but the scroll view
/// reaches the bottom of the window so its content goes under the home indicator.
class ApprovalCardBody: UIScrollView {
    static let sideInset: CGFloat = 18
    private(set) var record: ElicitationRecord
    private let column = AskPageColumn(padding: .init(top: 6, left: ApprovalCardBody.sideInset, bottom: 48,
                                                     right: ApprovalCardBody.sideInset))
    private var observing = false
    private var revision = 0
    private(set) var viewsReconfigured = 0

    init(record: ElicitationRecord) {
        self.record = record
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        accessibilityElements = [column]
        addSubview(column)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            if view.observing { view.refreshContent() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func rows() -> [UIView] { [] }
    func prepareRows() {}
    var rowSpacing: CGFloat { 22 }
    func appeared() {}
    func disappeared() {}
    func secondDidChange() {}
    func recordDidChange(from previous: ElicitationRecord) {}

    func update(_ record: ElicitationRecord) {
        guard self.record != record else { return }
        let previous = self.record
        self.record = record
        if !record.hasSameTerms(as: previous) { recordDidChange(from: previous) }
        refreshContent()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { beginPresentation() }
        else { endPresentation() }
    }

    func beginPresentation() {
        guard window != nil, !observing else { return }
        observing = true
        appeared()
        refreshContent()
    }

    func endPresentation() {
        guard observing else { return }
        observing = false
        revision += 1
        disappeared()
    }

    func refreshContent() {
        revision += 1
        let version = revision
        prepareRows()
        let items = withObservationTracking { rows() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observing, self.revision == version else { return }
                self.refreshContent()
            }
        }
        column.setRows(AskPageUI.rows(items, gap: rowSpacing))
        viewsReconfigured += 1
        setNeedsLayout()
    }

    func invalidateRowMeasurements() {
        column.invalidateMeasurements()
        setNeedsLayout()
    }

    func layoutDisclosure(_ disclosure: AskPageDisclosure) {
        guard disclosure.isDescendant(of: column) else { return }
        var ancestor = disclosure.superview
        while let view = ancestor, view !== column {
            (view as? AskPageColumn)?.invalidateMeasurements()
            ancestor = view.superview
        }
        invalidateRowMeasurements()
        layoutIfNeeded()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { column.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right)
        let size = column.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        column.frame = CGRect(x: safeAreaInsets.left, y: 0, width: width, height: size.height)
        if contentSize != CGSize(width: bounds.width, height: size.height) {
            contentSize = CGSize(width: bounds.width, height: size.height)
        }
        column.layoutIfNeeded()
    }
}

/// The same literal headline is measured for the card and its bell row.
struct ApprovalQuestion: Equatable {
    let prompt: String
    let title: String?
    /// The title asks and the prompt only explains, as in "Use your ssh key to
    /// log in?" above "A login gives a shell on example.test". A short
    /// explanation must not take the question's place, which would leave the
    /// question to the narrow navigation bar.
    let asksInTitle: Bool
    private let structured: Bool
    private let sealed: Bool

    init(_ record: ElicitationRecord) {
        prompt = record.prompt
        title = record.ownTitle
        asksInTitle = Self.asksInTitle(prompt: prompt, title: title)
        structured = record.hasStructuredSections
        sealed = record.sealedTextInput != nil && !structured
    }

    /// For a request whose page the shared rules write.
    init(prompt: String, title: String?, isStructured: Bool, isSealed: Bool) {
        (self.prompt, self.title) = (prompt, title)
        asksInTitle = Self.asksInTitle(prompt: prompt, title: title)
        (structured, sealed) = (isStructured, isSealed && !isStructured)
    }

    /// The title is the headline however short the prompt is: above a field, it says what to type.
    var alwaysShowsTitle: Bool { sealed || asksInTitle || prompt.contains(where: \.isNewline) }

    private static func asksInTitle(prompt: String, title: String?) -> Bool {
        title?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") == true && !prompt.contains("?")
    }

    @MainActor static func font(_ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .title2).scaledFont(for: AskPageFonts.question, compatibleWith: traits)
    }

    @MainActor static func promptFits(_ headline: UILabel, limited: UILabel, width: CGFloat) -> Bool {
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        return headline.sizeThatFits(size).height <= limited.sizeThatFits(size).height
    }

    @MainActor func headline(cardWidth: CGFloat, traits: UITraitCollection) -> String {
        guard let title else { return prompt }
        guard !alwaysShowsTitle else { return title }
        let font = Self.font(traits)
        let headline = ApprovalUI.text(prompt, font)
        let limited = ApprovalUI.text(prompt, font)
        limited.numberOfLines = 2
        let inset = ApprovalCardBody.sideInset + (structured ? 0 : ApprovalUI.headerInset)
        return Self.promptFits(headline, limited: limited, width: max(1, cardWidth - 2 * inset)) ? prompt : title
    }
}

/// A prompt can be a question or the explanation below a title.
final class ApprovalPrompt: UIView {
    private let headline: UILabel
    private let twoLineHeadline: UILabel?
    private let promptAsHeadline: AskPageColumn
    private let titleThenPrompt: AskPageColumn?
    private var displayed: AskPageColumn?

    convenience init(_ record: ElicitationRecord, traits: UITraitCollection, showsTitleAsSection: Bool = false) {
        self.init(ApprovalQuestion(record), traits: traits, showsTitleAsSection: showsTitleAsSection)
    }

    init(_ question: ApprovalQuestion, traits: UITraitCollection, showsTitleAsSection: Bool = false,
         spokenTitle: NSAttributedString? = nil, spokenPrompt: NSAttributedString? = nil) {
        @MainActor func speaking(_ label: UILabel, _ spoken: NSAttributedString?) -> UILabel {
            if let spoken { label.accessibilityAttributedLabel = spoken }
            return label
        }
        let headlineFont = ApprovalQuestion.font(traits)
        let headline = speaking(ApprovalUI.text(question.prompt, headlineFont), spokenPrompt)
        self.headline = headline
        if let title = question.title {
            let bodyFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.body, compatibleWith: traits)
            titleThenPrompt = ApprovalUI.column([speaking(ApprovalUI.text(title, headlineFont), spokenTitle),
                                                 speaking(ApprovalUI.text(question.prompt, bodyFont), spokenPrompt)], gap: 12)
            promptAsHeadline = ApprovalUI.column(showsTitleAsSection ? [speaking(AskPageUI.section(title), spokenTitle), headline] : [headline], gap: 12)
            if question.alwaysShowsTitle {
                twoLineHeadline = nil
            } else {
                let limited = ApprovalUI.text(question.prompt, headlineFont)
                limited.numberOfLines = 2
                twoLineHeadline = limited
            }
        } else {
            titleThenPrompt = nil
            twoLineHeadline = nil
            promptAsHeadline = ApprovalUI.column([headline])
        }
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// True once laid out with the title as the headline and the prompt as
    /// body text below it.
    var showsTitle: Bool { displayed != nil && displayed === titleThenPrompt }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        column(fitting: size.width).sizeThatFits(size)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let column = column(fitting: bounds.width)
        if displayed !== column {
            displayed?.removeFromSuperview()
            addSubview(column)
            accessibilityElements = [column]
            displayed = column
        }
        column.frame = bounds
        column.layoutIfNeeded()
    }

    private func column(fitting width: CGFloat) -> AskPageColumn {
        guard let titleThenPrompt else { return promptAsHeadline }
        guard let twoLineHeadline else { return titleThenPrompt }
        // Use the label sizing the column uses for its row heights, at the same width.
        return ApprovalQuestion.promptFits(headline, limited: twoLineHeadline, width: width)
            ? promptAsHeadline : titleThenPrompt
    }
}

@MainActor enum ApprovalUI {
    typealias Palette = AgentPagePalette.UIColors

    static func text(_ value: String, _ font: UIFont = AskPageFonts.body, _ color: UIColor = Palette.ink) -> UILabel {
        let label = AskPageUI.text(value, font, color)
        label.isAccessibilityElement = true
        label.accessibilityTraits = .staticText
        return label
    }

    static func column(_ views: [UIView], gap: CGFloat = 10) -> AskPageColumn { AskPageUI.column(views, gap: gap) }

    static func warning(_ text: String) -> UIView {
        AskPageUI.caption(text, symbol: "exclamationmark.triangle", font: AskPageFonts.body, color: Palette.brick)
    }

    static func header(_ views: [UIView]) -> AskPageCard { header(column(views, gap: headerGap)) }

    static func header(_ column: AskPageColumn) -> AskPageCard {
        AskPageCard(column, radius: 22, fill: Palette.amberWash, stroke: Palette.amberLine, inset: headerInset)
    }

    static let headerGap: CGFloat = 12

    static let headerInset: CGFloat = 18

    static func block(_ title: String?, _ views: [UIView], gap: CGFloat = 10, spokenTitle: NSAttributedString? = nil) -> UIView {
        let card = AskPageCard(column(views, gap: gap), radius: 18)
        return AskPageColumn(title.map {
            let heading = AskPageUI.section($0)
            if let spokenTitle { heading.accessibilityAttributedLabel = spokenTitle }
            return [.init(view: heading, inset: 2, fillsWidth: false), .init(view: card, before: 8)]
        } ?? [.init(view: card)])
    }

    static func expiry(_ value: String) -> UIView {
        ApprovalOffsetRow(AskPageUI.caption(value, symbol: "clock", color: Palette.amber), top: 0.44, spokenClock: value)
    }

    static func target(_ target: ElicitationRecord.Target) -> UIView { Self.target(kind: target.kind, label: target.label) }

    static func target(kind: String, label: String, spoken: NSAttributedString? = nil) -> UIView {
        let icon = ElicitationCardPresentation.targetIcon(kind: kind)
        let caption = AskPageUI.caption(label, symbol: icon, font: AskPageFonts.body, color: Palette.inkSoft)
        if let spoken { caption.accessibilityAttributedLabel = spoken }
        return kind == "site" ? caption : ApprovalOffsetRow(caption, top: 1, bottom: 0.28)
    }

    static func selectable(_ value: String, _ font: UIFont = AskPageFonts.body, _ color: UIColor = Palette.ink,
                           wraps: Bool = true) -> ApprovalLiteralText {
        ApprovalLiteralText(value, font: font, ink: color, wraps: wraps)
    }

    static func padded(_ view: UIView, horizontally: CGFloat) -> UIView {
        AskPageColumn([.init(view: view, fillsWidth: !(view is UILabel))],
                      padding: .init(top: 0, left: horizontally, bottom: 0, right: horizontally))
    }

    static func progress(_ label: String) -> UIView { ApprovalProgress(label) }

    static func scaledFont(_ style: UIFont.TextStyle, _ traits: UITraitCollection, rounded: Bool = false,
                           weight: UIFont.Weight = .regular, monospaced: Bool = false) -> UIFont {
        let pointSize = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        let base = monospaced ? UIFont.monospacedSystemFont(ofSize: pointSize, weight: weight)
            : UIFont.systemFont(ofSize: pointSize, weight: weight)
        let designed = rounded ? base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: pointSize) } ?? base : base
        let scaled = UIFontMetrics(forTextStyle: style).scaledFont(for: designed, compatibleWith: traits)
        guard traits.preferredContentSizeCategory.isAccessibilityCategory else { return scaled }
        // These rounded titles and capsule words keep the larger sizes
        // used by the SwiftUI text styles at accessibility settings.
        let adjustment: CGFloat = switch style {
        case .title2, .callout: 0.16
        case .subheadline, .footnote: 0.235
        case .caption1: 0.175
        default: 0
        }
        return scaled.withSize((scaled.pointSize + (scaled.pointSize - pointSize) * adjustment).rounded())
    }

    static func title(_ value: String, traits: UITraitCollection, selectable: Bool = false) -> UIView {
        let font = scaledFont(.title2, traits, rounded: true, weight: .semibold)
        let view = selectable ? ApprovalUI.selectable(value, font) : nil
        let label = view == nil ? text(value, font) : nil
        if !traits.preferredContentSizeCategory.isAccessibilityCategory {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 5.0 / 3
            paragraph.lineBreakStrategy = .standard
            let styled = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: Palette.ink, .paragraphStyle: paragraph])
            view?.attributedText = styled
            label?.attributedText = styled
        }
        if let view { return view }
        return label ?? text(value, font)
    }

    enum CapsuleKind { case primary, secondary, destructive }

    static func capsule(_ title: String, symbol: String? = nil, ownerCheck: DeviceOwnerCheck? = nil,
                        traits: UITraitCollection, kind: CapsuleKind = .secondary,
                        enabled: Bool = true, compact: Bool = false, armed: Bool = false, longLabel: Bool = false,
                        action: @escaping () -> Void) -> AskPageButton {
        let ink = kind == .primary ? Palette.paper : kind == .destructive ? Palette.brick : Palette.ink
        let stroke = kind == .primary ? UIColor.clear : kind == .destructive
            ? Palette.brick.withAlphaComponent(0.45) : Palette.inkFaint.withAlphaComponent(0.6)
        let font = scaledFont(compact ? .footnote : .subheadline, traits, rounded: true, weight: .semibold)
        let primaryCheck = kind == .primary ? ownerCheck : nil
        let actionLabel = choiceLabel(title, check: ownerCheck, inline: primaryCheck != nil)
        let words = text(primaryCheck == nil ? title : actionLabel, font, ink)
        let label: UIView
        if let ownerCheck, primaryCheck == nil, enabled {
            label = checkedChoice(words, check: ownerCheck, ink: ink, traits: traits, fitsContent: true).view
        } else if let symbol = primaryCheck?.symbol ?? symbol {
            let image = AskPageUI.symbol(symbol, font: font, color: ink)
            let mark = AskPageFixedView(image, width: image.image?.size.width ?? 0, height: font.lineHeight)
            if longLabel, primaryCheck != nil, traits.preferredContentSizeCategory.isAccessibilityCategory {
                // Give a long approval label the full width at large text sizes.
                words.textAlignment = .center
                label = AskPageColumn([.init(view: mark, alignment: .center, fillsWidth: false),
                                       .init(view: words, before: 6)])
            } else {
                label = AskPageLine(leading: mark, body: words, gap: 6, fitsContent: true, topAligned: true)
            }
        } else {
            label = words
        }
        let inset: CGFloat = compact ? 6 : 12
        let side: CGFloat = compact ? 12 : 18
        let content = AskPageColumn([.init(view: label, alignment: .center, fillsWidth: false)],
                                    padding: .init(top: inset, left: side, bottom: inset, right: side))
        let fill = kind == .primary ? Palette.ink : Palette.card
        // A tall capsule's curved edge can cross the choice or its symbol at large text sizes.
        let isCapsule = (!longLabel && ownerCheck == nil) || !traits.preferredContentSizeCategory.isAccessibilityCategory
        let card = AskPageCard(content, radius: isCapsule ? 0 : 24, fill: armed ? Palette.amberWash : fill,
                               stroke: armed ? Palette.amberLine : stroke, inset: 0, castsShadow: false, isCapsule: isCapsule)
        // A disabled capsule fades its words over the faded fill, not over the page.
        card.layer.allowsGroupOpacity = false
        if kind != .primary { card.layer.borderWidth = 1 }
        return AskPageButton(actionLabel, content: card, enabled: enabled,
                             disabledOpacity: 0.35, action: action)
    }

    static func choiceLabel(_ title: String, check: DeviceOwnerCheck?, inline: Bool) -> String {
        guard check != nil else { return title }
        if inline && (title == String(localized: .Elicitations.actApprove) || title == String(localized: .Elicitations.actAllow)) { return VerificationWords.approve }
        return VerificationWords.after(title)
    }

    /// `text` with places where a mail address that doesn't fit on one line may
    /// break: before its "@" and after a dot. Without them the line ends in the
    /// middle of a name ("example.c", "om"). A short address keeps its line,
    /// except at the accessibility sizes, where hardly any address fits.
    static func breakingLongAddresses(_ text: String, traits: UITraitCollection) -> String {
        let everyAddress = traits.preferredContentSizeCategory.isAccessibilityCategory
        return text.components(separatedBy: " ").map { word in
            guard word.contains("@"), everyAddress || word.count > 24 else { return word }
            return word.replacingOccurrences(of: "@", with: "\u{200B}@").replacingOccurrences(of: ".", with: ".\u{200B}")
        }.joined(separator: " ")
    }

    static func checkedChoice(_ words: UIView, check: DeviceOwnerCheck, ink: UIColor, traits: UITraitCollection,
                              fitsContent: Bool = false) -> (view: UIView, badge: UIView) {
        let badge = ApprovalCheckBadge(check: check, ink: ink, traits: traits)
        if traits.preferredContentSizeCategory.isAccessibilityCategory {
            return (ApprovalAdaptiveCheckedChoice(words: words, badge: badge, fitsContent: fitsContent), badge)
        }
        return (AskPageLine(body: words, trailing: badge, gap: 8, fitsContent: fitsContent), badge)
    }

    static func disclosure(_ label: String, expanded: Bool, gap: CGFloat = 10, color: UIColor = Palette.ink,
                           symbol: String? = nil, makeBody: @escaping (Bool) -> UIView?,
                           didToggle: @escaping (Bool) -> Void, relayout: @escaping (AskPageDisclosure) -> Void) -> UIView {
        let content = ApprovalDisclosureContent(label: label, color: color, symbol: symbol)
        return AskPageDisclosure(label, header: content, isOpen: expanded, gap: gap,
            updateHeader: { _, open in content.chevron.setOpen(open) }, makeBody: makeBody,
            didToggle: didToggle, relayout: relayout)
    }

    static func textDisclosure(expanded: Bool, color: UIColor = Palette.ink, makeBody: @escaping (Bool) -> UIView?,
                               didToggle: @escaping (Bool) -> Void, relayout: @escaping (AskPageDisclosure) -> Void) -> UIView {
        let title = String(localized: expanded ? .Elicitations.showLess : .Elicitations.showAll)
        let label = text(title, AskPageFonts.action, color)
        return AskPageDisclosure(title, header: label, isOpen: expanded, gap: 10, bodyFirst: true,
            updateHeader: { button, open in
                let title = String(localized: open ? .Elicitations.showLess : .Elicitations.showAll)
                label.text = title
                button.accessibilityLabel = title
            }, makeBody: makeBody, didToggle: didToggle, relayout: relayout)
    }
}

/// Keeps the optical space around a symbol alongside a baseline-aligned row.
/// Keep the pill beside a short choice even at larger text sizes. Longer
/// choices get the whole width, with the pill below their trailing edge.
private final class ApprovalAdaptiveCheckedChoice: UIView {
    private let words: UIView
    private let badge: UIView
    private let fitsContent: Bool

    init(words: UIView, badge: UIView, fitsContent: Bool) {
        self.words = words
        self.badge = badge
        self.fitsContent = fitsContent
        super.init(frame: .zero)
        addSubview(words)
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { arrange(width: size.width, place: false) }

    override func layoutSubviews() {
        super.layoutSubviews()
        _ = arrange(width: bounds.width, place: true)
    }

    private func arrange(width: CGFloat, place: Bool) -> CGSize {
        let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
        let text = words.sizeThatFits(proposal)
        let pill = badge.sizeThatFits(proposal)
        let inlineWidth = text.width + 8 + pill.width
        let inline = inlineWidth <= width
        let height = inline ? max(text.height, pill.height) : text.height + 6 + pill.height
        let usedWidth = fitsContent ? (inline ? inlineWidth : min(width, max(text.width, pill.width))) : width
        if place {
            words.frame = CGRect(x: 0, y: inline ? (height - text.height) / 2 : 0,
                                 width: min(text.width, width), height: text.height)
            badge.frame = CGRect(x: usedWidth - pill.width, y: inline ? (height - pill.height) / 2 : text.height + 6,
                                 width: pill.width, height: pill.height)
        }
        return CGSize(width: usedWidth, height: height)
    }
}

private final class ApprovalCheckBadge: UIView {
    private let words: UIView
    private let pill: AskPageCard

    init(check: DeviceOwnerCheck, ink: UIColor, traits: UITraitCollection) {
        let font = ApprovalUI.scaledFont(.caption1, traits, rounded: true, weight: .semibold)
        words = AskPageUI.caption(VerificationWords.title, symbol: check.symbol, font: font, color: ink, gap: 4)
        let padding = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        pill = AskPageCard(AskPageColumn([.init(view: words)], padding: padding), radius: 0,
            fill: ApprovalUI.Palette.amber.withAlphaComponent(0.14),
            stroke: ApprovalUI.Palette.amber.withAlphaComponent(0.4), inset: 0, castsShadow: false, isCapsule: true)
        super.init(frame: .zero)
        addSubview(pill)
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = words.sizeThatFits(CGSize(width: max(0, size.width - 16), height: size.height))
        return CGSize(width: min(size.width, text.width + 16), height: text.height + 8)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = bounds
    }
}

final class ApprovalOffsetRow: UIView {
    private let content: UIView
    private let top: CGFloat
    private let bottom: CGFloat
    private let spokenClock: String?

    init(_ content: UIView, top: CGFloat = 0, bottom: CGFloat = 0, spokenClock: String? = nil) {
        self.content = content
        self.top = top
        self.bottom = bottom
        self.spokenClock = spokenClock
        super.init(frame: .zero)
        addSubview(content)
        if let spokenClock {
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = spokenClock
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fit = content.sizeThatFits(size)
        return CGSize(width: fit.width, height: fit.height + top + bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = max(0, bounds.height - top - bottom)
        let fit = content.sizeThatFits(CGSize(width: bounds.width, height: height))
        content.frame = CGRect(x: 0, y: top, width: min(bounds.width, fit.width), height: height)
    }

    override var accessibilityFrame: CGRect {
        get {
            guard spokenClock != nil else { return super.accessibilityFrame }
            return content.accessibilityFrame.insetBy(dx: -0.5, dy: 0)
        }
        set { super.accessibilityFrame = newValue }
    }
}

/// Selectable values on an approval are literal, not Markdown or auto-links.
final class ApprovalLiteralText: UITextView {
    private let measurer = UILabel()

    init(_ value: String, font: UIFont, ink: UIColor, wraps: Bool) {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        isEditable = false
        isScrollEnabled = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = wraps
        if !wraps { textContainer.size = CGSize(width: 100_000, height: 100_000) }
        self.font = font
        textColor = ink
        text = value
        accessibilityLabel = value
        accessibilityTraits = .staticText
        isAccessibilityElement = true
    }

    /// A path, an argument or an address: its parts keep their written order, and it breaks wherever the line ends.
    convenience init(exact value: String, font: UIFont, ink: UIColor) {
        self.init(value, font: font, ink: ink, wraps: true)
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .leftToRight
        paragraph.lineBreakMode = .byCharWrapping
        attributedText = NSAttributedString(string: VisibleCodes.inWrittenOrder(value), attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
        textContainer.lineBreakMode = .byCharWrapping
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func copy(_ sender: Any?) {
        guard let selectedTextRange, let picked = text(in: selectedTextRange), VisibleCodes.withoutOrderMarks(picked) != picked else { return super.copy(sender) }
        TextCopyDestination().copy(VisibleCodes.withoutOrderMarks(picked))
    }

    override var accessibilityValue: String? {
        get { nil }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityFrame: CGRect {
        get {
            // The text can be selected across the whole row; VoiceOver marks
            // just the drawn text, like the static text it reads.
            measurer.numberOfLines = 0
            measurer.lineBreakStrategy = .standard
            measurer.font = font
            measurer.attributedText = attributedText
            let frame = CGRect(origin: .zero, size: measurer.sizeThatFits(bounds.size))
            return UIAccessibility.convertToScreenCoordinates(frame, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

/// Presents a multi-line value as one VoiceOver item without assigning the
/// entire available row width to text that occupies a narrower column.
final class ApprovalAXGroup: UIView {
    private let content: UIView

    init(_ content: UIView, spoken: String) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
        isAccessibilityElement = true
        accessibilityTraits = []
        accessibilityLabel = spoken
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { content.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }

    override var accessibilityFrame: CGRect {
        get {
            @MainActor func textFrame(_ view: UIView) -> CGRect {
                if view is UILabel || view is UITextView { return view.accessibilityFrame }
                return view.subviews.reduce(CGRect.null) { $0.union(textFrame($1)) }
            }
            return textFrame(content)
        }
        set { super.accessibilityFrame = newValue }
    }
}

private final class ApprovalProgress: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let text: UILabel

    init(_ label: String) {
        text = ApprovalUI.text(label)
        super.init(frame: .zero)
        spinner.startAnimating()
        spinner.isAccessibilityElement = false
        addSubview(spinner)
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: max(20, text.sizeThatFits(CGSize(width: max(0, size.width - 30), height: size.height)).height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: 10, y: bounds.midY)
        text.frame = CGRect(x: 30, y: 0, width: max(0, bounds.width - 30), height: bounds.height)
    }
}

private final class ApprovalDisclosureContent: UIView {
    private let headline: UIView
    let chevron: AskPageDisclosureChevron
    private let minHeight: CGFloat

    init(label: String, color: UIColor, symbol: String?) {
        headline = symbol.map { AskPageUI.caption(label, symbol: $0, font: AskPageFonts.action, color: color) }
            ?? ApprovalUI.text(label, AskPageFonts.option, color)
        chevron = AskPageDisclosureChevron("chevron.right", angle: .pi / 2, color: color)
        minHeight = symbol == nil ? 27.3333333333 : 26
        super.init(frame: .zero)
        addSubview(headline)
        addSubview(chevron)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: max(minHeight, headline.sizeThatFits(CGSize(width: max(0, size.width - 24), height: size.height)).height + 8))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, bounds.width - 24)
        let height = headline.sizeThatFits(CGSize(width: width, height: bounds.height)).height
        headline.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: width, height: height)
        chevron.frame = CGRect(x: bounds.width - 18, y: 0, width: 18, height: bounds.height)
    }
}
