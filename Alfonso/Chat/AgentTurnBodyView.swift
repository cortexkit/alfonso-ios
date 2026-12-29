import UIKit

/// Parses and measures agent prose once per input, away from any layout pass.
///
/// Both halves used to run inside layout on the SwiftUI surface: every probe of a
/// message's size re-parsed it and laid it out again, and a conversation of long
/// messages spent longer rendering than the next probe took to arrive — a hang
/// measured at full CPU and 2.2 GB resident. The caches here answer a repeated
/// question with its first answer, and the measurement they return is built from
/// a scratch view that is never on screen, so asking for a height has no effect
/// on anything being drawn.
@MainActor
enum AgentProseCache {
    /// Everything the attributed form of a message depends on.
    ///
    /// Compared by INPUT rather than by result: building the attributed string
    /// parses the whole message, so a render that would produce the same string
    /// is skipped instead.
    struct StringKey: Hashable {
        let markdown: String
        let pointSize: CGFloat
        let lineSpacing: CGFloat
        let blockSpacing: CGFloat
        var listItemSpacing: CGFloat? = nil
        var mentions: MentionDisplaySnapshot

        @MainActor init(
            markdown: String, pointSize: CGFloat, lineSpacing: CGFloat, blockSpacing: CGFloat,
            listItemSpacing: CGFloat? = nil, mentions: MentionDisplaySnapshot? = nil
        ) {
            self.markdown = markdown
            self.pointSize = pointSize
            self.lineSpacing = lineSpacing
            self.blockSpacing = blockSpacing
            self.listItemSpacing = listItemSpacing
            self.mentions = mentions ?? MentionDisplay.current
        }
    }

    struct SizeKey: Hashable {
        let string: StringKey
        let width: CGFloat
    }

    /// Whether an answer is worth keeping in the shared caches.
    ///
    /// A reply that is still streaming grows every few hundred milliseconds, so
    /// the text at its live edge is a new key on every tick and is never asked
    /// about again once the next tick arrives. Keeping those answers would fill
    /// the shared caches with dead entries and, at the entry limit, drop the
    /// answers every landed row relies on. Such text is `transient`: its answers
    /// are kept only in a small separate store that the next few ticks
    /// overwrite. It isn't looked up in the shared caches either: that hashes
    /// the whole text, which a long reply would pay for at every word.
    enum Retention {
        case retained
        case transient
    }

    private static var strings: [StringKey: NSAttributedString] = [:]
    private static var sizes: [SizeKey: CGSize] = [:]
    /// The keys of each cache in the order their answers were inserted, so the
    /// oldest answers are the ones dropped at the limit.
    private static var stringOrder: [StringKey] = []
    private static var sizeOrder: [SizeKey] = []
    /// The text view retained measurements are made on. It is never in a hierarchy,
    /// and it is made once: creating a text view costs far more than laying out
    /// one message, and a chat measures every message before it shows any.
    private static let scratch = SelectableMarkdownTextView()
    private static let liveScratch = LiveMeasurement()
    /// Reports actual cache-miss measurements, in attributed-string UTF-16 units.
    /// A nonzero range start means completed paragraphs kept their TextKit layout.
    /// Tests count whole-passage work without depending on the computer's speed.
    static var onMeasurement: ((_ range: NSRange, _ passageLength: Int) -> Void)?

    /// Keep the layout of completed paragraphs as the live edge grows. A separate
    /// view prevents stored-row measurements during scrolling from discarding it.
    @MainActor
    private final class LiveMeasurement {
        private let view = SelectableMarkdownTextView()
        private var width: CGFloat = 0
        private var fitted: CGSize = .zero
        private var measured: (passage: LiveProsePassage, settledLength: Int)?

        func size(_ prose: LiveProseText, width: CGFloat) -> CGSize {
            let text = prose.text
            let storage = view.textStorage
            // Settled text is known to be the same without comparing it.
            var kept = self.width == width ? prose.kept(since: measured) : 0
            measured = (prose.passage, prose.settledLength)
            if self.width == width, storage.length == text.length,
               Self.equal(storage, text, from: kept) { return fitted }
            if self.width == width {
                let previous = storage.string as NSString
                while kept < previous.length {
                    let paragraph = previous.paragraphRange(for: NSRange(location: kept, length: 1))
                    let end = NSMaxRange(paragraph)
                    // Keep the separator too: editing it would invalidate the
                    // preceding paragraph. An unfinished paragraph is measured anew.
                    guard end <= text.length, previous.character(at: end - 1) == 10,
                          storage.attributedSubstring(from: paragraph).isEqual(
                            to: text.attributedSubstring(from: paragraph)) else { break }
                    kept = end
                }
            }
            self.width = width
            let endsInBreak = prose.endsInBlankLine
            if kept == 0 || endsInBreak {
                kept = 0
                view.attributedText = text
            } else {
                storage.replaceCharacters(
                    in: NSRange(location: kept, length: storage.length - kept),
                    with: text.attributedSubstring(from: NSRange(location: kept, length: text.length - kept)))
            }
            onMeasurement?(NSRange(location: kept, length: text.length - kept), text.length)
            fitted = endsInBreak
                ? view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) : laidOutSize(width: width)
            return fitted
        }

        /// The height `sizeThatFits` answers, before it is rounded to pixels,
        /// and the offered width, since a live reply needs only its height.
        /// Asking the view resizes its text container, which lays the whole
        /// text out again. Here the container keeps its size, so only the
        /// edited paragraphs are laid out.
        private func laidOutSize(width: CGFloat) -> CGSize {
            let container = view.textContainer
            let size = CGSize(width: width, height: .greatestFiniteMagnitude)
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            if container.size != size { container.size = size }
            view.layoutManager.ensureLayout(for: container)
            return CGSize(width: width, height: view.layoutManager.usedRect(for: container).maxY)
        }

        private static func equal(_ first: NSAttributedString, _ second: NSAttributedString, from start: Int) -> Bool {
            let range = NSRange(location: start, length: first.length - start)
            return first.attributedSubstring(from: range).isEqual(to: second.attributedSubstring(from: range))
        }
    }
    /// The last few transient answers, newest last. A streaming row asks the
    /// same question several times within one tick (its own layout, its footer
    /// size, the measurement for the next layout pass), so a handful of slots
    /// stops the repeat work without keeping any tick's text for long.
    private static var transientStrings: [(key: StringKey, value: LiveProseText)] = []
    private static var transientSizes: [(key: SizeKey, value: CGSize)] = []
    static let transientLimit = 4
    private static var liveProse = GrowingReaders<LiveProse>()
    /// Every answer ever inserted into the shared caches. Only grows, so a test
    /// can count what a piece of work added even if the caches were dropped whole
    /// at their limit in the meantime.
    private(set) static var retainedInsertions = 0
    /// The caches exist to stop repeated work, not to keep every answer forever.
    /// Past its limit a cache drops its older half. The limits hold several
    /// agents' conversations at once, so swiping between agents finds each one
    /// already measured. An attributed string costs far more memory than a
    /// size, so fewer are kept.
    private static let stringLimit = 1024
    private static let sizeLimit = 4096
    /// A width nothing wraps at, for asking a string's natural size.
    static let unboundedWidth: CGFloat = 100_000

    static func attributed(
        markdown: String, pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat, listItemSpacing: CGFloat? = nil, retention: Retention = .retained
    ) -> NSAttributedString {
        attributed(key: StringKey(
            markdown: markdown, pointSize: pointSize,
            lineSpacing: lineSpacing, blockSpacing: blockSpacing,
            listItemSpacing: listItemSpacing), retention: retention)
    }

    static func attributed(
        key: StringKey, retention: Retention = .retained
    ) -> NSAttributedString {
        guard retention == .retained else { return live(key: key).text }
        if let cached = strings[key] { return cached }
        // Live prose that has just stopped growing is already built.
        let built = transientStrings.last(where: { $0.key == key })?.value.text
            ?? MentionDisplay.$snapshot.withValue(key.mentions) {
            MarkdownAttributedText.make(
                from: key.markdown, pointSize: key.pointSize,
                lineSpacing: key.lineSpacing, blockSpacing: key.blockSpacing,
                listItemSpacing: key.listItemSpacing)
        }
        strings[key] = built
        stringOrder.append(key)
        retainedInsertions += 1
        dropOlderHalf(of: &strings, order: &stringOrder, limit: stringLimit)
        return built
    }

    /// The text of prose that is still being written: the same text as for
    /// `.retained`, built by reading only the blocks that can still change.
    static func live(key: StringKey) -> LiveProseText {
        if let cached = transientStrings.last(where: { $0.key == key }) { return cached.value }
        let style = LiveProse.Style(key)
        let built = MentionDisplay.$snapshot.withValue(key.mentions) {
            liveProse.read(key.markdown, where: { $0.style.matches(style) }) { LiveProse(style: style) }
        }
        transientStrings.append((key, built))
        if transientStrings.count > transientLimit { transientStrings.removeFirst() }
        return built
    }

    /// Builds the next live prose from its start.
    static func forgetLiveProse() {
        liveProse = .init()
        transientStrings = []
        transientSizes = []
    }

    /// The size the message's prose needs at the offered width. Live prose is
    /// measured for its height alone, so its width is the offered one.
    ///
    /// Measured on a scratch text view configured exactly like the realised one:
    /// same class, so the same layout engine answers both, and never in a
    /// hierarchy, so the measurement cannot feed back into anything on screen.
    static func size(
        markdown: String, width: CGFloat, pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat, listItemSpacing: CGFloat? = nil, retention: Retention = .retained
    ) -> CGSize {
        size(key: StringKey(
            markdown: markdown, pointSize: pointSize,
            lineSpacing: lineSpacing, blockSpacing: blockSpacing, listItemSpacing: listItemSpacing),
            width: width, retention: retention)
    }

    static func size(
        key: StringKey, width: CGFloat, retention: Retention = .retained
    ) -> CGSize {
        guard width > 0 else { return .zero }
        let sizeKey = SizeKey(string: key, width: width)
        let fitted: CGSize
        if retention == .transient {
            if let cached = transientSizes.last(where: { $0.key == sizeKey }) { return cached.value }
            fitted = liveScratch.size(live(key: key), width: width)
        } else {
            if let cached = sizes[sizeKey] { return cached }
            let text = attributed(key: key)
            if let live = transientSizes.last(where: { $0.key == sizeKey }) {
                fitted = live.value
            } else {
                scratch.attributedText = text
                onMeasurement?(NSRange(location: 0, length: text.length), text.length)
                fitted = scratch.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            }
        }
        let size = CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
        switch retention {
        case .retained:
            sizes[sizeKey] = size
            sizeOrder.append(sizeKey)
            retainedInsertions += 1
            dropOlderHalf(of: &sizes, order: &sizeOrder, limit: sizeLimit)
        case .transient:
            transientSizes.append((sizeKey, size))
            if transientSizes.count > transientLimit { transientSizes.removeFirst() }
        }
        return size
    }

    /// The size of live prose that a later segment has ended: kept like any
    /// finished text's, but measured by reading only its end.
    static func finishedSize(key: StringKey, width: CGFloat) -> CGSize {
        if !isCached(key, width: width) { _ = size(key: key, width: width, retention: .transient) }
        return size(key: key, width: width)
    }

    /// Whether a size at `width` is kept for `key`, without measuring it.
    static func isCached(_ key: StringKey, width: CGFloat) -> Bool {
        sizes[SizeKey(string: key, width: width)] != nil
    }

    /// Drops the older half of a cache's answers once it holds more than `limit`.
    private static func dropOlderHalf<Key: Hashable, Value>(
        of cache: inout [Key: Value], order: inout [Key], limit: Int
    ) {
        guard cache.count > limit else { return }
        let dropped = order.count / 2
        for key in order.prefix(dropped) { cache.removeValue(forKey: key) }
        order.removeFirst(dropped)
    }
}

/// An agent's prose as one continuously selectable body of text.
///
/// A single text view holds a whole segment of the message, so a press-and-drag
/// runs across paragraphs and lists and the platform's own selection controls
/// apply. Block structure survives as paragraph styling rather than as separate
/// views. Fenced code never lives here: it cannot wrap, so the body's owner lifts
/// it into its own scrollable view before the text is built.
@MainActor
final class SelectableMarkdownTextView: QuoteTextView, UITextViewDelegate {
    var onQuote: ((String) -> Void)?
    /// For words of a Fonso in a text without a link scope.
    var onReport: ((String) -> Void)?
    var toolItemAction: ((String, UIView) -> (() -> Void)?)?
    private static let toolItemScheme = "cortexkit-tool-item"
    var copyTextOverride: String?
    /// Copy tests inject a private pasteboard without changing UIKit's default Copy.
    var copyDestination: TextCopyDestination?
    var prefersContainingContextMenu = false

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // The post menu owns a hold; ordinary taps can still open links.
        if prefersContainingContextMenu, gestureRecognizer is UILongPressGestureRecognizer { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// A whole exported reply keeps the language's canonical copy form. Partial
    /// selections still copy only the visible words the reader selected.
    override func copy(_ sender: Any?) {
        if let copyTextOverride, selectedRange.location == 0, selectedRange.length == textStorage.length {
            (copyDestination ?? TextCopyDestination()).copy(copyTextOverride)
        } else if let copyDestination {
            if let range = selectedTextRange, !range.isEmpty, let selection = text(in: range) {
                copyDestination.copy(selection)
            }
        } else {
            super.copy(sender)
        }
    }

    func textView(
        _ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        ChatQuoteMenu.menu(textView: textView, ranges: ranges, suggestedActions: suggestedActions, quote: onQuote,
                           report: onReport ?? linkScope?.reportWords)
    }
    /// What the shown text was built from, so the view can measure itself against
    /// the same cache that sized it before insertion.
    private(set) var sourceKey: AgentProseCache.StringKey?
    /// Whether the shown text's measurements belong in the shared caches; see
    /// `AgentProseCache.Retention`.
    private var retention: AgentProseCache.Retention = .retained
    /// The live prose this view shows, and how much of it is settled, so its
    /// next text replaces only what follows. Nil for any other text.
    private var shownLive: (passage: LiveProsePassage, settledLength: Int)?
    private var shownColor: UIColor?
    /// The last answer of `intrinsicSize(at:)`, which layout asks of every
    /// segment of a live reply at every step.
    private var measured: (width: CGFloat, size: CGSize)?
    private var lastLayoutWidth: CGFloat = 0
    /// Decides which of this text's links open, and opens them when tapped.
    private let links: ChatLinks
    /// The text as built, before its links were styled, kept so they can be
    /// styled again when the set of links that open changes. Nil when the text
    /// has no link.
    private var linkedText: NSAttributedString?
    /// The ranges of the ask links drawn as amber chips.
    private(set) var chipRanges: [NSRange] = []
    /// The ranges of the file and artifact links drawn as card chips.
    private(set) var documentChipRanges: [NSRange] = []
    /// The amber chips, which mark ask links still waiting for the phone's
    /// user to answer them, drawn behind the text. Readable by tests.
    let chipLayer = CAShapeLayer()
    /// The card-coloured chips, which mark file and artifact links confirmed
    /// on the computer running the conversation, drawn behind the text.
    /// Readable by tests.
    let documentChipLayer = CAShapeLayer()
    /// The link checks of the conversation this text is in (`ChatLinkScope`),
    /// which ask the paired computer running the conversation about the files
    /// and artifacts the text's links name. Without one, those links read as
    /// plain text.
    var linkScope: ChatLinkScope? {
        didSet {
            guard linkScope !== oldValue, let linkedText else { return }
            linkScope?.check(ChatLinks.targets(in: linkedText))
            restyleLinks()
        }
    }
    /// A clear, untouchable view moved over the first line of a tapped file
    /// or artifact link. The reader's zoom transition starts from it, so the
    /// reader appears to grow out of the link.
    private let linkAnchor = UIView()

    init(links: ChatLinks = .shared) {
        self.links = links
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        // The conversation scrolls; this must not. Left scrollable it would size
        // to a single line and swallow drags meant for the conversation.
        isScrollEnabled = false
        backgroundColor = .clear
        // The row owns the message's spacing, so the text contributes none.
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        // Links are the only tappable content; without this a press on ordinary
        // text can be swallowed by the data detector rather than selecting.
        dataDetectorTypes = []
        // Each link's look comes from the text itself (`ChatLinks.shown`), so a
        // link that doesn't open reads as plain text.
        linkTextAttributes = [:]
        delegate = self
        layer.insertSublayer(chipLayer, at: 0)
        layer.insertSublayer(documentChipLayer, at: 0)
        // A standalone layer animates every property change by default, so a
        // chip would slide and fade whenever its text changed or its row was
        // reused. Chips are drawn in place instead.
        for chips in [chipLayer, documentChipLayer] {
            chips.actions = [
                "path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(),
            ]
        }
        // Clear and untouchable, so it changes nothing on screen; left
        // visible, because a hidden view can't be zoomed out of.
        linkAnchor.isUserInteractionEnabled = false
        linkAnchor.backgroundColor = .clear
        addSubview(linkAnchor)
        // The chips' colours are resolved during layout (see `drawChips`), so an
        // appearance change asks for a layout pass.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func setMarkdown(
        _ markdown: String, pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat, listItemSpacing: CGFloat? = nil, foregroundColor: UIColor? = nil,
        retention: AgentProseCache.Retention = .retained
    ) {
        let key = AgentProseCache.StringKey(
            markdown: markdown, pointSize: pointSize,
            lineSpacing: lineSpacing, blockSpacing: blockSpacing, listItemSpacing: listItemSpacing)
        sourceKey = key
        measured = nil
        self.retention = retention
        // A view can be handed new text at the same width, as live thinking is
        // on every tick, so the height it reports must be asked for again.
        invalidateIntrinsicContentSize()
        let live = retention == .transient ? AgentProseCache.live(key: key) : nil
        if live != nil { keepLayoutWhenGrowing() }
        let keeps = shownColor == foregroundColor && live?.endsInBlankLine == false
        let kept = keeps ? live?.kept(since: shownLive) ?? 0 : 0
        let text = live?.text ?? AgentProseCache.attributed(key: key)
        if let foregroundColor {
            let styled = NSMutableAttributedString(attributedString: text)
            styled.addAttribute(
                .foregroundColor, value: foregroundColor,
                range: NSRange(location: 0, length: styled.length))
            show(styled, keeping: kept)
        } else {
            show(text, keeping: kept)
        }
        shownLive = live.map { ($0.passage, $0.settledLength) }
        shownColor = foregroundColor
    }

    /// One inline block in its caller's typography, without the chat font cache.
    func setMarkdown(
        _ markdown: String, font: UIFont, color: UIColor, linkColor: UIColor?, lineSpacing: CGFloat
    ) {
        setLinkedText(MarkdownAttributedText.inline(
            markdown, font: font, lineSpacing: lineSpacing, keepingLinks: true,
            color: color, linkColor: linkColor, underlineLinks: true, preservingBaseFont: true))
    }

    /// Shows text already built with its links kept, such as a board item's
    /// inline markdown (`MarkdownAttributedText.inline` with `keepingLinks`),
    /// styling its links as `setMarkdown` does. Such text has no cached
    /// measurements, so its height comes from asking the view
    /// (`sizeThatFits`), not from `intrinsicContentSize`.
    func setLinkedText(_ text: NSAttributedString, retention: AgentProseCache.Retention = .retained) {
        sourceKey = nil
        self.retention = retention
        if retention == .transient, textStorage.isEqual(to: text) { return }
        // Live rich prose is measured before drawing and receives exact frames.
        // Its word edits need no intrinsic-size or constraint-solver pass.
        if retention != .transient { invalidateIntrinsicContentSize() }
        show(text)
    }

    /// Shows `text`, with each link styled by whether it opens
    /// (`ChatLinks.shown`). The files and artifacts its links name are
    /// checked through `linkScope`; when those checks answer,
    /// `ChatLinks.restyle(for:)` has this view style its links again.
    ///
    /// The first `kept` units are known to be the text already shown, up to a
    /// paragraph's end. They keep their layout, and aren't compared or styled
    /// again.
    private func show(_ text: NSAttributedString, keeping kept: Int = 0) {
        shownLive = nil
        guard Self.containsLink(text) || (toolItemAction != nil && Self.containsLink(text, key: .toolOpenItem)) else {
            linkedText = nil
            chipRanges = []
            documentChipRanges = []
            chipLayer.path = nil
            documentChipLayer.path = nil
            // Preserve TextKit's laid-out prefix when new words leave its styling
            // intact. Markdown that changes earlier styling takes the full path.
            let oldLength = textStorage.length
            let shown = NSRange(location: kept, length: oldLength - kept)
            if retention == .transient, oldLength > 0, text.length > oldLength,
               text.attributedSubstring(from: shown).isEqual(to: textStorage.attributedSubstring(from: shown)) {
                textStorage.append(text.attributedSubstring(
                    from: NSRange(location: oldLength, length: text.length - oldLength)))
            } else if kept > 0 {
                textStorage.replaceCharacters(in: shown, with: text.attributedSubstring(
                    from: NSRange(location: kept, length: text.length - kept)))
            } else if retention == .transient, sourceKey == nil {
                textStorage.setAttributedString(text)
            } else {
                attributedText = text
            }
            return
        }
        links.register(self)
        if kept > 0, toolItemAction == nil, showLinks(of: text, after: kept) { return }
        linkedText = text
        linkScope?.check(ChatLinks.targets(in: text))
        apply(shownLinks(text))
    }

    /// Styles and shows only the text after the first `kept` units, whose links
    /// stand as they were last styled. False, having done nothing, when a link
    /// runs across that place: its chip is one shape, drawn from both sides.
    private func showLinks(of text: NSAttributedString, after kept: Int) -> Bool {
        guard !(chipRanges + documentChipRanges).contains(where: { $0.location < kept && NSMaxRange($0) > kept }),
              kept == text.length || text.attribute(.link, at: kept - 1, effectiveRange: nil) == nil
                || text.attribute(.link, at: kept, effectiveRange: nil) == nil else { return false }
        let rest = text.attributedSubstring(from: NSRange(location: kept, length: text.length - kept))
        linkedText = text
        linkScope?.check(ChatLinks.targets(in: rest))
        let shown = links.shown(rest, scope: linkScope)
        func moved(_ ranges: [NSRange]) -> [NSRange] {
            ranges.map { NSRange(location: $0.location + kept, length: $0.length) }
        }
        textStorage.replaceCharacters(in: NSRange(location: kept, length: textStorage.length - kept), with: shown.text)
        chipRanges = chipRanges.filter { $0.location < kept } + moved(shown.chips)
        documentChipRanges = documentChipRanges.filter { $0.location < kept } + moved(shown.documentChips)
        setNeedsLayout()
        return true
    }

    /// Styles the links again, after the set of links that open changed.
    func restyleLinks() {
        guard let linkedText else { return }
        let shown = shownLinks(linkedText)
        guard shown.chips != chipRanges || shown.documentChips != documentChipRanges
                || !shown.text.isEqual(to: attributedText) else { return }
        apply(shown)
    }

    private func shownLinks(_ text: NSAttributedString) -> (text: NSAttributedString, chips: [NSRange], documentChips: [NSRange]) {
        let shown = links.shown(text, scope: linkScope)
        guard let toolItemAction, Self.containsLink(text, key: .toolOpenItem) else { return shown }
        let styled = NSMutableAttributedString(attributedString: shown.text)
        shown.text.enumerateAttribute(.toolOpenItem, in: NSRange(location: 0, length: shown.text.length)) { value, range, _ in
            guard let id = value as? String, toolItemAction(id, self) != nil,
                  let url = URL(string: "\(Self.toolItemScheme):\(range.location)") else { return }
            styled.addAttributes([.link: url, .foregroundColor: RichTone.info.ink,
                                  .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        return (styled, shown.chips, shown.documentChips)
    }

    private func apply(_ shown: (text: NSAttributedString, chips: [NSRange], documentChips: [NSRange])) {
        attributedText = shown.text
        chipRanges = shown.chips
        documentChipRanges = shown.documentChips
        setNeedsLayout()
    }

    private static func containsLink(_ text: NSAttributedString, key: NSAttributedString.Key = .link) -> Bool {
        var found = false
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Draws a rounded chip behind each chip range, from the text's own line
    /// rectangles, so a chip follows its words across a line break: amber for
    /// an ask still waiting for the phone's user to answer it, and the agent
    /// page's card colours (`AgentPagePalette.UIColors.card` and `hairline`)
    /// for a confirmed file or artifact. A layer colour holds one value, so the chips' light-or-dark
    /// colours are resolved here against the view's traits on every layout
    /// pass, and the view asks for one when the appearance changes
    /// (registered in `init`).
    private func drawChips() {
        draw(chipRanges, on: chipLayer,
             fill: AgentPagePalette.UIColors.amberWash, stroke: AgentPagePalette.UIColors.amberLine)
        draw(documentChipRanges, on: documentChipLayer,
             fill: AgentPagePalette.UIColors.card, stroke: AgentPagePalette.UIColors.hairline)
    }

    private func draw(_ ranges: [NSRange], on chips: CAShapeLayer, fill: UIColor, stroke: UIColor) {
        guard !ranges.isEmpty else {
            chips.path = nil
            return
        }
        let path = UIBezierPath()
        for range in ranges {
            for line in lineRects(of: range) {
                path.append(UIBezierPath(roundedRect: line.insetBy(dx: -3, dy: 0), cornerRadius: 5))
            }
        }
        chips.path = path.cgPath
        chips.fillColor = fill.resolvedColor(with: traitCollection).cgColor
        chips.strokeColor = stroke.resolvedColor(with: traitCollection).cgColor
        chips.lineWidth = 1
    }

    /// The rectangles a range of the text covers, one per line it spans.
    private func lineRects(of range: NSRange) -> [CGRect] {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let span = textRange(from: start, to: end) else { return [] }
        return selectionRects(for: span).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
    }

    /// A tap on a link opens it only when `ChatLinks.opens` accepts its
    /// target: a web page; an ask (a question an agent put to the phone's
    /// user) that is still waiting for an answer, since an answered ask has
    /// nothing left to do; or a file or artifact that `linkScope` has
    /// confirmed on the computer running this conversation. A file or
    /// artifact opens in the reader, which grows out of the link's first line.
    func textView(
        _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
        guard case let .link(url) = textItem.content else { return nil }
        if url.scheme == Self.toolItemScheme {
            guard toolItemPrimaryAction(at: textItem.range) != nil else { return nil }
            let range = textItem.range
            return UIAction { [weak self] _ in self?.toolItemPrimaryAction(at: range)?() }
        }
        if url.scheme == "cortexkit-mention-agent" {
            return UIAction { _ in MentionDisplay.open(url) }
        }
        let target = ChatLinkTarget(url)
        guard links.opens(target, scope: linkScope) else { return nil }
        let links = self.links
        let scope = linkScope
        let source = anchor(over: textItem.range)
        let words = textView.attributedText.attributedSubstring(from: textItem.range).string
        return UIAction { _ in links.open(target, words: words, scope: scope, source: source) }
    }

    /// Whether a tap at `point` belongs to a link, with a little room around its words.
    func hasLink(at point: CGPoint) -> Bool {
        guard let range = characterRange(at: point), firstRect(for: range).insetBy(dx: -8, dy: -4).contains(point) else { return false }
        let index = offset(from: beginningOfDocument, to: range.start)
        return index < textStorage.length && textStorage.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    func toolItemPrimaryAction(at range: NSRange) -> (() -> Void)? {
        guard range.location >= 0, range.location < textStorage.length,
              let id = textStorage.attribute(.toolOpenItem, at: range.location, effectiveRange: nil) as? String else { return nil }
        return toolItemAction?(id, self)
    }

    /// Places the link anchor over the first line of `range` and returns it.
    private func anchor(over range: NSRange) -> UIView {
        linkAnchor.frame = lineRects(of: range).first ?? CGRect(origin: .zero, size: CGSize(width: 1, height: 1))
        return linkAnchor
    }

    /// A long press on a web link offers the system's link menu. An ask chip
    /// offers none: its only action is the tap.
    func textView(
        _ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu
    ) -> UITextItem.MenuConfiguration? {
        guard case let .link(url) = textItem.content, case .web = ChatLinkTarget(url) else {
            return nil
        }
        return UITextItem.MenuConfiguration(menu: defaultMenu)
    }

    /// Marks the shown text as settled: from now on its measurements are kept in
    /// the shared caches. Used when text that was still arriving stops changing.
    func settleRetention() {
        guard retention != .retained else { return }
        retention = .retained
        measured = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The height the text needs is a function of the width it is given, so a
        // width change is the only thing that can stale the size this view
        // reports. Recomputed from the text at the new width — never read back
        // from whatever the view was laid out as tall.
        if bounds.width != lastLayoutWidth {
            lastLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        drawChips()
    }

    override var intrinsicContentSize: CGSize {
        intrinsicSize(at: bounds.width)
    }

    fileprivate func intrinsicSize(at width: CGFloat) -> CGSize {
        guard let key = sourceKey, width > 0 else {
            return CGSize(
                width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        if let measured, measured.width == width { return measured.size }
        let height = AgentProseCache.size(key: key, width: width, retention: retention).height
        let size = CGSize(width: UIView.noIntrinsicMetric, height: height)
        measured = (width, size)
        return size
    }
}

extension UIView {
    /// Places the view by its bounds and centre, as Auto Layout places a view,
    /// rather than by `frame`: a transform on the view then still applies
    /// around the placed box. The send effect moves a landed bubble that way.
    func setLayoutFrame(_ rect: CGRect) {
        if bounds.size != rect.size { bounds.size = rect.size }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if self.center != center { self.center = center }
    }
}

/// Keeps detached reply measurement on the same pixel grid as the drawn stack.
@MainActor
enum AgentReplyPixelGrid {
    private static let scale = max(1, UIGraphicsImageRendererFormat.default().scale)

    static func align(_ points: CGFloat, rounding: FloatingPointRoundingRule = .up) -> CGFloat {
        let pixels = points * scale
        let nearest = pixels.rounded()
        // Adding pixel-aligned fractions can leave a tiny floating-point remainder.
        return (abs(pixels - nearest) < 0.000_001 ? nearest : pixels.rounded(rounding)) / scale
    }
}

/// One fenced code block from an agent's reply.
///
/// Drawn monospaced and scrollable sideways rather than wrapped, so indentation
/// and column alignment survive. A text view wraps every line to the view's
/// width, and agents post diffs, aligned gate output and long commands where the
/// columns ARE the content — wrapping rearranges exactly what the reader is
/// comparing. A copy button stands in for selection across the block, which the
/// scroll view no longer offers as part of the surrounding prose.
@MainActor
final class AgentCodeBlockScrollView: UIView {
    var copyDestination = TextCopyDestination()
    static let padding: CGFloat = 8
    static let cornerRadius: CGFloat = 6
    static let codeBackground = UIColor.secondaryLabel.withAlphaComponent(0.12)
    /// The strip above the code that holds the copy button.
    ///
    /// The button used to float over the block's top-right corner, and any first
    /// line long enough to reach that corner ran underneath it, so the end of the
    /// line was hidden until the reader scrolled. Giving the button its own strip
    /// costs this much height per block and hides nothing.
    static let copyStripHeight: CGFloat = 26
    private static let copyButtonSide: CGFloat = 26

    private let scroller = UIScrollView()
    private let contentLabel = UILabel()
    private let copyButton = UIButton(type: .system)
    private let code: String
    private let language: String?
    private lazy var labelHeight = Self.contentSize(of: contentLabel).height
    private let more: ShowAllButton?

    init(code: String, language: String? = nil, pointSize: CGFloat, lineSpacing: CGFloat) {
        self.code = code
        self.language = language
        let cut = LongReplyBlock.cut(code)
        more = cut.map { ShowAllButton(String(localized: .Chat.writtenAllLines(count: $0.lines))) }
        super.init(frame: .zero)

        layer.cornerRadius = Self.cornerRadius
        // The view's own background rather than its layer's: a layer colour
        // holds the value resolved once, and would stay the light one after a
        // switch to dark.
        backgroundColor = Self.codeBackground

        scroller.showsHorizontalScrollIndicator = false
        scroller.showsVerticalScrollIndicator = false
        scroller.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroller)

        // The content lays out at its natural width — one line per source line,
        // however long — and the scroll view carries the overflow. Capping the
        // label at the viewport would wrap the code, which is the defect this
        // view exists to prevent.
        let shown = cut?.shown ?? code
        let text = Self.attributedCode(shown, pointSize: pointSize, lineSpacing: lineSpacing)
        CodeInk.color(text, language: language)
        contentLabel.attributedText = text
        contentLabel.numberOfLines = 0
        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.setContentHuggingPriority(.required, for: .horizontal)
        contentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        scroller.addSubview(contentLabel)

        copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyButton.tintColor = .secondaryLabel
        copyButton.accessibilityLabel = String(localized: .Chat.codeCopy)
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        // In its own strip above the code, fixed in size, so the block's height
        // stays a pure function of the code and is still known before insertion.
        addSubview(copyButton)
        if let language {
            let word = UILabel()
            word.text = language
            word.font = .systemFont(ofSize: 12, weight: .medium)
            word.textColor = AgentPagePalette.UIColors.inkSoft
            word.translatesAutoresizingMaskIntoConstraints = false
            addSubview(word)
            NSLayoutConstraint.activate([
                word.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
                word.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -Self.padding),
                word.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            ])
        }
        if let more {
            more.addAction(UIAction { [weak self] _ in self?.showAll() }, for: .touchUpInside)
            more.translatesAutoresizingMaskIntoConstraints = false
            addSubview(more)
            NSLayoutConstraint.activate([
                more.leadingAnchor.constraint(equalTo: leadingAnchor),
                more.trailingAnchor.constraint(equalTo: trailingAnchor),
                more.bottomAnchor.constraint(equalTo: bottomAnchor),
                more.heightAnchor.constraint(equalToConstant: ShowAllButton.height),
            ])
        }

        NSLayoutConstraint.activate([
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroller.bottomAnchor.constraint(equalTo: more?.topAnchor ?? bottomAnchor),

            contentLabel.topAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.topAnchor,
                constant: Self.copyStripHeight + Self.padding),
            contentLabel.leadingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.leadingAnchor, constant: Self.padding),
            contentLabel.trailingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.trailingAnchor, constant: -Self.padding),
            contentLabel.bottomAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.bottomAnchor, constant: -Self.padding),
            // One scroll axis: the content is as tall as the block, and only its
            // width overflows.
            contentLabel.heightAnchor.constraint(equalToConstant: labelHeight),
            contentLabel.heightAnchor.constraint(
                equalTo: scroller.frameLayoutGuide.heightAnchor,
                constant: -(Self.copyStripHeight + Self.padding * 2)),

            copyButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            copyButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            copyButton.widthAnchor.constraint(equalToConstant: Self.copyButtonSide),
            copyButton.heightAnchor.constraint(equalToConstant: Self.copyButtonSide),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The code's own size at an unbounded width: every line keeps its length.
    static func contentSize(
        _ code: String, pointSize: CGFloat, lineSpacing: CGFloat
    ) -> CGSize {
        let scratch = UILabel()
        scratch.attributedText = attributedCode(
            code, pointSize: pointSize, lineSpacing: lineSpacing)
        scratch.numberOfLines = 0
        return contentSize(of: scratch)
    }

    private static func contentSize(of label: UILabel) -> CGSize {
        let fitted = label.sizeThatFits(
            CGSize(width: AgentProseCache.unboundedWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(fitted.width), height: AgentReplyPixelGrid.align(fitted.height))
    }

    /// The height the block needs at ANY width.
    ///
    /// Width-independent because the code does not wrap: a line that does not fit
    /// sideways scrolls rather than breaking, so the block is as tall at a narrow
    /// width as at a wide one.
    static func height(
        for code: String, pointSize: CGFloat, lineSpacing: CGFloat
    ) -> CGFloat {
        let cut = LongReplyBlock.cut(code)
        return contentSize(cut?.shown ?? code, pointSize: pointSize, lineSpacing: lineSpacing).height
            + copyStripHeight + padding * 2 + (cut == nil ? 0 : ShowAllButton.height)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(
            width: UIView.noIntrinsicMetric,
            height: labelHeight + Self.copyStripHeight + Self.padding * 2 + (more == nil ? 0 : ShowAllButton.height))
    }

    private func showAll() {
        presentingController?.present(LongCodePage(code: code, language: language), animated: true)
    }

    private static func attributedCode(
        _ code: String, pointSize: CGFloat, lineSpacing: CGFloat
    ) -> NSMutableAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        return NSMutableAttributedString(
            string: code,
            attributes: [
                .font: UIFont.monospacedSystemFont(
                    ofSize: pointSize - 2, weight: .regular),
                .foregroundColor: UIColor.label,
                .paragraphStyle: style,
            ])
    }

    @objc private func copyTapped() {
        copyDestination.copy(code)
        Haptics.play(.light)
        copyButton.setImage(UIImage(systemName: "checkmark"), for: .normal)
        copyButton.accessibilityLabel = String(localized: .Chat.codeCopied)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self else { return }
            self.copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
            self.copyButton.accessibilityLabel = String(localized: .Chat.codeCopy)
        }
    }
}

/// One markdown table from an agent reply, drawn as fixed UIKit columns.
///
/// Rows are measured from the same labels and fixed widths used for drawing, so
/// the transcript can choose the enclosing row height before insertion. Wide
/// tables scroll at the screen edges; narrow tables remain at the prose margins.
@MainActor
final class AgentTableBlockScrollView: UIView, UIContextMenuInteractionDelegate {
    var copyDestination = TextCopyDestination()
    static let columnSpacing: CGFloat = 14
    static let rowVerticalPadding: CGFloat = 12
    static let minimumRowHeight: CGFloat = 44
    static let separatorHeight: CGFloat = 0.5
    static let scrollIndicatorSpace: CGFloat = 5
    static let fullBleedInset = TranscriptRowView.horizontalPadding

    final class RowView: UIView {
        let labels: [UILabel]
        let widths: [CGFloat]

        init(
            cells: [String], widths: [CGFloat], alignments: [MarkdownTableAlignment],
            font: UIFont, lineSpacing: CGFloat
        ) {
            self.widths = widths
            labels = widths.indices.map { column in
                let label = UILabel()
                label.attributedText = MarkdownAttributedText.inline(
                    cells.indices.contains(column) ? cells[column] : "",
                    font: font, lineSpacing: lineSpacing)
                label.numberOfLines = 0
                label.textAlignment = Self.textAlignment(
                    alignments.indices.contains(column)
                        ? alignments[column] : .unspecified)
                return label
            }
            super.init(frame: .zero)
            labels.forEach(addSubview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func layoutSubviews() {
            super.layoutSubviews()
            var x: CGFloat = 0
            for (index, label) in labels.enumerated() {
                label.frame = CGRect(
                    x: x, y: AgentTableBlockScrollView.rowVerticalPadding,
                    width: widths[index],
                    height: bounds.height - AgentTableBlockScrollView.rowVerticalPadding * 2)
                x += widths[index] + AgentTableBlockScrollView.columnSpacing
            }
        }

        private static func textAlignment(
            _ alignment: MarkdownTableAlignment
        ) -> NSTextAlignment {
            switch alignment {
            case .center: .center
            case .trailing: .right
            case .unspecified, .leading: .left
            }
        }
    }

    private let scroller = UIScrollView()
    private let tableContent = UIView()
    private let rowViews: [RowView]
    private let separators: [UIView]
    private let rowHeights: [CGFloat]
    private let tableWidth: CGFloat
    private let tableHeight: CGFloat
    private let copiedText: String
    private let more: ShowAllButton?
    private var measuredWidth: CGFloat = 0

    init(
        header: [String], rows: [[String]], alignments: [MarkdownTableAlignment],
        pointSize: CGFloat, lineSpacing: CGFloat
    ) {
        let table = LongTable(header: header, rows: rows, alignments: alignments)
        let isCut = rows.count > LongReplyBlock.shownRows
        more = isCut ? ShowAllButton(String(localized: .Chat.writtenAllRows(count: rows.count))) : nil
        copiedText = MarkdownTableLayout.copiedText(
            header: header, rows: rows, alignments: alignments)
        let rows = isCut ? Array(rows.prefix(LongReplyBlock.shownRows)) : rows
        let widths = Self.columnWidths(
            header: header, rows: rows, pointSize: pointSize, lineSpacing: lineSpacing)
        let allRows = [header] + rows
        let fonts = [UIFont.systemFont(ofSize: pointSize, weight: .semibold)]
            + rows.map { _ in UIFont.systemFont(ofSize: pointSize) }
        rowHeights = zip(allRows, fonts).map { cells, font in
            Self.rowHeight(
                cells: cells, widths: widths, font: font, lineSpacing: lineSpacing)
        }
        tableWidth = widths.reduce(0, +)
            + Self.columnSpacing * CGFloat(max(widths.count - 1, 0))
        tableHeight = rowHeights.reduce(0, +)
            + Self.separatorHeight * CGFloat(max(allRows.count - 1, 0))
        rowViews = zip(allRows, fonts).map { cells, font in
            RowView(
                cells: cells, widths: widths, alignments: alignments,
                font: font, lineSpacing: lineSpacing)
        }
        separators = (0..<max(allRows.count - 1, 0)).map { _ in
            let separator = UIView()
            separator.backgroundColor = UIColor.separator.withAlphaComponent(0.28)
            return separator
        }
        super.init(frame: .zero)

        clipsToBounds = false
        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.alwaysBounceHorizontal = false
        addSubview(scroller)
        scroller.addSubview(tableContent)
        rowViews.forEach(tableContent.addSubview)
        separators.forEach(tableContent.addSubview)
        if let more {
            more.addAction(UIAction { [weak self] _ in
                self?.presentingController?.present(LongTablePage(table), animated: true)
            }, for: .touchUpInside)
            addSubview(more)
        }

        isAccessibilityElement = true
        accessibilityLabel = String(localized: .Chat.tableSaid)
        accessibilityCustomActions = [UIAccessibilityCustomAction(
            name: String(localized: .Chat.tableCopy), target: self,
            selector: #selector(copyTableForAccessibility))]
        if let more {
            // The table reads as one element, so its button has to be an action of it.
            accessibilityCustomActions?.append(UIAccessibilityCustomAction(name: more.title) { [weak more] _ in
                more?.sendActions(for: .touchUpInside)
                return true
            })
        }
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Touches in the bleed strip belong to the table.
    ///
    /// A wide table's scroller is deliberately laid out past this view's own
    /// bounds so a clipped column meets the screen edge rather than the text
    /// margin. UIKit hit-tests a subview only after its parent claims the
    /// point, so without this a drag STARTED in that strip reaches nothing and
    /// the table refuses to scroll under exactly the finger placement the
    /// full-bleed layout invites.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let bleed = tableWidth > bounds.width ? Self.fullBleedInset : 0
        return bounds.insetBy(dx: -bleed, dy: 0).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if measuredWidth != bounds.width {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        let isWide = tableWidth > bounds.width
        let bleed = isWide ? Self.fullBleedInset : 0
        scroller.setFrameKeepingBounce(CGRect(
            x: -bleed, y: 0, width: bounds.width + bleed * 2,
            height: bounds.height - (more == nil ? 0 : ShowAllButton.height)))
        more?.frame = CGRect(x: 0, y: bounds.height - ShowAllButton.height, width: bounds.width, height: ShowAllButton.height)
        scroller.contentInset = UIEdgeInsets(
            top: 0, left: bleed, bottom: 0, right: bleed)
        scroller.showsHorizontalScrollIndicator = isWide
        scroller.contentSize = CGSize(width: tableWidth, height: tableHeight)
        tableContent.frame = CGRect(x: 0, y: 0, width: tableWidth, height: tableHeight)

        var y: CGFloat = 0
        for index in rowViews.indices {
            rowViews[index].frame = CGRect(
                x: 0, y: y, width: tableWidth, height: rowHeights[index])
            y += rowHeights[index]
            if separators.indices.contains(index) {
                separators[index].frame = CGRect(
                    x: 0, y: y, width: tableWidth, height: Self.separatorHeight)
                y += Self.separatorHeight
            }
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height(at: bounds.width))
    }

    /// The table's height when given `width`: taller by the scroll bar's room
    /// when its columns don't fit.
    func height(at width: CGFloat) -> CGFloat {
        Self.height(tableHeight: tableHeight, tableWidth: tableWidth, width: width, isCut: more != nil)
    }

    static func height(
        header: [String], rows: [[String]], width: CGFloat,
        pointSize: CGFloat, lineSpacing: CGFloat
    ) -> CGFloat {
        let isCut = rows.count > LongReplyBlock.shownRows
        let rows = isCut ? Array(rows.prefix(LongReplyBlock.shownRows)) : rows
        let widths = columnWidths(
            header: header, rows: rows, pointSize: pointSize, lineSpacing: lineSpacing)
        let allRows = [header] + rows
        let heights = allRows.enumerated().map { index, cells in
            rowHeight(
                cells: cells, widths: widths,
                font: UIFont.systemFont(
                    ofSize: pointSize, weight: index == 0 ? .semibold : .regular),
                lineSpacing: lineSpacing)
        }
        let contentWidth = widths.reduce(0, +)
            + columnSpacing * CGFloat(max(widths.count - 1, 0))
        let contentHeight = heights.reduce(0, +)
            + separatorHeight * CGFloat(max(allRows.count - 1, 0))
        return height(tableHeight: contentHeight, tableWidth: contentWidth, width: width, isCut: isCut)
    }

    /// Column widths from each cell measured exactly as a row draws it: the
    /// same inline rendering, font and weight. Measuring and drawing from one
    /// description is what keeps a cell that fits on one line from wrapping.
    static func columnWidths(
        header: [String], rows: [[String]], pointSize: CGFloat, lineSpacing: CGFloat
    ) -> [CGFloat] {
        MarkdownTableLayout.columnWidths(header: header, rows: rows) { cell, isHeader in
            MarkdownAttributedText.inline(
                cell,
                font: UIFont.systemFont(ofSize: pointSize, weight: isHeader ? .semibold : .regular),
                lineSpacing: lineSpacing
            ).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
            ).width
        }
    }

    private static func height(
        tableHeight: CGFloat, tableWidth: CGFloat, width: CGFloat, isCut: Bool
    ) -> CGFloat {
        ceil(tableHeight + (tableWidth > width ? scrollIndicatorSpace : 0)) + (isCut ? ShowAllButton.height : 0)
    }

    static func rowHeight(
        cells: [String], widths: [CGFloat], font: UIFont, lineSpacing: CGFloat
    ) -> CGFloat {
        let textHeight = widths.indices.map { column in
            let label = UILabel()
            label.attributedText = MarkdownAttributedText.inline(
                cells.indices.contains(column) ? cells[column] : "",
                font: font, lineSpacing: lineSpacing)
            label.numberOfLines = 0
            return ceil(label.sizeThatFits(CGSize(
                width: widths[column], height: .greatestFiniteMagnitude)).height)
        }.max() ?? 0
        return max(minimumRowHeight, textHeight + rowVerticalPadding * 2)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [UIAction(
                title: String(localized: .Chat.tableCopy), image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                self?.copyTable()
            }])
        }
    }

    func copyTable() {
        copyDestination.copy(copiedText)
    }

    @objc private func copyTableForAccessibility() -> Bool {
        copyTable()
        return true
    }
}

/// A thematic break in an agent's reply: a hairline across the reply's width.
///
/// Its height is a constant, so the transcript can promise it before the view
/// exists. The line itself is one physical pixel, centred in that height.
@MainActor
final class AgentRuleView: UIView {
    static let height: CGFloat = 1

    private let line = UIView()

    init() {
        super.init(frame: .zero)
        line.backgroundColor = .separator
        addSubview(line)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let thickness = 1 / max(scale, 1)
        line.frame = CGRect(
            x: 0, y: (bounds.height - thickness) / 2,
            width: bounds.width, height: thickness)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height)
    }
}

/// Auto Layout asks a text view for baselines even in a stack that never uses
/// them. Those queries resize the text container and lay out long passages again.
/// Give the stack the premeasured size without putting selectable text in its solver.
@MainActor
private final class AgentProseSegmentView: UIView {
    let prose: SelectableMarkdownTextView
    var width: CGFloat {
        didSet { if width != oldValue { invalidateIntrinsicContentSize() } }
    }

    init(prose: SelectableMarkdownTextView, width: CGFloat) {
        self.prose = prose
        self.width = width
        super.init(frame: .zero)
        // Leave autoresizing-mask translation on. Without frame constraints,
        // Auto Layout can briefly give the text view a zero width and undo its layout.
        addSubview(prose)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: CGSize { prose.intrinsicSize(at: width) }

    override func layoutSubviews() {
        super.layoutSubviews()
        prose.frame = bounds
    }
}

/// An agent's reply, segmented at code, table and rule boundaries, as UIKit row
/// content.
///
/// Prose segments render through the same selectable body as a reply without
/// dedicated blocks; code and tables render as horizontally scrollable views,
/// and rules as hairlines. Selection stays continuous within prose; dedicated
/// blocks expose their own copy action, which keeps copied columns intact
/// without flattening the view.
/// The height for a width is answered before the view is on screen, from the
/// segments' cached measurements — and the laid-out view renders at exactly that
/// height, because the transcript chooses each row's height ahead of insertion
/// and forbids the cell to revise it.
@MainActor
final class AgentTurnBodyView: UIView {
    var onQuote: ((String) -> Void)? {
        didSet {
            for case let segment as AgentProseSegmentView in segments {
                segment.prose.onQuote = onQuote
            }
        }
    }
    /// What the shown reply was built from.
    ///
    /// Rendering is compared by INPUT rather than by result: building the
    /// attributed form parses the whole message, and a row can be handed the same
    /// content again on reuse or refresh. Skipping an unchanged render also
    /// preserves an active selection, which assigning the text again would
    /// collapse.
    struct RenderKey: Equatable {
        var diagrams: ChatDiagrams? = nil
        let text: String
        let pointSize: CGFloat
        let lineSpacing: CGFloat
        let blockSpacing: CGFloat
        let listItemSpacing: CGFloat
    }

    private(set) var renderKey: RenderKey?
    /// The segments the views were built from, one per view in `segments`.
    private var renderedSegments: [AgentTurnSegment] = []
    /// The views drawing the segments, top to bottom. Placed by frame in
    /// `layoutSubviews`, `segmentSpacing` apart: a reply in a chat is laid out
    /// many times, and a stack view's constraints cost more than the frames.
    private var segments: [UIView] = []
    private var segmentSpacing: CGFloat = 0
    private var segmentWidth: CGFloat = 0
    /// The width `intrinsicContentSize` measures at: the last laid-out one,
    /// or the one the parent announced with `prepare(width:)`.
    private var laidOutWidth: CGFloat = 0
    /// The conversation's link-checking context (`ChatLinkScope`). It is
    /// passed to each prose segment, so the segment's file and artifact links
    /// are checked through the conversation's client on the paired computer
    /// running the conversation.
    var linkScope: ChatLinkScope? {
        didSet {
            guard linkScope !== oldValue else { return }
            for case let segment as AgentProseSegmentView in segments {
                segment.prose.linkScope = linkScope
            }
        }
    }

    /// The views drawing the reply, one per segment, in order.
    var segmentViews: [UIView] {
        segments.map { ($0 as? AgentProseSegmentView)?.prose ?? $0 }
    }

    /// Tells the body the width its parent will give it, so a parent that
    /// sizes it with Auto Layout gets the right height on the first pass.
    func prepare(width: CGFloat) {
        guard width != laidOutWidth else { return }
        laidOutWidth = width
        invalidateIntrinsicContentSize()
    }

    /// The height of the drawn segments at `laidOutWidth`, for a parent that
    /// sizes this view with Auto Layout. A row that draws only this body sets
    /// its frame instead.
    override var intrinsicContentSize: CGSize {
        guard laidOutWidth > 0 else { return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }
        return CGSize(width: UIView.noIntrinsicMetric, height: segmentFrames(width: laidOutWidth).last?.maxY ?? 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if width != laidOutWidth {
            laidOutWidth = width
            invalidateIntrinsicContentSize()
        }
        var frames = segmentFrames(width: width)
        // Fill the measured body with the last segment, except for a diagram:
        // its frame must keep the drawing's aspect ratio even after row rounding.
        if let last = frames.indices.last, !(segments[last] is ChatDiagramView), bounds.height > frames[last].minY {
            frames[last].size.height = bounds.height - frames[last].minY
        }
        for (view, frame) in zip(segments, frames) { view.setLayoutFrame(frame) }
    }

    /// Where each segment goes at `width`: each as tall as it measures, the
    /// gap between them, edges on the screen's pixels as Auto Layout put them
    /// when a stack view placed the segments.
    private func segmentFrames(width: CGFloat) -> [CGRect] {
        if segmentWidth != width {
            segmentWidth = width
            for case let segment as AgentProseSegmentView in segments { segment.width = width }
        }
        var frames: [CGRect] = []
        frames.reserveCapacity(segments.count)
        var y: CGFloat = 0
        for (index, view) in segments.enumerated() {
            if index > 0 { y += segmentSpacing }
            if let diagram = view as? ChatDiagramView {
                let size = diagram.diagram.size(fitting: width)
                frames.append(CGRect(x: (width - size.width) / 2, y: y, width: size.width, height: size.height))
                y += size.height
                continue
            }
            let height: CGFloat = switch view {
            case let segment as AgentProseSegmentView: segment.prose.intrinsicSize(at: width).height
            case let table as AgentTableBlockScrollView: table.height(at: width)
            default: view.intrinsicContentSize.height
            }
            let top = AgentReplyPixelGrid.align(y, rounding: .toNearestOrAwayFromZero)
            let bottom = AgentReplyPixelGrid.align(y + height, rounding: .toNearestOrAwayFromZero)
            frames.append(CGRect(x: 0, y: top, width: width, height: bottom - top))
            y += height
        }
        return frames
    }

    private func removeSegments(after count: Int) {
        while segments.count > count, let view = segments.popLast() {
            view.removeFromSuperview()
        }
    }

    private func appendSegment(_ view: UIView) {
        segments.append(view)
        addSubview(view)
    }

    /// Builds the segments of a reply.
    ///
    /// Skipped when the input has not changed, which is what keeps a repeated
    /// render from re-parsing every visible message — the cost that hung the
    /// SwiftUI surface inside layout.
    ///
    /// A changed reply keeps the views of every leading segment whose source is
    /// unchanged and rebuilds only from the first segment that differs. A reply
    /// that is still streaming is re-rendered on every producer tick and only its
    /// last segment normally grows, so this is what keeps a long streaming reply
    /// from rebuilding every code block and table it has already drawn.
    ///
    /// `trailingRetention` is how the LAST segment's prose measurements are
    /// cached. A streaming reply passes `.transient`, because its last segment
    /// is the text still arriving; the segments before it are settled and are
    /// cached normally, which is also what the landed row will ask for.
    func render(
        text: String, pointSize: CGFloat = defaultProsePointSize, lineSpacing: CGFloat = ReplySpacing.line,
        blockSpacing: CGFloat = ReplySpacing.block, listItemSpacing: CGFloat = ReplySpacing.listItem,
        trailingRetention: AgentProseCache.Retention = .retained, diagrams: ChatDiagrams? = nil
    ) {
        let key = RenderKey(
            diagrams: diagrams, text: text, pointSize: pointSize, lineSpacing: lineSpacing,
            blockSpacing: blockSpacing, listItemSpacing: listItemSpacing)
        guard renderKey != key else { return }
        let sameStyle = renderKey.map {
            $0.diagrams === diagrams && $0.pointSize == pointSize && $0.lineSpacing == lineSpacing
                && $0.blockSpacing == blockSpacing
                && $0.listItemSpacing == listItemSpacing
        } ?? false
        renderKey = key

        let segments = trailingRetention == .transient
            ? LiveReplyReading.segments(of: text).segments : AgentTurnSegment.split(text)
        let previous = sameStyle ? renderedSegments : []
        let shared = min(previous.count, segments.count)
        let firstChanged = (0..<shared).first { previous[$0] != segments[$0] } ?? shared

        // Growing prose needs new text, not a new text view and stack constraints
        // for every revealed word. A segment changing kind still rebuilds below.
        if trailingRetention == .transient, sameStyle,
           firstChanged == previous.count - 1, firstChanged == segments.count - 1,
           case let .prose(markdown) = segments[firstChanged],
           let segment = self.segments[firstChanged] as? AgentProseSegmentView {
            segment.prose.setMarkdown(
                LiveReplyReading.closingOpenMarks(in: markdown), pointSize: pointSize, lineSpacing: lineSpacing,
                blockSpacing: blockSpacing, listItemSpacing: listItemSpacing, retention: .transient)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            renderedSegments = segments
            return
        }

        segmentSpacing = Self.segmentGap(blockSpacing)
        removeSegments(after: firstChanged)
        // A kept segment that was the text still arriving is settled now, so its
        // measurements belong in the shared caches like any other settled text.
        for case let segment as AgentProseSegmentView in self.segments {
            segment.prose.settleRetention()
        }
        for index in firstChanged..<segments.count {
            let retention: AgentProseCache.Retention = index == segments.count - 1
                ? trailingRetention : .retained
            switch segments[index] {
            case let .prose(markdown):
                let prose = ChatRowViewPool.prose()
                prose.linkScope = linkScope
                prose.onQuote = onQuote
                prose.setMarkdown(
                    trailingRetention == .transient ? LiveReplyReading.closingOpenMarks(in: markdown) : markdown,
                    pointSize: pointSize, lineSpacing: lineSpacing,
                    blockSpacing: blockSpacing, listItemSpacing: listItemSpacing, retention: retention)
                appendSegment(AgentProseSegmentView(prose: prose, width: segmentWidth))
            case let .code(code, language):
                appendSegment(AgentCodeBlockScrollView(
                    code: code, language: language, pointSize: pointSize, lineSpacing: lineSpacing))
            case let .mermaid(code):
                if let drawing = diagrams?.drawing(for: code) {
                    appendSegment(ChatDiagramView(drawing))
                } else {
                    appendSegment(AgentCodeBlockScrollView(
                        code: code, language: "mermaid", pointSize: pointSize, lineSpacing: lineSpacing))
                }
            case let .table(header, rows, alignments):
                appendSegment(AgentTableBlockScrollView(
                    header: header, rows: rows, alignments: alignments,
                    pointSize: pointSize, lineSpacing: lineSpacing))
            case .rule:
                appendSegment(AgentRuleView())
            }
        }
        renderedSegments = segments
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// Updates a single selectable prose body. Dedicated code, table and rule
    /// views keep the normal rebuild, including their own scroll position.
    func replaceStoredProse(inSameShape text: String) -> Bool {
        guard let key = renderKey, renderedSegments.count == 1,
              let segment = segments.first as? AgentProseSegmentView else { return false }
        let prose = segment.prose
        let next = key.text == text ? renderedSegments : AgentTurnSegment.split(text)
        guard next.count == 1, case let .prose(markdown) = next[0] else { return false }
        prose.clearSelectionForReuse()
        if prose.contentOffset != .zero { prose.setContentOffset(.zero, animated: false) }
        if next != renderedSegments {
            prose.setMarkdown(markdown, pointSize: key.pointSize, lineSpacing: key.lineSpacing,
                blockSpacing: key.blockSpacing, listItemSpacing: key.listItemSpacing)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
        renderedSegments = next
        renderKey = RenderKey(text: text, pointSize: key.pointSize, lineSpacing: key.lineSpacing,
                              blockSpacing: key.blockSpacing, listItemSpacing: key.listItemSpacing)
        return true
    }

    /// The height the reply needs at the offered width, exact and side-effect
    /// free.
    ///
    /// Answered from the segments' cached measurements with nothing on screen
    /// read or laid out, so the transcript can call it before insertion.
    func height(for width: CGFloat) -> CGFloat {
        guard let key = renderKey else { return 0 }
        return Self.height(
            for: key.text, width: width, pointSize: key.pointSize,
            lineSpacing: key.lineSpacing, blockSpacing: key.blockSpacing,
            listItemSpacing: key.listItemSpacing, diagrams: key.diagrams)
    }

    /// The size a reply is drawn at. Named so the reasoning treatment can be
    /// asserted against it rather than against a literal that would drift apart
    /// from it silently.
    static let defaultProsePointSize = ComposerMetrics.pointSize

    /// `trailingRetention` has the meaning it has for `render`: a streaming
    /// reply's last segment is measured without being kept in the shared caches.
    static func height(
        for text: String, width: CGFloat, pointSize: CGFloat = defaultProsePointSize,
        lineSpacing: CGFloat = ReplySpacing.line, blockSpacing: CGFloat = ReplySpacing.block,
        listItemSpacing: CGFloat = ReplySpacing.listItem,
        trailingRetention: AgentProseCache.Retention = .retained, diagrams: ChatDiagrams? = nil
    ) -> CGFloat {
        guard width > 0, text.isEmpty == false else { return 0 }
        let isStreaming = trailingRetention == .transient
        let live = isStreaming && diagrams == nil ? LiveReplyReading.segments(of: text) : nil
        let segments = live?.segments ?? AgentTurnSegment.split(text)

        func height(of segment: AgentTurnSegment, isLast: Bool) -> CGFloat {
            switch segment {
            case let .prose(markdown):
                let key = AgentProseCache.StringKey(
                    markdown: isStreaming ? LiveReplyReading.closingOpenMarks(in: markdown) : markdown,
                    pointSize: pointSize, lineSpacing: lineSpacing, blockSpacing: blockSpacing,
                    listItemSpacing: listItemSpacing)
                guard !isStreaming || isLast else { return AgentProseCache.finishedSize(key: key, width: width).height }
                return AgentProseCache.size(key: key, width: width, retention: isLast ? trailingRetention : .retained).height
            case .rule:
                return AgentRuleView.height
            case .code, .mermaid, .table:
                if case .mermaid(let source) = segment, let drawing = diagrams?.drawing(for: source) {
                    return drawing.size(fitting: width).height
                }
                let key = BlockHeightKey(
                    segment: segment, width: width, pointSize: pointSize,
                    lineSpacing: lineSpacing)
                let remembers = isStreaming && !isLast
                if remembers, let known = settledBlockHeights[key] { return known }
                let height = blockHeight(key)
                if remembers {
                    settledBlockHeights[key] = height
                    if settledBlockHeights.count > settledBlockLimit {
                        settledBlockHeights.removeAll()
                    }
                }
                return height
            }
        }

        // A finished segment's height is kept with the segment. Even looking it
        // up in a cache would hash its whole text at every word.
        let style = live.map { _ in LiveHeightStyle(
            width: width, pointSize: pointSize, lineSpacing: lineSpacing, blockSpacing: blockSpacing,
            listItemSpacing: listItemSpacing, mentions: MentionDisplay.current) }
        var total: CGFloat = 0
        for (index, segment) in segments.enumerated() {
            let isLast = index == segments.count - 1
            if let live, let style, index < live.settledCount {
                total += live.settledHeight(at: index, style: style) { height(of: segment, isLast: isLast) }
            } else {
                total += height(of: segment, isLast: isLast)
            }
        }
        // The same gap `layoutSubviews` puts between the segment views, so the
        // rhythm promised before insertion is the rhythm the laid-out view renders.
        total += segmentGap(blockSpacing) * CGFloat(max(segments.count - 1, 0))
        return AgentReplyPixelGrid.align(total)
    }

    private static func segmentGap(_ spacing: CGFloat) -> CGFloat {
        AgentReplyPixelGrid.align(spacing, rounding: .toNearestOrAwayFromZero)
    }

    /// Everything the heights of a live reply's finished segments depend on,
    /// besides their text.
    private struct LiveHeightStyle: Hashable {
        let width: CGFloat
        let pointSize: CGFloat
        let lineSpacing: CGFloat
        let blockSpacing: CGFloat
        let listItemSpacing: CGFloat
        let mentions: MentionDisplaySnapshot
    }

    /// Everything a code block's or table's height depends on.
    private struct BlockHeightKey: Hashable {
        let segment: AgentTurnSegment
        let width: CGFloat
        let pointSize: CGFloat
        let lineSpacing: CGFloat
    }

    /// Heights of the code blocks and tables a streaming reply has finished.
    ///
    /// A streaming reply is measured on every producer tick, and measuring a
    /// code block or table lays out every line and cell, so a long reply would
    /// measure every block it had already drawn several times a second. Only
    /// blocks before the last segment are kept: those are settled, while the last
    /// one may still be growing. Bounded like the prose caches. A landed reply
    /// is measured once per row and width by the transcript's own height cache,
    /// so it does not use this.
    private static var settledBlockHeights: [BlockHeightKey: CGFloat] = [:]
    private static let settledBlockLimit = 256

    private static func blockHeight(_ key: BlockHeightKey) -> CGFloat {
        switch key.segment {
        case .prose:
            return 0
        case .rule:
            return AgentRuleView.height
        case let .code(code, _), let .mermaid(code):
            return AgentCodeBlockScrollView.height(
                for: code, pointSize: key.pointSize, lineSpacing: key.lineSpacing)
        case let .table(header, rows, _):
            return AgentTableBlockScrollView.height(
                header: header, rows: rows, width: key.width,
                pointSize: key.pointSize, lineSpacing: key.lineSpacing)
        }
    }
}

/// Reasoning rendered as secondary transcript content rather than outward prose.
///
/// Carried entirely by type: smaller and dimmer than the reply, with no panel,
/// rule or heading. A box would announce reasoning as a separate artefact, when
/// what it actually is is the same voice thinking rather than addressing the
/// reader — and at roughly a quarter of everything a model produces, a boxed
/// treatment tiles the screen with chrome. Its height is still answered before
/// insertion from the same attributed-text measurement the realised view uses.
@MainActor
final class ReasoningBodyView: UIView {
    var onQuote: ((String) -> Void)? {
        didSet { textView.onQuote = onQuote }
    }
    var onReport: ((String) -> Void)? {
        didSet { textView.onReport = onReport }
    }
    /// One point under the reply's own size. The gap has to be small enough that
    /// reasoning still reads as the same voice, and the colour does the rest.
    static let pointSize: CGFloat = 13
    static let lineSpacing: CGFloat = 2
    static let blockSpacing: CGFloat = 6
    /// Flush with the reply: an indent would reintroduce the sidebar the panel
    /// was removed to avoid.
    static let horizontalInset: CGFloat = 0
    static let verticalInset: CGFloat = 2

    private let textView = SelectableMarkdownTextView()
    private var renderedText: String?
    /// The width `intrinsicContentSize` measures at: the last laid-out one,
    /// or the one the parent announced with `prepare(width:)`.
    private var laidOutWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "reasoning-body"

        // Placed by frame in `layoutSubviews`. In Auto Layout a text view is
        // asked for its baselines, which lays its words out again.
        textView.accessibilityIdentifier = "reasoning-text"
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Tells the view the width its parent will give it, so a parent that
    /// sizes it with Auto Layout gets the right height on the first pass.
    func prepare(width: CGFloat) {
        guard width != laidOutWidth else { return }
        laidOutWidth = width
        invalidateIntrinsicContentSize()
    }

    /// The height at `laidOutWidth`, measured as `height(for:width:)` does,
    /// for a parent that sizes this view with Auto Layout.
    override var intrinsicContentSize: CGSize {
        let textWidth = laidOutWidth - Self.horizontalInset * 2
        guard textWidth > 0, renderedText?.isEmpty == false else {
            return CGSize(width: UIView.noIntrinsicMetric, height: laidOutWidth > 0 ? 0 : UIView.noIntrinsicMetric)
        }
        return CGSize(width: UIView.noIntrinsicMetric,
                      height: ceil(Self.verticalInset * 2 + textView.intrinsicSize(at: textWidth).height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        textView.setLayoutFrame(bounds.insetBy(dx: Self.horizontalInset, dy: Self.verticalInset))
    }

    /// `retention` is `.transient` for thinking that is still streaming; see
    /// `AgentProseCache.Retention`.
    func render(text: String, retention: AgentProseCache.Retention = .retained) {
        guard renderedText != text else { return }
        renderedText = text
        textView.setMarkdown(
            retention == .transient ? LiveReplyReading.closingOpenMarks(in: text) : text,
            pointSize: Self.pointSize, lineSpacing: Self.lineSpacing,
            blockSpacing: Self.blockSpacing, foregroundColor: .secondaryLabel,
            retention: retention)
        invalidateIntrinsicContentSize()
    }

    func clearSelectionForReuse() {
        textView.clearSelectionForReuse()
    }

    static func height(
        for text: String, width: CGFloat,
        retention: AgentProseCache.Retention = .retained
    ) -> CGFloat {
        guard text.isEmpty == false, width > horizontalInset * 2 else { return 0 }
        let textHeight = AgentProseCache.size(
            markdown: retention == .transient ? LiveReplyReading.closingOpenMarks(in: text) : text,
            width: width - horizontalInset * 2,
            pointSize: pointSize, lineSpacing: lineSpacing,
            blockSpacing: blockSpacing, retention: retention).height
        return ceil(verticalInset * 2 + textHeight)
    }
}
