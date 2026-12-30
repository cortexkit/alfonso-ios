import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

// MARK: - Rows

/// A reusable cell constrained to the height already chosen by the exact layout.
///
/// Plain UIKit rather than a hosted SwiftUI hierarchy: the row view answers its
/// own exact height before insertion, so the cell never revises the geometry
/// and a width change re-measures by arithmetic instead of rebuilding one
/// hosting controller per loaded row.
@MainActor
final class TranscriptRowCell: UICollectionViewCell {
    private let row = TranscriptRowView()

    var sendMorphBubble: UserMessageBubbleView? { row.sendMorphBubble }
    var sendMorphAttachments: [UIView] { row.sendMorphAttachments }

    /// Hides the row while the send effect draws it. The content keeps its
    /// place in layout, so the row's geometry doesn't change under the effect.
    func setSendMorphHidden(_ hidden: Bool) {
        contentView.alpha = hidden ? 0 : 1
        contentView.accessibilityElementsHidden = hidden
    }
    var mentionSnapshot: MentionDisplaySnapshot {
        get { row.mentionSnapshot }
        set { row.mentionSnapshot = newValue }
    }
    var onToggleNotice: ((String?) -> Void)? {
        get { row.onToggleNotice }
        set { row.onToggleNotice = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        // A row is not a screen and owes the display's edges nothing. A hosted
        // controller used to inherit the safe area of wherever it happened to
        // sit, so the same message laid out differently near the bottom of the
        // display than in the middle — a row whose height depends on where it
        // has been scrolled to, which a height chosen before insertion cannot
        // know. A plain view filling the cell has no safe area to inherit.
        //
        // It fills the cell by its frame, not by constraints: a cell with none
        // joins the list, and a row takes a line, without Auto Layout's engine
        // adding them. Only a row that draws a stack still uses the engine.
        row.frame = contentView.bounds
        row.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func prepareForReuse() {
        super.prepareForReuse()
        setSendMorphHidden(false)
        setRetryOutcomeDisplaying(false)
        // A reused cell starts unslid; the collection slides it to where the
        // others stand as it comes on screen.
        row.setTimeReveal(0, now: Date())
    }

    func setRetryOutcomeDisplaying(_ displaying: Bool) {
        row.setRetryOutcomeDisplaying(displaying)
    }

    func render(
        entry: AlfonChatEntry,
        linkScope: ChatLinkScope? = nil,
        notices: SessionNoticesStore? = nil,
        toolDetails: ToolContextDetailsStore? = nil,
        allowsTextReuse: Bool = false,
        rich: RichReplyPrepared? = nil,
        toolRows: [Int: ToolRowPrepared] = [:],
        onRequestThumbnail: ((TranscriptAttachmentThumbnailReference) -> Void)? = nil,
        onSelectImage: ((TranscriptImageSource, UIView) -> Void)? = nil,
        onSelectTrouble: ((SentMessage, UIView) -> Void)? = nil,
        onSelectSystemPrompt: ((AgentTranscriptMessage) -> Void)? = nil,
        onSelectVoiceCall: ((AgentTranscriptMessage) -> Void)? = nil,
        onSelectTemplateCall: ((AgentToolCall) -> Void)? = nil,
        onSelectCall: @escaping (AgentToolCall) -> Void
    ) {
        row.alpha = entry.isStopped ? 0.45 : 1
        row.render(
            entry: entry,
            linkScope: linkScope,
            notices: notices,
            toolDetails: toolDetails,
            allowsTextReuse: allowsTextReuse,
            rich: rich,
            toolRows: toolRows,
            onRequestThumbnail: onRequestThumbnail,
            onSelectImage: onSelectImage,
            onSelectTrouble: onSelectTrouble,
            onSelectSystemPrompt: onSelectSystemPrompt,
            onSelectVoiceCall: onSelectVoiceCall,
            onSelectTemplateCall: onSelectTemplateCall,
            onSelectCall: onSelectCall)
    }

    func proseTextView(segment: Int, part: Int, width: CGFloat) -> SelectableMarkdownTextView? {
        row.proseTextView(segment: segment, part: part, width: width)
    }

    func applyAttachmentProgress(_ progress: [Int: AttachmentUploadProgress], for itemID: String) {
        row.applyAttachmentProgress(progress, for: itemID)
    }

    func visibleToolMessageIDs(in viewport: CGRect, relativeTo view: UIView) -> [String] {
        row.visibleToolMessageIDs(in: viewport, relativeTo: view)
    }

    func thumbnail(
        for identity: TranscriptImageSource.Identity,
        in window: UIWindow
    ) -> UIView? {
        row.thumbnail(for: identity, in: window)
    }

    /// See `TranscriptRowView.hiddenImageIdentity`.
    var hiddenImageIdentity: TranscriptImageSource.Identity? {
        get { row.hiddenImageIdentity }
        set { row.hiddenImageIdentity = newValue }
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        // Self-sizing would let a realised cell revise the geometry chosen before
        // insertion. Returning the supplied attributes makes the exact layout the
        // only owner of row positions.
        layoutAttributes
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Only a settled pass verifies: a reused cell lays out its rebuilt
        // content while the content view still has the previous entry's
        // size, and that passing state must never trip the wire. The check
        // compares the laid-out segment frames with the committed body
        // height, which agree whenever the content is the entry's own.
        guard contentView.bounds.size == bounds.size, bounds.width > 0 else { return }
        row.verifyRichHeightIfNeeded()
    }
}

/// What stands below the chat's last row: the cards to approve and what the
/// summarizer does. Its height is known before it's laid out.
@MainActor
final class TranscriptEndFooter: UICollectionReusableView {
    private var summarizer: SummarizerProgressView.Layout?
    private var summarizerView: SummarizerProgressView?
    private var approvals: ChatApprovalSectionView.Layout?
    private var approvalView: ChatApprovalSectionView?

    private var summarizerHeight: CGFloat { summarizer?.height ?? 0 }

    func renderApprovals(_ next: ChatApprovalSectionView.Layout?, open: ((ChatApproval) -> Void)?, openPlace: ((TroublePlace) -> Void)?) {
        guard next?.content != approvals?.content || next?.width != approvals?.width
                || next?.category != approvals?.category else { return }
        approvalView?.removeFromSuperview()
        approvals = next
        approvalView = next.map { ChatApprovalSectionView(layout: $0, open: open ?? { _ in }, openPlace: openPlace ?? { _ in }) }
        if let approvalView { addSubview(approvalView) }
        setNeedsLayout()
    }

    func renderSummarizer(_ next: SummarizerProgressView.Layout?) {
        guard next?.progress != summarizer?.progress || next?.width != summarizer?.width else { return }
        summarizer = next
        summarizerView?.removeFromSuperview()
        summarizerView = next.map(SummarizerProgressView.init(layout:))
        if let summarizerView { addSubview(summarizerView) }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        summarizerView?.frame.origin.y = bounds.height - summarizerHeight
        approvalView?.frame.origin.y = bounds.height - summarizerHeight - (approvals?.height ?? 0)
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        guard let fitted = layoutAttributes.copy() as? UICollectionViewLayoutAttributes else {
            return layoutAttributes
        }
        // The collection's reference size is already measured; layout only
        // consumes that promise, never asks a view to measure itself again.
        fitted.size.height = layoutAttributes.size.height
        return fitted
    }
}

extension TranscriptRowView: TranscriptTimeRevealing {}
extension TranscriptRowCell: TranscriptTimeRevealing {
    func setTimeReveal(_ offset: CGFloat, now: Date) {
        row.setTimeReveal(offset, now: now)
    }
}

/// The words of a reply that are there so far.
struct TranscriptInFlightDisplay: Equatable {
    var text: String
    /// The id of the row they grow in.
    var messageID: String = ""
    var richUi: RichReplyStamp? = nil
    /// Whether they stand in a bubble, as the chat's level draws replies.
    var bubbled = false
    /// The links to files and artifacts open already, as those of a note do.
    /// The ones of a reply open when all of it is there.
    var checksLinks = false

    /// Whether `other` is the same row with the same look.
    func looks(like other: Self) -> Bool {
        messageID == other.messageID && bubbled == other.bubbled && checksLinks == other.checksLinks
    }
}

/// The words of live thinking at a level that shows thinking whole, cut at
/// their line breaks into pieces that a label each draws.
///
/// The words grow at every reveal step. As one piece, each step would read the
/// Markdown of the whole passage, lay it out and paint it again, and each
/// version would enter the caches that hold finished text. Here a finished
/// line's piece stays the same object from step to step, so only the line
/// being written is read, measured and drawn again. The pieces' words and
/// heights add up to those of the stored row's one label.
///
/// It holds one passage, the last it was asked about: a chat writes one at a
/// time, and measures it before it draws it.
@MainActor
final class LiveThinkingWords {
    /// A line with words, after the empty lines above it.
    final class Piece {
        let words: NSAttributedString
        fileprivate var measured: (width: CGFloat, height: CGFloat)?

        fileprivate init(_ words: NSAttributedString) { self.words = words }
    }

    static let shared = LiveThinkingWords()

    private var text = ""
    private var font: UIFont?
    private var pieces: [Piece] = []
    /// The start of `text`, through a line break, whose words no later text
    /// can change, and its pieces.
    private var settled = ""
    private var settledPieces: [Piece] = []
    /// The empty lines at the end of `settled`, which start the next piece.
    private var settledBreaks = NSAttributedString()
    /// How many bytes after `settled` were found to hold an open mark.
    private var unsettledBytes = 0
    private var widest: (text: String, font: UIFont, width: CGFloat, points: CGFloat)?

    func pieces(of text: String, font: UIFont) -> [Piece] {
        if text == self.text, font == self.font { return pieces }
        // An image makes the parser's answer for the whole passage its plain
        // source, and a carriage return joins the line feed after it into one
        // break. Both are rare, so such a passage is read whole each time.
        let readsWhole = text.contains("![") || text.utf8.contains(13)
        if readsWhole || font != self.font || !text.utf8.starts(with: settled.utf8) {
            settled = ""
            settledPieces = []
            settledBreaks = NSAttributedString()
            unsettledBytes = 0
        }
        self.text = text
        self.font = font
        var rest = text.utf8.dropFirst(settled.utf8.count)
        if !readsWhole {
            var from = rest.index(rest.startIndex, offsetBy: min(unsettledBytes, rest.count))
            while let lineBreak = rest[from...].firstIndex(of: 10) {
                let next = rest.index(after: lineBreak)
                let lines = String(Substring(rest[..<lineBreak]))
                if Self.leavesNothingOpen(lines) {
                    let words = NSMutableAttributedString(attributedString: Self.drawn(lines, font: font))
                    words.append(Self.drawn("\n", font: font))
                    let cut = Self.cut(words, after: settledBreaks)
                    settledPieces += cut.pieces
                    settledBreaks = cut.breaks
                    settled += lines + "\n"
                    rest = rest[next...]
                    unsettledBytes = 0
                } else {
                    unsettledBytes = rest.distance(from: rest.startIndex, to: next)
                }
                from = next
            }
        }
        let cut = Self.cut(Self.drawn(String(Substring(rest)), font: font), after: settledBreaks)
        var tail = cut.pieces
        if cut.breaks.length > 0 { tail.append(Piece(cut.breaks)) }
        let previous = pieces
        pieces = settledPieces + tail
        // A line that reads as it did keeps its piece, and with it its height
        // and its label's drawing.
        for index in settledPieces.count..<pieces.count where index < previous.count {
            if previous[index].words.isEqual(to: pieces[index].words) { pieces[index] = previous[index] }
        }
        for index in settledPieces.indices where index < previous.count && previous[index] !== settledPieces[index] {
            guard previous[index].words.isEqual(to: settledPieces[index].words) else { continue }
            settledPieces[index] = previous[index]
            pieces[index] = previous[index]
        }
        return pieces
    }

    /// Each piece's height at `width`, measured as a stored line's words are
    /// (`ChatFoldLineView.height(for:width:size:)`).
    func heights(of text: String, font: UIFont, width: CGFloat) -> [CGFloat] {
        let pieces = pieces(of: text, font: font)
        var start = 0
        return pieces.map { piece in
            defer { start += piece.words.length + 1 }
            if let measured = piece.measured, measured.width == width { return measured.height }
            let height = ChatFoldLineView.wordsHeight(piece.words, width: width)
            piece.measured = (width, height)
            AgentProseCache.onMeasurement?(NSRange(location: start, length: piece.words.length),
                                           pieces.reduce(pieces.count - 1) { $0 + $1.words.length })
            return height
        }
    }

    /// `ChatFoldLineView.widestWord`, measuring only the words that came since
    /// the last question.
    func widestWord(in text: String, font: UIFont, over width: CGFloat) -> CGFloat {
        var known = (text: "", font: font, width: width, points: CGFloat(0))
        if let widest, widest.font == font, widest.width == width, text.utf8.starts(with: widest.text.utf8) {
            known = widest
        }
        var rest = text.utf8.dropFirst(known.text.utf8.count)
        // A word before the last line break has all its letters.
        if let lineBreak = rest.lastIndex(of: 10) {
            let next = rest.index(after: lineBreak)
            let lines = String(Substring(rest[..<next]))
            known.points = max(known.points, ChatFoldLineView.widestWord(in: lines, font: font, over: width))
            known.text += lines
            rest = rest[next...]
        }
        widest = known
        return max(known.points, ChatFoldLineView.widestWord(in: String(Substring(rest)), font: font, over: width))
    }

    private static func drawn(_ source: String, font: UIFont) -> NSAttributedString {
        MarkdownAttributedText.toolText(source, font: font, color: AgentPagePalette.UIColors.inkSoft)
    }

    /// Cuts words into one piece per line. Empty lines go in front of the line
    /// after them, `breaks` in front of the first; the ones no line follows
    /// come back.
    private static func cut(_ words: NSAttributedString, after breaks: NSAttributedString)
        -> (pieces: [Piece], breaks: NSAttributedString) {
        let string = words.string as NSString
        var pieces: [Piece] = []
        let held = NSMutableAttributedString(attributedString: breaks)
        var start = 0
        while start < string.length {
            var end = start
            while end < string.length,
                  string.character(at: end) != 10 || (end > 0 && string.character(at: end - 1) == 13) { end += 1 }
            if end == start {
                held.append(words.attributedSubstring(from: NSRange(location: start, length: 1)))
            } else {
                held.append(words.attributedSubstring(from: NSRange(location: start, length: end - start)))
                pieces.append(Piece(NSAttributedString(attributedString: held)))
                held.setAttributedString(NSAttributedString())
            }
            start = end + 1
        }
        return (pieces, held)
    }

    /// Whether these whole lines hold no mark that text after them could pair
    /// with: then they read the same whatever follows. A mark that could go
    /// either way counts as open, which costs a longer read and nothing else.
    private static func leavesNothingOpen(_ lines: String) -> Bool {
        guard !lines.isEmpty else { return true }
        // A backslash at the end of a line escapes the break after it.
        guard !lines.hasSuffix("\\"), let parsed = try? AttributedString(markdown: lines, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return false }
        var letters: [Character] = []
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            // Inside code or a tag a mark is only a character. A letter stands
            // for the whole run.
            if intent.contains(.code) || intent.contains(.inlineHTML) { letters.append("a") }
            else { letters += Array(parsed[run.range].characters) }
        }
        var brackets = 0
        for (index, letter) in letters.enumerated() {
            let before = index > 0 ? letters[index - 1] : " "
            let after = index + 1 < letters.count ? letters[index + 1] : " "
            let standsAlone = before.isWhitespace && after.isWhitespace
            switch letter {
            case "`": return false
            case "*", "~": if !standsAlone { return false }
            case "_":
                let insideWord = (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber)
                if !standsAlone, !insideWord { return false }
            case "<": if !after.isWhitespace, !after.isNumber, after != "=" { return false }
            case "[": brackets += 1
            case "]": brackets = max(0, brackets - 1)
            default: break
            }
        }
        return brackets == 0
    }
}

/// A reply whose words are still coming, drawn the way it will be drawn when
/// all of them are there.
///
/// The words go through the finished reply's renderer at the same size and
/// with the same insets, and the height comes from the same functions, so
/// nothing changes its size when the last word is there. A word more stays
/// cheap, because the prose keeps the views of the parts that didn't change
/// and the text that is still coming isn't put into the shared caches (see
/// `AgentTurnBodyView.render`).
@MainActor
final class TranscriptInFlightRowView: UIView {
    var onQuote: ((String) -> Void)? {
        didSet {
            proseBody.onQuote = onQuote
            richBody?.onQuote = onQuote
        }
    }
    /// Checks the words' file and artifact links, so they open. Nil leaves
    /// those links as plain words.
    var linkScope: ChatLinkScope? {
        didSet { proseBody.linkScope = linkScope }
    }
    /// Names the growing words for anything reading the screen, such as the tests.
    static let accessibilityIdentifier = "in-flight-reply"
    private static let horizontalPadding = TranscriptRowView.horizontalPadding

    private let proseBody = AgentTurnBodyView()
    private let bubble = UIView()
    private var richBody: RichReplyBodyView?
    private var renderedText = ""
    private var renderedRich: RichReplyPrepared?

    /// The last height that was asked for. Layout asks for it more than once
    /// for each new word, and measuring a long reply's code blocks and tables
    /// again would be the most expensive part of it.
    private static var lastHeight: (text: String, width: CGFloat, bubbled: Bool, height: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = Self.accessibilityIdentifier
        proseBody.isHidden = true
        bubble.isHidden = true
        bubble.backgroundColor = ChatReplyBubble.fill
        bubble.layer.cornerRadius = ChatReplyBubble.cornerRadius
        bubble.isUserInteractionEnabled = false
        addSubview(bubble)
        addSubview(proseBody)
        // The kept text of a live reply is built again in the new appearance.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (_: TranscriptInFlightRowView, _) in
            LiveReplyReading.forget()
            AgentProseCache.forgetLiveProse()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func proseTextView(segment: Int, part: Int, width: CGFloat) -> SelectableMarkdownTextView? {
        richBody?.proseTextView(segment: segment, part: part, width: width)
    }

    func render(_ display: TranscriptInFlightDisplay, rich: RichReplyPrepared? = nil, project: ProjectInformation? = nil) {
        let text = LiveReplyReading.linked(display.text, project: project)
        guard text != renderedText || rich?.revisionID != renderedRich?.revisionID
                || display.bubbled == bubble.isHidden else { return }
        bubble.isHidden = !display.bubbled || text.isEmpty
        renderedText = text
        renderedRich = rich
        if let rich {
            if richBody?.applyProse(rich) != true {
                let previous = richBody
                previous?.removeFromSuperview()
                let body = RichReplyBodyView(prepared: rich, width: rich.width - 2 * Self.horizontalPadding,
                                             reusing: previous, prepareProse: true)
                addSubview(body)
                body.onQuote = onQuote
                richBody = body
            }
        } else {
            richBody?.removeFromSuperview()
            richBody = nil
            proseBody.render(text: text, trailingRetention: .transient)
        }
        proseBody.isHidden = text.isEmpty || rich != nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isBubbled = !bubble.isHidden
        // The insets a finished row gives its content.
        let padding = Self.padding(isBubbled: isBubbled)
        var content = bounds.inset(by: UIEdgeInsets(
            top: padding, left: Self.horizontalPadding, bottom: padding, right: Self.horizontalPadding))
        if isBubbled {
            bubble.frame = CGRect(x: content.minX, y: content.minY,
                                  width: ChatReplyBubble.width(content.width), height: content.height)
            content = bubble.frame.inset(by: UIEdgeInsets(
                top: ChatReplyBubble.vertical, left: ChatReplyBubble.horizontal,
                bottom: ChatReplyBubble.vertical, right: ChatReplyBubble.horizontal))
        }
        proseBody.frame = content
        richBody?.frame = content
    }

    /// The room above and below the words: a reply without a bubble keeps a
    /// message's room (`TranscriptRowView.outerVerticalPadding(for:)`).
    private static func padding(isBubbled: Bool) -> CGFloat {
        isBubbled ? TranscriptRowView.verticalPadding : TranscriptRowView.messagePadding
    }

    /// The row's height, from the same insets as the finished row's
    /// (`TranscriptRowView.height(entry:width:)`).
    static func height(_ display: TranscriptInFlightDisplay, width: CGFloat, rich: RichReplyPrepared? = nil,
                       project: ProjectInformation? = nil) -> CGFloat {
        let text = LiveReplyReading.linked(display.text, project: project)
        guard !text.isEmpty, width > 0 else { return 0 }
        let room = (display.bubbled ? ChatReplyBubble.vertical * 2 : 0) + padding(isBubbled: display.bubbled) * 2
        if let rich { return ceil(rich.height + room) }
        if let last = lastHeight, last.width == width, last.bubbled == display.bubbled, last.text == text { return last.height }
        let contentWidth = max(width - horizontalPadding * 2, 1)
        let content = AgentTurnBodyView.height(
            for: text, width: display.bubbled ? ChatReplyBubble.textWidth(contentWidth) : contentWidth, trailingRetention: .transient)
        let height = content != ceil(content) ? AgentReplyPixelGrid.align(content + room) : ceil(content + room)
        lastHeight = (text, width, display.bubbled, height)
        return height
    }
}

/// The loading row has its own reuse pool. When a page lands, the collection
/// can reuse a cell while updating its visible layout; removing the spinner
/// from a message cell's stack then can leave that arrangement pointing at it.
@MainActor
final class TranscriptPagingIndicatorCell: UICollectionViewCell, TranscriptTimeRevealing {
    private let indicator = TranscriptPagingIndicatorView()
    private var isDisplaying = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        indicator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            indicator.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TranscriptRowView.verticalPadding),
            indicator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TranscriptRowView.verticalPadding),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func prepareForReuse() {
        super.prepareForReuse()
        setDisplaying(false)
        indicator.transform = .identity
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateAnimation() } }
    }

    func setDisplaying(_ displayed: Bool) {
        isDisplaying = displayed
        updateAnimation()
    }

    func updateAnimation() {
        let visible = isDisplaying && window != nil
            && sequence(first: self as UIView, next: { $0.superview }).allSatisfy { view in
                !view.isHidden && (view as? TranscriptCollectionView)?.pagingAnimationAllowed != false
            }
        indicator.setAnimating(visible)
    }

    func setTimeReveal(_ offset: CGFloat, now: Date) {
        indicator.transform = CGAffineTransform(translationX: -offset, y: 0)
    }
}

/// A fixed-height place for the history request already in flight.
@MainActor
final class TranscriptPagingIndicatorView: UIView {
    static let contentHeight: CGFloat = 24

    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-loading-older"
        accessibilityLabel = String(localized: .Projects.chatLoadingOlder)
        accessibilityTraits = .updatesFrequently
    }

    func setAnimating(_ animate: Bool) {
        guard spinner.isAnimating != animate else { return }
        if animate { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.contentHeight, height: Self.contentHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}
