import UIKit

/// The reader's own message: a bubble a shade off the paper, trailing against
/// the row's right edge, its words in ink like the agent's.
///
/// One view draws the message whether it is still in flight or has come back
/// from the host. There used to be two — an optimistic copy and a landed copy —
/// and they drifted a font size and a corner radius apart, so sending appeared
/// to change what the reader had written. The two cannot drift again because
/// there is only one.
///
/// The text is selectable and its long-press menu offers copy and select; a
/// short bubble is where a drag should scroll the conversation, not start a
/// selection, so the reach for its words goes through the press menu.
@MainActor
final class UserMessageBubbleView: UIView {
    var copyDestination = TextCopyDestination()
    /// Whether words can be selected. Without it, holding the bubble opens the
    /// menu of the whole message.
    var isTextSelectable: Bool {
        get { textView.isSelectable }
        set { if textView.isSelectable != newValue { textView.isSelectable = newValue } }
    }
    var onQuote: ((String) -> Void)?
    static let cornerRadius: CGFloat = 18
    static let fontSize = ComposerMetrics.pointSize
    static let padding: CGFloat = 12
    /// The row's left edge stays clear of the bubble, which is what sides the
    /// reader's words against the agent's full-width replies.
    static let leadingGap: CGFloat = 40
    /// Space between blocks inside the bubble, matching the SwiftUI original.
    static let blockSpacing: CGFloat = 6

    /// The bubble is offered the row's inner width. Restore the row margins
    /// to ask the same page-width question as the composer.
    private static func maximumTextWidth(for width: CGFloat) -> CGFloat {
        let pageWidth = width + TranscriptRowView.horizontalPadding * 2
        return max(1, min(ComposerMetrics.chatTextWidth(pageWidth: pageWidth), width - leadingGap - padding * 2))
    }

    /// What the shown message was built from.
    ///
    /// Compared by input so handing the view the same message again — the common
    /// case when a row is refreshed — skips the rebuild, and so the in-flight
    /// bubble becoming the landed one is a no-op whenever the words did not
    /// change.
    struct RenderKey: Equatable {
        let text: String
        var spoken = false
    }

    /// The small microphone drawn on a message that came from a voice
    /// recording. It names no engine and no place: only that it was spoken.
    static let spokenMarkHeight: CGFloat = 13
    /// Space above the mark when it takes a line of its own.
    static let spokenMarkSpacing: CGFloat = 4
    /// Space between the last word and the mark when they share a line.
    static let spokenMarkGap: CGFloat = 6
    /// How far the mark sits above the text's bottom on a shared line, so it
    /// rests on the line rather than in its descender.
    static let spokenMarkLift: CGFloat = 2

    /// Where the microphone mark goes in a bubble of `width` (the row's
    /// content width): at the end of the last line, like a messenger's time
    /// stamp, when it fits there, or else on a line of its own. Shared by the
    /// measurement and the drawn layout, so the two always agree.
    struct SpokenMarkPlacement: Equatable {
        /// The mark shares the last line of text.
        let inline: Bool
        /// The width of the bubble's content: the text's, widened to hold the
        /// mark when the mark shares a line that was the widest.
        let contentWidth: CGFloat
    }

    /// The width the words take in a bubble at the row's `width`, as
    /// `bubbleWidth(for:width:)` reckons it.
    static func spokenTextWidth(for text: String, width: CGFloat) -> CGFloat {
        let key = AgentProseCache.StringKey(
            markdown: text, pointSize: fontSize, lineSpacing: 0, blockSpacing: blockSpacing)
        let natural = AgentProseCache.size(key: key, width: AgentProseCache.unboundedWidth)
        return min(natural.width, maximumTextWidth(for: width))
    }

    static func spokenMarkPlacement(for text: String, width: CGFloat) -> SpokenMarkPlacement {
        let maximum = maximumTextWidth(for: width)
        let textWidth = spokenTextWidth(for: text, width: width)
        let lastLine = lastLineWidth(of: attributedText(for: text), width: textWidth)
        let needed = ceil(lastLine + spokenMarkGap + spokenMarkHeight)
        if needed <= maximum { return SpokenMarkPlacement(inline: true, contentWidth: max(textWidth, needed)) }
        return SpokenMarkPlacement(inline: false, contentWidth: textWidth)
    }

    /// How far the last line of `text` reaches when laid out `width` wide.
    private static func lastLineWidth(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        // Half a point of slack, so a line the bubble's own text view keeps
        // whole isn't wrapped here by rounding.
        let container = NSTextContainer(size: CGSize(width: width + 0.5, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        var last = CGRect.zero
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            _, used, _, _, _ in last = used
        }
        return last.maxX
    }

    private(set) var renderKey: RenderKey?
    private(set) var text = ""
    /// Whether the message came from a voice recording (`spokenMark`).
    private(set) var spoken = false
    /// Made once: every bubble holds the mark, and looking a symbol up by
    /// name costs more than the rest of a bubble's setup.
    private static let micImage = UIImage(
        systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))

    private let bubble = UIView()
    private let textView = BubbleTextView()
    /// The microphone mark of a spoken message, under its words at the
    /// bubble's trailing edge.
    let spokenMark: UIImageView = {
        let view = UIImageView(image: micImage)
        view.tintColor = AgentPagePalette.UIColors.inkSoft
        view.contentMode = .center
        view.accessibilityLabel = String(localized: .Chat.messageSpoken)
        view.accessibilityIdentifier = "user-bubble-spoken-mark"
        view.isHidden = true
        return view
    }()
    /// The placement laid out now, and the width it was chosen for. Finding it
    /// lays the words out, so a layout pass at the same width reuses it.
    private var placedMark: (width: CGFloat, placement: SpokenMarkPlacement)?
    /// The width the last layout pass gave this view, which `intrinsicContentSize`
    /// measures at for a parent that sizes it with Auto Layout.
    private var laidOutWidth: CGFloat = 0

    /// The coloured capsule. This view spans the row's width, so a mark beside
    /// the message is placed against the capsule rather than against this view.
    var capsule: UIView { bubble }

    /// Where the bubble's lines start, and its widest line.
    func sendMorphLines() -> (starts: [Int], width: CGFloat)? {
        SendMorph.lines(of: textView)
    }

    /// The bubble's words alone on a clear picture of the text's bounds, and
    /// where the text sits in the bubble.
    func sendMorphText() -> (picture: UIImage, frame: CGRect) {
        let format = UIGraphicsImageRendererFormat(for: traitCollection)
        let picture = UIGraphicsImageRenderer(bounds: textView.bounds, format: format).image { context in
            textView.layer.render(in: context.cgContext)
        }
        return (picture, textView.frame)
    }

    /// The view the bubble's words are drawn in.
    var sendMorphTextView: UIView { textView }

    /// The bubble's words (and spoken mark) on a clear picture the bubble's
    /// size, for the send effect to land them in place.
    func sendMorphWords() -> UIImage {
        let format = UIGraphicsImageRendererFormat(for: traitCollection)
        return UIGraphicsImageRenderer(bounds: bubble.bounds, format: format).image { context in
            for part in [textView as UIView, spokenMark] where !part.isHidden {
                context.cgContext.saveGState()
                context.cgContext.translateBy(x: part.frame.minX, y: part.frame.minY)
                part.layer.render(in: context.cgContext)
                context.cgContext.restoreGState()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        // Laid out by frame in `layoutSubviews`, from the same measurements
        // `height(for:width:spoken:)` and `bubbleWidth(for:width:)` use: no
        // constraints for a chat full of bubbles to solve.
        bubble.layer.cornerRadius = Self.cornerRadius
        bubble.backgroundColor = AgentPagePalette.UIColors.bubble
        addSubview(bubble)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = ComposerMetrics.textContainerInset
        textView.textContainer.lineFragmentPadding = ComposerMetrics.lineFragmentPadding
        textView.dataDetectorTypes = []
        textView.delegate = self
        bubble.addSubview(textView)
        bubble.addSubview(spokenMark)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Builds the bubble's words.
    ///
    /// The text renders as markdown — agents and readers both write emphasis and
    /// code spans — with prose in ink and code spans in a softer ink.
    func render(text: String, spoken: Bool = false) {
        let key = RenderKey(text: text, spoken: spoken)
        guard renderKey != key else { return }
        renderKey = key
        self.text = text
        self.spoken = spoken && !text.isEmpty
        spokenMark.isHidden = !self.spoken
        placedMark = nil
        invalidateIntrinsicContentSize()
        setNeedsLayout()

        // NOTHING TO SAY, NOTHING DRAWN. The height and width arithmetic both
        // answer zero for empty words, but the bubble is a plain view with its
        // own padding, so it kept drawing a capsule of exactly that padding: a
        // narrow blue lozenge under a real message, belonging to a turn that has
        // no words at all.
        //
        // The list is built on measured height equalling drawn height, and a view
        // that draws while measuring zero breaks that invariant rather than
        // merely looking wrong.
        bubble.isHidden = text.isEmpty

        textView.sourceKey = AgentProseCache.StringKey(
            markdown: text, pointSize: Self.fontSize, lineSpacing: 0,
            blockSpacing: Self.blockSpacing)
        textView.attributedText = Self.attributedText(for: text)
    }

    func clearSelectionForReuse() {
        textView.clearSelectionForReuse()
    }

    /// Tells the bubble the width its parent will give it, so a parent that
    /// sizes it with Auto Layout gets the right height on the first pass.
    func prepare(width: CGFloat) {
        guard width != laidOutWidth else { return }
        laidOutWidth = width
        invalidateIntrinsicContentSize()
    }

    /// The height at the width this view was last laid out at, for a parent
    /// that sizes it with Auto Layout (a row of several parts). A row that
    /// draws only this bubble sets its frame instead.
    override var intrinsicContentSize: CGSize {
        guard laidOutWidth > 0 else { return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }
        return CGSize(width: UIView.noIntrinsicMetric,
                      height: MentionDisplay.$snapshot.withValue(measuredMentions) {
                          Self.height(for: text, width: laidOutWidth, spoken: spoken)
                      })
    }

    /// The names known when the words were measured. A cell can first lay
    /// out after the set of known mention names changes, so the layout uses
    /// these rather than the names available during the pass.
    private var measuredMentions: MentionDisplaySnapshot {
        textView.sourceKey?.mentions ?? MentionDisplay.current
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if width != laidOutWidth {
            laidOutWidth = width
            invalidateIntrinsicContentSize()
        }
        guard width > 0, !text.isEmpty else { return }
        MentionDisplay.$snapshot.withValue(measuredMentions) {
            let key = AgentProseCache.StringKey(
                markdown: text, pointSize: Self.fontSize, lineSpacing: 0, blockSpacing: Self.blockSpacing)
            let textWidth = Self.spokenTextWidth(for: text, width: width)
            let textHeight = AgentProseCache.size(key: key, width: textWidth).height
            var contentWidth = textWidth
            var ownLine = false
            if spoken {
                let placement: SpokenMarkPlacement
                if let placedMark, placedMark.width == width {
                    placement = placedMark.placement
                } else {
                    placement = Self.spokenMarkPlacement(for: text, width: width)
                    placedMark = (width, placement)
                }
                // A mark sharing the widest line widens the bubble past its
                // words; one on its own line adds a line under them.
                contentWidth = placement.contentWidth
                ownLine = !placement.inline
            }
            let bubbleWidth = contentWidth + Self.padding * 2
            // The capsule fills this view's height, as the row measured it.
            // Placed by bounds and centre: the send effect moves a landed
            // capsule with a transform (`setLayoutFrame`).
            bubble.setLayoutFrame(Self.pixelAligned(CGRect(
                x: width - bubbleWidth, y: 0, width: bubbleWidth, height: bounds.height)))
            textView.setLayoutFrame(Self.pixelAligned(CGRect(
                x: Self.padding, y: Self.padding, width: textWidth, height: textHeight)))
            guard spoken else { return }
            let markBottom = bubble.bounds.height - Self.padding - (ownLine ? 0 : Self.spokenMarkLift)
            spokenMark.setLayoutFrame(Self.pixelAligned(CGRect(
                x: bubbleWidth - Self.padding - Self.spokenMarkHeight, y: markBottom - Self.spokenMarkHeight,
                width: Self.spokenMarkHeight, height: Self.spokenMarkHeight)))
        }
    }

    /// Rounds a frame's edges to the screen's pixels, as Auto Layout rounds
    /// the frames it sets, so the bubble draws where it did under constraints.
    private static func pixelAligned(_ rect: CGRect) -> CGRect {
        let scale = pixelScale
        func round(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let minX = round(rect.minX), minY = round(rect.minY)
        return CGRect(x: minX, y: minY, width: round(rect.maxX) - minX, height: round(rect.maxY) - minY)
    }

    private static let pixelScale = max(1, UIGraphicsImageRendererFormat.default().scale)

    /// Shared by user-role prose, including messages a module relayed.
    static func attributedText(for text: String, pointSize: CGFloat = fontSize) -> NSAttributedString {
        let base = AgentProseCache.attributed(
            markdown: text, pointSize: pointSize, lineSpacing: 0, blockSpacing: blockSpacing)
        let bubbleText = NSMutableAttributedString(attributedString: base)
        let fullRange = NSRange(location: 0, length: bubbleText.length)
        bubbleText.addAttribute(
            .foregroundColor, value: AgentPagePalette.UIColors.ink, range: fullRange)
        bubbleText.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            guard let font = value as? UIFont,
                  MarkdownInlineCodeStyle.isMonospaced(font) else { return }
            bubbleText.addAttribute(
                .foregroundColor,
                value: MarkdownInlineCodeStyle.userBubbleForegroundColor,
                range: range)
        }
        ChatQuoteStyle.restoreInk(in: bubbleText)
        return bubbleText
    }

    /// Copies the message's raw words, which is what the press menu's Copy does.
    func copyText() {
        copyDestination.copy(text)
    }

    /// The height the bubble needs at the offered width, exact and side-effect
    /// free.
    ///
    /// The bubble grows with its words until they wrap at the composer width.
    /// The height at that width includes the bubble's own padding.
    func height(for width: CGFloat) -> CGFloat {
        Self.height(for: text, width: width, spoken: spoken)
    }

    static func height(for text: String, width: CGFloat, spoken: Bool) -> CGFloat {
        let height = height(for: text, width: width)
        guard spoken, height > 0 else { return height }
        // A mark on the last line adds nothing; one on its own line adds it.
        if spokenMarkPlacement(for: text, width: width).inline { return height }
        return height + spokenMarkHeight + spokenMarkSpacing
    }

    static func height(for text: String, width: CGFloat) -> CGFloat {
        guard width > 0, text.isEmpty == false else { return 0 }
        let key = AgentProseCache.StringKey(
            markdown: text, pointSize: fontSize, lineSpacing: 0,
            blockSpacing: blockSpacing)
        let natural = AgentProseCache.size(key: key, width: AgentProseCache.unboundedWidth)
        let textWidth = min(natural.width, maximumTextWidth(for: width))
        return AgentProseCache.size(key: key, width: textWidth).height + padding * 2
    }

    /// The width the bubble occupies at the offered row width: its words, or the
    /// chat draft's width, whichever is smaller, plus the bubble's
    /// own padding. Computed from the same inputs as `height(for:width:)` — the
    /// two must agree, because the transcript chooses both before insertion and
    /// the laid-out bubble renders at exactly this width.
    static func bubbleWidth(for text: String, width: CGFloat) -> CGFloat {
        guard width > 0, text.isEmpty == false else { return 0 }
        let key = AgentProseCache.StringKey(
            markdown: text, pointSize: fontSize, lineSpacing: 0,
            blockSpacing: blockSpacing)
        let natural = AgentProseCache.size(key: key, width: AgentProseCache.unboundedWidth)
        let textWidth = min(natural.width, maximumTextWidth(for: width))
        return textWidth + padding * 2
    }
}

/// The bubble's text. The bubble sets its frame from the same cache that
/// measured the bubble before insertion.
@MainActor
private final class BubbleTextView: QuoteTextView {
    /// What the shown text was built from, handed over by the bubble's render,
    /// including the mention names it was measured with.
    var sourceKey: AgentProseCache.StringKey?
}

/// The bubble's long-press menu.
///
/// A selectable text view raises the platform's edit menu on a press; the
/// delegate keeps the system's actions and adds quoting when a message bar
/// can receive it. Copy and Select All remain available even if the system
/// supplies no actions for the non-editable view.
extension UserMessageBubbleView: UITextViewDelegate {
    func textView(
        _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
        guard case let .link(url) = textItem.content, url.scheme == "cortexkit-mention-agent" else { return nil }
        return UIAction { _ in MentionDisplay.open(url) }
    }

    func textView(
        _ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        let copy = UIAction(
            title: String(localized: .Chat.messageCopy), image: UIImage(systemName: "doc.on.doc")
        ) { [weak self] _ in
            self?.copyText()
        }
        let select = UIAction(title: String(localized: .Chat.messageSelectAll)) { _ in
            textView.selectedRange = NSRange(
                location: 0, length: textView.attributedText.length)
        }
        var actions = suggestedActions
        if actions.isEmpty { actions = [copy, select] }
        return ChatQuoteMenu.menu(textView: textView, ranges: ranges, suggestedActions: actions, quote: onQuote)
    }
}
