import Observation
import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

/// One conversation entry as UIKit row content, composed of the row components:
/// the user bubble, the agent body, the tool chips, attachment previews, and an
/// explicit separator when two held runs do not meet.
///
/// The same type answers a row's height BEFORE insertion and draws it: the
/// height is a pure function of the entry and the width, built from the
/// components' own measurements, so the transcript can choose every row's
/// position ahead of time and forbid the cell to revise it.
@MainActor
final class TranscriptRowView: UIView {
    var mentionSnapshot = MentionDisplay.current {
        didSet {
            if oldValue != mentionSnapshot { renderedEntry = nil }
        }
    }
    var onToggleNotice: ((String?) -> Void)?
    static let horizontalPadding: CGFloat = 16
    /// The room above and below a row's content: cards, lines, bubbles of an
    /// Alfonso's reply and everything else that draws its own edge.
    static let verticalPadding: CGFloat = 6
    /// The room above and below a person's message, and above and below an
    /// Alfonso's words drawn without a bubble. Neighbouring rows' room adds
    /// up, so the chat leaves 18 pt where the person's turn meets the
    /// Alfonso's, and 12 pt between the Alfonso's own bubbles, cards and
    /// lines.
    static let messagePadding: CGFloat = 12
    static let stackSpacing: CGFloat = 4
    private static let userBubbleSpacing = verticalPadding * 2
    /// One image reads as the subject of its caption without taking over the row.
    static let singlePreviewMaxSide: CGFloat = 180
    /// Several images stay glanceable without becoming a column of previews.
    static let previewTileSide: CGFloat = 90
    static let previewSpacing: CGFloat = 6
    static let previewCornerRadius = UserMessageBubbleView.cornerRadius
    /// A named file or a caption under one: a caption line plus the pill's
    /// vertical padding.
    static let fileLineHeight: CGFloat =
        ceil(UIFont.systemFont(ofSize: 12).lineHeight) + 16
    /// The bare caption for a sent attachment without image bytes.
    static let bareLineHeight: CGFloat =
        ceil(UIFont.systemFont(ofSize: 11).lineHeight)

    /// The row's parts, top to bottom, for a row that isn't one part placed
    /// by frame (`directChild`). Made by the first such row the view draws:
    /// most rows are one part, and an unused stack added a view and four
    /// constraints to each of them.
    private var madeStack: UIStackView?
    private var stack: UIStackView { madeStack ?? makeStack() }
    /// The stack's parts, without making a stack the row hasn't needed.
    private var arrangedParts: [UIView] { madeStack?.arrangedSubviews ?? [] }
    private var stackTop: NSLayoutConstraint?
    private var stackBottom: NSLayoutConstraint?
    /// The room above and below the row's parts, stacked or placed by frame.
    private var contentPadding = TranscriptRowView.verticalPadding
    private var renderedEntry: AlfonChatEntry?
    private var renderedTextShape: TextShape?
    private var onSelectCall: ((AgentToolCall) -> Void)?
    private var onSelectTemplateCall: ((AgentToolCall) -> Void)?
    private var onRequestThumbnail: ((TranscriptAttachmentThumbnailReference) -> Void)?
    private var onSelectImage: ((TranscriptImageSource, UIView) -> Void)?
    private var onSelectTrouble: ((SentMessage, UIView) -> Void)?
    /// Opens the system prompt a folded row stands for (`SystemPromptRowView`).
    private var onSelectSystemPrompt: ((AgentTranscriptMessage) -> Void)?
    private var onSelectVoiceCall: ((AgentTranscriptMessage) -> Void)?
    /// The link checks of the row's conversation (`ChatLinkScope`), which
    /// confirm the files and artifacts an agent's reply links to before those
    /// links open; handed to the reply's body.
    private var linkScope: ChatLinkScope?
    private var notices: SessionNoticesStore?
    private var toolDetails: ToolContextDetailsStore?
    private var toolRows: [Int: ToolRowPrepared] = [:]
    private var mixedToolRows: ToolCallRowsView?
    private var builtWidth: CGFloat = 0
    private weak var runOutcomeNote: TranscriptRunOutcomeView?
    private var retryOutcomeDisplaying = false

    func setRetryOutcomeDisplaying(_ displaying: Bool) {
        retryOutcomeDisplaying = displaying
        runOutcomeNote?.setDisplaying(displaying)
    }
    /// The cache key of the rich model the row was last built from, so a
    /// reconfigured row rebuilds exactly when its preparation lands.
    /// The mark beside a message that hasn't got through. It sits outside the
    /// stack, so it never changes the row's measured height.
    private var troubleMark: SendProblemMarkButton?
    /// Live words in a chat drawn at a level, in a row of their own.
    private var growingWords: TranscriptInFlightRowView?
    /// The row's only part, placed by frame in `layoutSubviews` rather than in
    /// the stack: a fold line, a bubble, a reply or a thought (`TextShape`).
    /// Most rows are one such part, and in the stack each added the stack's
    /// constraints and its own to the layout of every row.
    private var directChild: UIView?
    /// The room above and below `directChild`.
    private var directChildPadding: CGFloat = 0
    /// The reply inside `directChild` when the child is the reply's bubble.
    private var directReplyBody: AgentTurnBodyView?
    /// The space between the mark and the message it marks.
    static let troubleMarkGap: CGFloat = 6

    /// The message's time, drawn past the row's trailing edge and brought
    /// into view when the reader drags the conversation left
    /// (`TranscriptTimeReveal`). It sits outside the stack, so it never
    /// changes the row's measured height. Made on the first slide that shows
    /// it (`madeTimeLabel`): most rows come and go without one, and making a
    /// label was a fair part of making a cell.
    private var timeLabel: UILabel?
    /// When the row's message was written or sent; nil for a row that is no
    /// message, such as a gap in the history.
    private var revealDate: Date?
    /// The day `timeLabel`'s words were written for, so a drag on a later
    /// day writes them again.
    private var timeLabelDay: Date?
    /// Rows shorter than this centre their time; taller ones, such as a long
    /// reply, set it level with the row's first line.
    static let timeCentringHeight: CGFloat = 64

    /// The width-sensitive pieces, held so a width change can re-state their
    /// sizes from the entry alone — never from what they were laid out as.
    private var bubbleWidthConstraints: [NSLayoutConstraint] = []
    private var bodyView: AgentTurnBodyView?
    private var bodyWidthConstraint: NSLayoutConstraint?
    private var replyBubbleStack: UIStackView?
    private var replyBubbleWidth: NSLayoutConstraint?
    private var wrapsReplyInBubble = false
    /// A prepared rich body and the constraint giving it the row's width,
    /// beside the Markdown body it replaces. Only one of the two is ever
    /// in the stack.
    private var richBodyView: RichReplyBodyView?
    private var richBodyWidthConstraint: NSLayoutConstraint?
    private var renderedRichKey: String?
    /// The rich content the tripwire last verified, so a settled layout
    /// checks each drawn model once.
    private var verifiedRichKey: String?
    private var reasoningWidthConstraint: NSLayoutConstraint?
    private var chipFlow: ToolChipFlowView?
    private var chipWidthConstraint: NSLayoutConstraint?
    private var previewGroups: [PreviewGroup] = []
    /// The sent message's bubble, for the send effect to land on.
    var sendMorphBubble: UserMessageBubbleView? {
        directChild as? UserMessageBubbleView
            ?? arrangedParts.lazy.compactMap { $0 as? UserMessageBubbleView }.first
    }
    /// The sent message's photos and file lines, for the send effect to bring
    /// in at their place.
    var sendMorphAttachments: [UIView] {
        previewGroups.map(\.row) + arrangedParts.filter { $0 is SentAttachmentFileLine }
    }
    private var attachmentProgressViews: [Int: (AttachmentUploadProgress?) -> Void] = [:]
    private var heldSendStatus: HeldSendStatusView?
    private var replyNote: TranscriptReplyNoteView?
    private var widthMeasuredSizes: [(NSLayoutConstraint, (CGFloat) -> CGFloat)] = []

    /// Source dimensions must not compete with the explicit display geometry
    /// when Auto Layout asks what the realised row needs.
    private final class PreviewImageView: UIImageView {
        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
    }

    private final class PreviewControl: UIControl {
        let imageView: PreviewImageView
        let source: TranscriptImageSource?
        var video: PreviewVideo?
        private var progressBadge: UIView?
        private var progressRing: AttachmentProgressRing?

        init(image: UIImage?, source: TranscriptImageSource?) {
            self.imageView = PreviewImageView(image: image)
            self.source = source
            super.init(frame: .zero)
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.isUserInteractionEnabled = false
            imageView.isAccessibilityElement = false
            addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        func applyProgress(_ progress: AttachmentUploadProgress?) {
            accessibilityValue = progress?.accessibilityValue
            if progress != nil, progressBadge == nil {
                let badge = UIView()
                badge.backgroundColor = AgentPagePalette.UIColors.paper.withAlphaComponent(0.82)
                badge.layer.cornerRadius = 11
                badge.isUserInteractionEnabled = false
                badge.translatesAutoresizingMaskIntoConstraints = false
                imageView.addSubview(badge)
                let ring = AttachmentProgressRing()
                ring.translatesAutoresizingMaskIntoConstraints = false
                badge.addSubview(ring)
                let edge = video == nil
                    ? badge.trailingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: -5)
                    : badge.leadingAnchor.constraint(equalTo: imageView.leadingAnchor, constant: 5)
                NSLayoutConstraint.activate([
                    edge,
                    badge.bottomAnchor.constraint(equalTo: imageView.bottomAnchor, constant: -5),
                    badge.widthAnchor.constraint(equalToConstant: 22),
                    badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
                    ring.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                    ring.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
                    ring.widthAnchor.constraint(equalToConstant: AttachmentProgressRing.side),
                    ring.heightAnchor.constraint(equalTo: ring.widthAnchor),
                ])
                progressBadge = badge
                progressRing = ring
            }
            guard let badge = progressBadge else { return }
            if let progress {
                badge.layer.removeAllAnimations()
                badge.alpha = 1
                progressRing?.setFraction(progress.fraction)
            } else if badge.alpha > 0 {
                UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState) { badge.alpha = 0 }
            }
        }
    }

    private final class PreviewGroup {
        /// The natural sizes the layout is computed from — an image's own size, or
        /// the size a not-yet-fetched picture has declared. Held rather than the
        /// images themselves because a placeholder has a size and no image, and
        /// the layout only ever needed the sizes.
        let sizes: [CGSize]
        let row: UIStackView
        let itemConstraints: [(width: NSLayoutConstraint, height: NSLayoutConstraint)]
        let widthConstraint: NSLayoutConstraint
        let heightConstraint: NSLayoutConstraint

        init(
            sizes: [CGSize], row: UIStackView,
            itemConstraints: [(width: NSLayoutConstraint, height: NSLayoutConstraint)],
            widthConstraint: NSLayoutConstraint, heightConstraint: NSLayoutConstraint
        ) {
            self.sizes = sizes
            self.row = row
            self.itemConstraints = itemConstraints
            self.widthConstraint = widthConstraint
            self.heightConstraint = heightConstraint
        }
    }

    struct PreviewLayout: Equatable {
        let itemSizes: [CGSize]
        let spacing: CGFloat

        var size: CGSize {
            CGSize(
                width: itemSizes.reduce(0) { $0 + $1.width }
                    + spacing * CGFloat(max(itemSizes.count - 1, 0)),
                height: itemSizes.map(\.height).max() ?? 0)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    private func madeTimeLabel() -> UILabel {
        if let timeLabel { return timeLabel }
        let label = UILabel()
        label.numberOfLines = 2
        label.textAlignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        // A pressed message's menu already reads its full date and time.
        label.isAccessibilityElement = false
        addSubview(label)
        timeLabel = label
        return label
    }

    private func makeStack() -> UIStackView {
        let made = UIStackView()
        made.axis = .vertical
        made.spacing = Self.stackSpacing
        made.translatesAutoresizingMaskIntoConstraints = false
        // Beneath everything else the row holds, as when every row had one.
        insertSubview(made, at: 0)
        let top = made.topAnchor.constraint(equalTo: topAnchor, constant: contentPadding)
        let bottom = made.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -contentPadding)
        NSLayoutConstraint.activate([
            top,
            bottom,
            made.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            made.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding),
        ])
        madeStack = made
        stackTop = top
        stackBottom = bottom
        return made
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Builds the row for an entry.
    ///
    /// Compared by INPUT: a cell handed the same entry again — the common case
    /// when a row is reconfigured or reused for the message it already shows —
    /// skips the rebuild entirely. A prepared rich model joins the compared
    /// input, so a row renders its rich body exactly when the preparation
    /// that height answered from lands.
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
        let entry = entry.referenceLinked(project: linkScope?.projectInformation)
        self.notices = notices
        let toolDetailsChanged = self.toolDetails !== toolDetails && (entry.hasToolChips || entry.hasFoldContextDetails)
        self.toolDetails = toolDetails
        self.onSelectCall = onSelectCall
        self.onSelectTemplateCall = onSelectTemplateCall
        self.onRequestThumbnail = onRequestThumbnail
        self.onSelectImage = onSelectImage
        self.onSelectTrouble = onSelectTrouble
        self.onSelectSystemPrompt = onSelectSystemPrompt
        self.onSelectVoiceCall = onSelectVoiceCall
        self.linkScope = linkScope
        bodyView?.linkScope = linkScope
        richBodyView?.linkScope = linkScope
        bodyView?.onQuote = linkScope?.quoteSelection
        richBodyView?.onQuote = linkScope?.quoteSelection
        for view in [directChild].compactMap({ $0 }) + arrangedParts {
            (view as? UserMessageBubbleView)?.onQuote = linkScope?.quoteSelection
            (view as? MarkedMessageRowView)?.onQuote = linkScope?.quoteSelection
            (view as? TranscriptNoticeRowView)?.onQuote = linkScope?.quoteSelection
            (view as? ReasoningBodyView)?.onQuote = linkScope?.quoteSelection
            (view as? ReasoningBodyView)?.onReport = linkScope?.reportWords
        }
        if !toolDetailsChanged, renderedEntry == entry, renderedRichKey == rich?.cacheKey {
            if self.toolRows == toolRows { return }
            if mixedToolRows?.updateSlots(toolRows) == true {
                self.toolRows = toolRows
                return
            }
        }
        if let previous = renderedEntry, updateAttachmentProgress(from: previous, to: entry) {
            renderedEntry = entry
            return
        }
        if case let .display(_, previous) = renderedEntry,
           case let .display(_, display) = entry,
           previous.looks(like: display), let rich, richBodyView?.applyProse(rich) == true {
            renderedEntry = entry
            renderedRichKey = rich.cacheKey
            return
        }
        let textShape = allowsTextReuse && rich == nil ? Self.textShape(of: entry) : nil
        // A revision of the same item must keep its existing render behavior.
        // Reusing text is only for a different item entering the cell.
        let mayReuseText = renderedEntry.map { $0.id != entry.id } == true
            && renderedEntry?.drawsReplyBubble == entry.drawsReplyBubble
            && !toolDetailsChanged && renderedTextShape == textShape
        renderedEntry = entry
        renderedRichKey = rich?.cacheKey
        renderedTextShape = textShape
        self.toolRows = toolRows
        MentionDisplay.$snapshot.withValue(mentionSnapshot) {
            if mayReuseText, let textShape, updateText(entry, shape: textShape) { return }
            rebuild(for: entry, rich: rich)
        }
    }

    enum TextShape: Hashable, CaseIterable {
        case bubble, prose, reasoning, reasoningAndProse
    }

    /// Keep the small text-only shapes in separate reuse pools. A row with
    /// attachments, cards, chips or a live body keeps its usual renderer.
    static func textShape(of entry: AlfonChatEntry) -> TextShape? {
        switch entry {
        case let .message(turn, part):
            guard turn.createdAtMs != nil, turn.richUi == nil, !part.text.isEmpty,
                  part.media.isEmpty, part.verifiedQuote == nil else { return nil }
            return .prose
        case let .turn(message):
            if message.handOff { return nil }
            guard !message.unreadable, message.unreadableParts == 0, !message.isSystemPrompt,
                  !message.hasSenderMark, !message.isHostOnly, message.hostNotes.isEmpty,
                  message.files.isEmpty, message.localFiles.isEmpty, message.localPreviews.isEmpty, message.localVideos.isEmpty,
                  message.blockSummaries.isEmpty, message.modelFallback == nil, message.replyError == nil else { return nil }
            if message.isOwnMessage {
                let content = message.userContent
                guard message.reasoning.isEmpty, message.changedBy.isEmpty, content.count == 1, case .words = content[0] else { return nil }
                return .bubble
            }
            guard message.role == "assistant", message.richUi == nil else { return nil }
            // An incomplete reply can age into an unfinished-reply note
            // under its body without changing its text.
            if case .incomplete = message.completion { return nil }
            if message.reasoning.isEmpty { return message.text.isEmpty ? nil : .prose }
            return message.text.isEmpty ? .reasoning : .reasoningAndProse
        default:
            return nil
        }
    }

    private func updateText(_ entry: AlfonChatEntry, shape: TextShape) -> Bool {
        let views = [directChild].compactMap { $0 } + arrangedParts
        switch (shape, entry) {
        case (.bubble, .turn(let message)):
            guard let bubble = views.first as? UserMessageBubbleView,
                  case let .words(words)? = message.userContent.first else { return false }
            bubble.clearSelectionForReuse()
            bubble.render(text: words, spoken: message.fromRecording)
        case (.prose, .message(_, let part)):
            let text = TextReferenceLinks.markdown(part.text, project: linkScope?.projectInformation, tableLinks: false)
            guard bodyView?.replaceStoredProse(inSameShape: text) == true else { return false }
        case (.prose, .turn(let message)):
            guard bodyView?.replaceStoredProse(inSameShape: message.text) == true else { return false }
        case (.reasoning, .turn(let message)), (.reasoningAndProse, .turn(let message)):
            guard let reasoning = views.first as? ReasoningBodyView else { return false }
            if shape == .reasoningAndProse, bodyView?.replaceStoredProse(inSameShape: message.text) != true { return false }
            reasoning.clearSelectionForReuse()
            reasoning.render(text: message.reasoningText)
        default:
            return false
        }
        if directChild != nil { invalidateIntrinsicContentSize() }
        resetTimeLabel(for: entry)
        return true
    }

    private func updateAttachmentProgress(from previous: AlfonChatEntry, to next: AlfonChatEntry) -> Bool {
        var before: SentMessage
        var after: SentMessage
        switch (previous, next) {
        case let (.sent(old), .sent(new)):
            (before, after) = (old, new)
            guard before.standing?.trouble == after.standing?.trouble else { return false }
        case let (.heldSend(old, oldStatus), .heldSend(new, newStatus)) where oldStatus == newStatus:
            (before, after) = (old, new)
        default: return false
        }
        let progress = after.standing?.progress ?? [:]
        before.standing = nil
        after.standing = nil
        guard before.id == after.id, before.text == after.text, before.sentAt == after.sentAt,
              before.fromRecording == after.fromRecording, before.attachments == after.attachments else { return false }
        applyAttachmentProgress(progress)
        return true
    }

    func applyAttachmentProgress(_ progress: [Int: AttachmentUploadProgress], for itemID: String) {
        guard renderedEntry?.id == itemID else { return }
        applyAttachmentProgress(progress)
    }

    private func applyAttachmentProgress(_ progress: [Int: AttachmentUploadProgress]) {
        for (index, apply) in attachmentProgressViews { apply(progress[index]) }
    }

    override func layoutSubviews() {
        // The width is the only input that can stale the row's width-sensitive
        // sizes. Restated from the entry at the new width — never read back
        // from whatever the children were laid out as. Restated before the
        // layout pass, so the pass lays the children out once, at this width,
        // rather than first at the one-point placeholder a rebuilt row starts
        // with.
        if bounds.width > 0, bounds.width != builtWidth {
            builtWidth = bounds.width
            MentionDisplay.$snapshot.withValue(mentionSnapshot) {
                applyWidths(for: bounds.width)
            }
            prepareDirectChild(rowWidth: bounds.width)
        }
        super.layoutSubviews()
        placeDirectChild()
        placeTimeLabel()
    }

    /// What the row draws, for anything that measures it with Auto Layout,
    /// when one part placed by frame draws it: that part's own height at its
    /// width, plus the row's padding. A row of stacked parts has none; its
    /// stack's constraints give its height.
    override var intrinsicContentSize: CGSize {
        let height: CGFloat? = switch directChild {
        case let bubble as UserMessageBubbleView: bubble.intrinsicContentSize.height
        case let reasoning as ReasoningBodyView: reasoning.intrinsicContentSize.height
        case let body as AgentTurnBodyView: body.intrinsicContentSize.height
        case .some where directReplyBody != nil:
            directReplyBody.map { $0.intrinsicContentSize.height + ChatReplyBubble.vertical * 2 }
        default: nil
        }
        guard let height, height >= 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        return CGSize(width: UIView.noIntrinsicMetric, height: height + directChildPadding * 2)
    }

    /// Gives the frame-placed part the width it will draw at before anything
    /// measures the row, and lets Auto Layout ask the row's height again.
    private func prepareDirectChild(rowWidth: CGFloat) {
        guard rowWidth > 0 else { return }
        let width = max(rowWidth - Self.horizontalPadding * 2, 1)
        switch directChild {
        case let bubble as UserMessageBubbleView: bubble.prepare(width: width)
        case let reasoning as ReasoningBodyView: reasoning.prepare(width: width)
        case let body as AgentTurnBodyView: body.prepare(width: width)
        case .some where directReplyBody != nil: directReplyBody?.prepare(width: ChatReplyBubble.textWidth(width))
        default: return
        }
        invalidateIntrinsicContentSize()
    }

    /// Fills the row's padded content box with `directChild`, as the stack
    /// filled it with the same view; a reply's bubble takes the bubble's
    /// width and holds the reply inside its margins.
    private func placeDirectChild() {
        guard let child = directChild else { return }
        let content = CGRect(
            x: Self.horizontalPadding, y: directChildPadding,
            width: max(bounds.width - Self.horizontalPadding * 2, 0),
            height: max(bounds.height - directChildPadding * 2, 0))
        guard let body = directReplyBody else {
            child.setLayoutFrame(content)
            return
        }
        // The edges on the screen's pixels, where Auto Layout put the bubble
        // when it was a stack view of the given width.
        let right = AgentReplyPixelGrid.align(
            content.minX + ChatReplyBubble.width(content.width), rounding: .toNearestOrAwayFromZero)
        let bubble = CGRect(x: content.minX, y: content.minY, width: right - content.minX, height: content.height)
        child.setLayoutFrame(bubble)
        body.setLayoutFrame(CGRect(origin: .zero, size: bubble.size).insetBy(
            dx: ChatReplyBubble.horizontal, dy: ChatReplyBubble.vertical))
    }

    /// Draws a row whose only part is one bubble, one reply or one thought as
    /// `directChild`. False for any other entry, which the stack draws.
    private func addDirectText(_ entry: AlfonChatEntry, shape: TextShape, padding: CGFloat) -> Bool {
        let child: UIView
        switch (shape, entry) {
        case (.bubble, .turn(let message)):
            guard case let .words(words)? = message.userContent.first else { return false }
            let bubble = ChatRowViewPool.bubble()
            bubble.onQuote = linkScope?.quoteSelection
            bubble.render(text: words, spoken: message.fromRecording)
            child = bubble
        case (.prose, .turn(let message)):
            child = directReply(text: message.text, inBubble: entry.drawsReplyBubble)
        case (.prose, .message(_, let part)):
            child = directReply(
                text: TextReferenceLinks.markdown(part.text, project: linkScope?.projectInformation, tableLinks: false),
                inBubble: entry.drawsReplyBubble)
        case (.reasoning, .turn(let message)):
            let reasoning = ReasoningBodyView()
            reasoning.onQuote = linkScope?.quoteSelection
            reasoning.onReport = linkScope?.reportWords
            reasoning.render(text: message.reasoningText)
            child = reasoning
        default:
            return false
        }
        addSubview(child)
        directChild = child
        directChildPadding = padding
        prepareDirectChild(rowWidth: bounds.width)
        return true
    }

    private func directReply(text: String, inBubble: Bool) -> UIView {
        let body = AgentTurnBodyView()
        body.linkScope = linkScope
        body.onQuote = linkScope?.quoteSelection
        body.render(text: text)
        bodyView = body
        guard inBubble else { return body }
        let bubble = UIView()
        bubble.accessibilityIdentifier = "transcript-reply-bubble"
        bubble.backgroundColor = ChatReplyBubble.fill
        bubble.layer.cornerRadius = ChatReplyBubble.cornerRadius
        bubble.addSubview(body)
        directReplyBody = body
        return bubble
    }

    /// Sets the time just past the row's trailing edge, where a slide of
    /// `TranscriptTimeReveal.width` brings it fully into view.
    private func placeTimeLabel() {
        guard revealDate != nil, let timeLabel, timeLabel.text != nil else { return }
        let width = TranscriptTimeReveal.width - TranscriptTimeReveal.gap * 2
        let height = ceil(timeLabel.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let y = bounds.height < Self.timeCentringHeight
            ? max(0, (bounds.height - height) / 2)
            : contentPadding
        timeLabel.frame = CGRect(
            x: bounds.width + TranscriptTimeReveal.gap, y: y, width: width, height: height)
    }

    /// Slides the row `offset` points to the left, bringing its time into
    /// view; zero puts it back. The time's words are written on the first
    /// slide, and again on a later day, when "today" has moved.
    func setTimeReveal(_ offset: CGFloat, now: Date) {
        if offset > 0, let revealDate {
            let writtenToday = timeLabelDay.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false
            let timeLabel = madeTimeLabel()
            if timeLabel.text == nil || !writtenToday {
                timeLabel.text = TranscriptTimeStamp.text(for: revealDate, now: now)
                timeLabelDay = now
                placeTimeLabel()
            }
        }
        transform = offset == 0 ? .identity : CGAffineTransform(translationX: -offset, y: 0)
    }

    /// Verifies the rich body's laid-out content against its committed
    /// height, once per drawn model. The laid-out segment frames come from
    /// the entry's own preparation, so a reuse pass — where the row still
    /// has the previous entry's size — verifies cleanly, while a body
    /// whose content genuinely disagrees with its committed height trips.
    func verifyRichHeightIfNeeded() {
        guard let body = richBodyView,
              let entry = renderedEntry,
              let key = renderedRichKey,
              key != verifiedRichKey
        else { return }
        verifiedRichKey = entry.id + "|" + key
        let laidOut = body.laidOutContentHeight
        let committed = body.committedBodyHeight
        if abs(laidOut - committed) > 0.5 {
            RichReplyTripwire.trip(
                "Rich reply laid out at \(laidOut)pt, committed \(committed)pt for \(entry.id)")
        }
    }

    /// When a row's message was written or sent: a stored turn's recorded
    /// time, a tool run's first turn's, a message this phone sent's send time.
    static func revealDate(for entry: AlfonChatEntry) -> Date? {
        func date(_ ms: Int64?) -> Date? {
            guard let ms, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        switch entry {
        case .sent(let message), .heldSend(let message, _): return message.sentAt
        case .turn(let message) where message.handOff: return nil
        case .turn(let message): return date(message.createdAtMs)
        case .message(let turn, _): return date(turn.createdAtMs)
        case .ask(let turn, _, _): return date(turn.createdAtMs)
        case .fold(let row): return date(row.time)
        case .loadingOlder, .olderMissing, .runOutcome, .modelNow, .display: return nil
        }
    }

    private func resetTimeLabel(for entry: AlfonChatEntry) {
        revealDate = Self.revealDate(for: entry)
        timeLabel?.text = nil
        timeLabelDay = nil
        timeLabel?.isHidden = revealDate == nil
    }

    private func rebuild(for entry: AlfonChatEntry, rich: RichReplyPrepared? = nil) {
        let padding = Self.outerVerticalPadding(for: entry)
        contentPadding = padding
        stackTop?.constant = padding
        stackBottom?.constant = -padding
        resetTimeLabel(for: entry)
        runOutcomeNote?.setDisplaying(false)
        runOutcomeNote = nil
        // A row that stays a fold line keeps its line and shows the new row
        // in it: a level change turns most rows into other lines at once.
        var keptLine: UIView?
        if case .fold(let row) = entry, row.style != .boxTop, row.style != .boxEnd, let line = directChild,
           ChatCallLineView.draws(row) ? line is ChatCallLineView
               : ChatArrivalLineView.draws(row) ? line is ChatArrivalLineView : line is ChatFoldLineView {
            keptLine = line
        }
        for arranged in arrangedParts {
            madeStack?.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
            ChatLineViewPool.recycle(arranged)
        }
        if let child = directChild, child !== keptLine {
            child.removeFromSuperview()
            ChatLineViewPool.recycle(child)
            directChild = nil
        }
        directReplyBody = nil
        bubbleWidthConstraints.removeAll()
        bodyView = nil
        bodyWidthConstraint = nil
        replyBubbleStack = nil
        replyBubbleWidth = nil
        wrapsReplyInBubble = entry.drawsReplyBubble
        richBodyView = nil
        richBodyWidthConstraint = nil
        reasoningWidthConstraint = nil
        chipFlow = nil
        mixedToolRows = nil
        chipWidthConstraint = nil
        previewGroups = []
        attachmentProgressViews.removeAll()
        widthMeasuredSizes = []
        heldSendStatus = nil
        replyNote = nil
        troubleMark?.removeFromSuperview()
        troubleMark = nil
        if case .display = entry {} else {
            growingWords?.removeFromSuperview()
            growingWords = nil
        }
        if rich == nil, let shape = Self.textShape(of: entry), addDirectText(entry, shape: shape, padding: padding) {
            builtWidth = 0
            setNeedsLayout()
            return
        }

        switch entry {
        case let .display(_, display):
            let live = growingWords ?? TranscriptInFlightRowView()
            if live.superview == nil {
                live.frame = bounds
                live.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(live)
                growingWords = live
            }
            live.onQuote = linkScope?.quoteSelection
            live.linkScope = display.checksLinks ? linkScope : nil
            live.render(display, rich: rich, project: linkScope?.projectInformation)
        case .fold(let row):
            let action = { [weak self] in
                guard let self else { return }
                if let opens = row.arrival?.opens { self.open(opens) }
                else if row.expanded != nil { self.onToggleNotice?(nil) }
                else if let notice = row.notice { self.linkScope?.openNoticePage?(notice) }
                else if let ask = row.askID, let open = self.linkScope?.openTranscriptAsk { open(ask) }
                else if let call = row.call { (self.onSelectTemplateCall ?? self.onSelectCall)?(call) }
            }
            // A box's top and end rows draw nothing: the box behind the rows
            // is the layout's (`TranscriptWorkBoxView`). They only hold its
            // room, so the row's own layout comes to the height it promised.
            if row.style == .boxTop || row.style == .boxEnd {
                stack.alignment = .fill
                let room = UIView()
                room.isAccessibilityElement = false
                room.translatesAutoresizingMaskIntoConstraints = false
                room.heightAnchor.constraint(equalToConstant: Self.verticalPadding + TranscriptWorkBoxView.cap).isActive = true
                stack.addArrangedSubview(room)
                break
            }
            directChildPadding = padding
            if let line = keptLine as? ChatCallLineView {
                line.configure(row, toolDetails: toolDetails, action: action)
            } else if let line = keptLine as? ChatArrivalLineView {
                line.configure(row, action: action)
            } else if let line = keptLine as? ChatFoldLineView {
                line.configure(row, toolDetails: toolDetails, action: action)
            } else {
                let view: UIView
                if ChatCallLineView.draws(row) {
                    if let spare = ChatLineViewPool.take(ChatCallLineView.self) {
                        spare.configure(row, toolDetails: toolDetails, action: action)
                        view = spare
                    } else {
                        view = ChatCallLineView(row, toolDetails: toolDetails, action: action)
                    }
                } else if ChatArrivalLineView.draws(row) {
                    view = ChatArrivalLineView(row, action: action)
                } else if let spare = ChatLineViewPool.take(ChatFoldLineView.self) {
                    spare.configure(row, toolDetails: toolDetails, action: action)
                    view = spare
                } else {
                    view = ChatFoldLineView(row, toolDetails: toolDetails, action: action)
                }
                // The line takes the row's measured height less its padding,
                // so its words aren't measured again while the cell is made.
                view.translatesAutoresizingMaskIntoConstraints = true
                addSubview(view)
                directChild = view
            }
        case let .heldSend(message, presentation):
            stack.alignment = .trailing
            addSent(message, showsTrouble: false)
            if let trouble = presentation.trouble, let last = stack.arrangedSubviews.last {
                addTroubleMark(trouble, for: message, beside: last)
            }
            let status = HeldSendStatusView(presentation: presentation) { [weak self] view in
                self?.onSelectTrouble?(message, view)
            }
            status.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(status)
            status.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            heldSendStatus = status
        case let .sent(message):
            stack.alignment = .trailing
            addSent(message)
        case let .turn(message) where message.handOff:
            if let call = message.endedCall {
                stack.alignment = .fill
                stack.addArrangedSubview(VoiceCallCard(call: call) { [weak self] in
                    self?.onSelectVoiceCall?(message)
                })
            } else if let text = message.callHandOffNote {
                stack.alignment = .fill
                let note = TranscriptHostNoteView(text: text, wrapsCallWords: true)
                addWidthMeasured(note) { [weak note] width in
                    let presentation = TranscriptHostNoteView.callPresentation(for: text, width: width)
                    note?.text = presentation.text
                    note?.accessibilityLabel = presentation.text
                    return presentation.height
                }
            }
        case let .turn(message) where message.unreadable:
            stack.alignment = .leading
            stack.addArrangedSubview(TranscriptUnreadableRowView())
        case let .turn(message) where message.isSystemPrompt:
            stack.alignment = .fill
            stack.addArrangedSubview(SystemPromptRowView(message: message) { [weak self] in
                self?.onSelectSystemPrompt?(message)
            })
        case let .turn(message):
            stack.alignment = message.isOwnMessage ? .trailing : .leading
            addTurn(message, rich: rich)
        case let .message(turn, part):
            stack.alignment = .leading
            addSpokenMessage(part, messageID: turn.messageID, entryID: entry.id, rich: rich)
        case let .ask(_, call, question):
            stack.alignment = .fill
            let card = TranscriptAskCard(question: question, open: linkScope?.openTranscriptAsk)
            let display = linkScope?.transcriptToolDisplay
            let engine = linkScope?.transcriptAskEngine
            card.observe({ [weak display, weak engine] in
                let record = display?.transcriptAskRecord(for: call)
                    ?? (call.isError || call.callKey == nil ? .notFiled : .checking)
                let directory = AgentCreatureDirectory.shared
                @MainActor func other(_ recipient: AskRecipient?, answeredBy: String? = nil) -> TranscriptAskRecipient? {
                    guard let recipient else { return nil }
                    let entry = directory.entry(agentID: recipient.agentID)
                    let name = recipient.name ?? entry?.name
                    let isRecipient = answeredBy == nil || answeredBy == recipient.agentID
                    return .init(id: recipient.agentID, name: name,
                                 answerer: isRecipient ? name : directory.entry(agentID: answeredBy)?.name, creature: entry?.creature)
                }
                // The record says whose question it was at first. Once it has
                // been read, the question itself says whose it is now.
                let recorded = display?.transcriptAskRecipient(for: call).map { AskRecipient(agentID: $0, name: nil) }
                guard case let .filed(id) = record, let engine else {
                    return (record, nil, false, other(recorded))
                }
                if let ask = engine.liveRecord(for: id) {
                    return (record, ask, engine.isOpen(ask), other(engine.recipient(of: id), answeredBy: engine.answererID(of: id)))
                }
                return (engine.closedTranscriptAsks.contains(id) ? .closed : record, nil, false, other(recorded))
            }, fetch: { [weak engine] id in
                await engine?.resolveTranscriptAsk(id)
            })
            addWidthMeasured(card) { TranscriptAskCard.height(for: question, width: $0) }
        case .loadingOlder:
            break // The collection draws this entry in its own cell.
        case .olderMissing(let sentence):
            stack.alignment = .fill
            let category = traitCollection.preferredContentSizeCategory
            addWidthMeasured(OlderMessagesMissingView(sentence, category: category)) {
                OlderMessagesMissingView.height(for: sentence, width: $0, category: category)
            }
        case .runOutcome(let outcome):
            stack.alignment = .fill
            let note = TranscriptRunOutcomeView(outcome: outcome, context: linkScope?.runOutcomeContext,
                sizeCategory: traitCollection.preferredContentSizeCategory)
            note.onOpenMessage = { [weak linkScope] message, title in
                linkScope?.openWaitingMessage?(message, title)
            }
            stack.addArrangedSubview(note)
            runOutcomeNote = note
            note.setDisplaying(retryOutcomeDisplaying)
        case .modelNow(_, let model):
            stack.alignment = .fill
            let line = TranscriptModelNowView(model: model, names: linkScope.map { ModelNamesStore.shared(client: $0.client) })
            addWidthMeasured(line) { TranscriptModelNowView.height(for: model, width: $0) }
        }
        if case let .turn(message) = entry, !message.handOff, !message.unreadable, message.unreadableParts > 0 {
            stack.addArrangedSubview(TranscriptUnreadablePartsView(count: message.unreadableParts))
        }
        if case let .turn(message) = entry, !message.handOff, !message.unreadable {
            for note in message.hostNotes {
                stack.addArrangedSubview(TranscriptHostNoteView(text: note))
            }
            if message.isHostOnly, message.hostNotes.isEmpty {
                revealDate = nil
                timeLabel?.isHidden = true
            }
        }
        builtWidth = 0
        setNeedsLayout()
    }

    private func addSent(_ message: SentMessage, showsTrouble: Bool = true) {
        // Drawn from locally kept thumbnails, because the transcript will
        // never return them: a page describes a message's text and tool activity
        // and drops its file parts, so a photo that landed perfectly comes
        // back as a message with nothing in it.
        let previews = message.attachments.enumerated().compactMap { index, attachment -> PreviewSlot? in
            if attachment.libraryVideo != nil {
                return Self.localVideoSlot(attachment, index: index)
            }
            guard let preview = Self.localPreview(attachment) else { return nil }
            let source = attachment.thumbnail.flatMap { bytes in
                TranscriptImageSource(
                    identity: .localSent(messageID: message.photos, attachmentIndex: index),
                    bytes: bytes)
            }
            return PreviewSlot(image: preview.image, size: preview.size, source: source, sentAttachmentIndex: index)
        }
        addPreviews(previews)

        // A descriptor without bytes remains a text row. Keeping that path
        // separate means adding bytes later changes only which representation
        // this input selects, not the shape of the surrounding message.
        for (index, attachment) in message.attachments.enumerated() where Self.localPreview(attachment) == nil {
            let line = addLocalFileLine(attachment)
            attachmentProgressViews[index] = { [weak line] in line?.apply($0) }
        }
        applyAttachmentProgress(message.standing?.progress ?? [:])

        // A message may carry only files, in which case an empty bubble is
        // worse than none: it reads as a message whose words failed to load.
        if !message.text.isEmpty {
            addBubble(text: message.text, spoken: message.fromRecording, selectable: false)
        }

        if showsTrouble, let trouble = message.standing?.trouble, let last = stack.arrangedSubviews.last {
            addTroubleMark(trouble, for: message, beside: last)
        }
    }

    @discardableResult
    private func addLocalFileLine(_ attachment: SentAttachment) -> SentAttachmentFileLine {
        let line = SentAttachmentFileLine(filename: attachment.filename, height: Self.bareLineHeight)
        line.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        return line
    }

    /// Puts the mark just left of the part of the message it marks, centred on
    /// it: the bubble's capsule when the message has words, else its pictures.
    /// A bubble always keeps room on its left, so the mark fits there; beside a
    /// row of pictures as wide as the row, it overlaps the first one rather
    /// than leaving the row.
    /// Opens what an arrival is: another Alfonso's message in its thread,
    /// a room at its post, a worker's delivery, a notice's page or an ask.
    private func open(_ opens: ChatArrival.Opens) {
        switch opens {
        case .peer(let message): linkScope?.openPeerThread?(message)
        case .room(let route): linkScope?.openWakeRoom?(route)
        case .workItem(let id): linkScope?.openWakeWorkItem?(id)
        case .notice(let source): linkScope?.openNoticePage?(source)
        case .ask(let id): linkScope?.openTranscriptAsk?(id)
        }
    }

    private func addTroubleMark(
        _ trouble: MessageTrouble, for message: SentMessage, beside part: UIView
    ) {
        let anchor = (part as? UserMessageBubbleView)?.capsule ?? part
        let mark = SendProblemMarkButton(trouble: trouble)
        mark.addAction(UIAction { [weak self, weak mark] _ in
            guard let mark else { return }
            self?.onSelectTrouble?(message, mark)
        }, for: .touchUpInside)
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        let side = SendProblemMarkButton.side
        let beside = mark.trailingAnchor.constraint(
            equalTo: anchor.leadingAnchor, constant: -Self.troubleMarkGap)
        beside.priority = .defaultHigh
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: side),
            mark.heightAnchor.constraint(equalToConstant: side),
            mark.centerYAnchor.constraint(equalTo: anchor.centerYAnchor),
            mark.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            beside,
        ])
        troubleMark = mark
    }

    private func addWidthMeasured(_ view: UIView, inReplyBubble: Bool = false, height: @escaping (CGFloat) -> CGFloat) {
        if inReplyBubble && wrapsReplyInBubble {
            let bubble = replyContentStack()
            view.translatesAutoresizingMaskIntoConstraints = false
            bubble.addArrangedSubview(view)
            let measure: (CGFloat) -> CGFloat = { height(ChatReplyBubble.textWidth($0)) }
            let constraint = view.heightAnchor.constraint(equalToConstant: measure(max(1, stack.bounds.width)))
            constraint.isActive = true
            widthMeasuredSizes.append((constraint, measure))
            return
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let constraint = view.heightAnchor.constraint(equalToConstant: height(max(1, stack.bounds.width)))
        constraint.isActive = true
        widthMeasuredSizes.append((constraint, height))
    }

    private func addSpokenMessage(_ part: TranscriptSpokenMessage, messageID: String?, entryID: String, rich: RichReplyPrepared?) {
        if let reply = part.verifiedQuote, let quote = reply.quote {
            addWidthMeasured(TranscriptSpokenQuoteView(reply: reply) { [weak self] messageID in
                self?.linkScope?.scrollToQuotedMessage?(messageID)
            }, inReplyBubble: true) { TranscriptSpokenQuoteView.height(for: quote, width: $0) }
        }
        if !part.text.isEmpty {
            if let rich { addRichBody(rich) }
            else { addAgentBody(text: TextReferenceLinks.markdown(part.text, project: linkScope?.projectInformation, tableLinks: false)) }
        }
        for (index, item) in part.media.enumerated() where item.height(at: 1) != nil {
            if let artifact = item.videoArtifact, let facts = item.video {
                addPreviews([PreviewSlot(image: Self.previewImage(from: item.thumbnail), size: facts.size, source: nil,
                                         cropsToFill: true, video: .spoken(artifact: artifact, item: item))])
            } else if item.kind == "image", let artifact = item.artifact {
                let picture = TranscriptSpokenPicture(artifact: artifact, item: item, computer: linkScope?.client.computerID,
                                                      session: linkScope?.transcriptSession, messageID: messageID)
                addWidthMeasured(TranscriptSpokenImageView(picture: picture, identity: .spokenMessage(entryID: entryID, mediaIndex: index),
                    title: item.title, client: linkScope?.client, pictures: linkScope?.spokenPictures) { [weak self] source, view in
                    self?.onSelectImage?(source, view)
                }) { item.height(at: $0) ?? 0 }
            } else if let diff = item.diff {
                let card = TranscriptChangeSetCard(diff: diff)
                card.addAction(UIAction { [weak self] _ in
                    if let artifact = item.artifact { self?.linkScope?.openSpokenDiff?(diff, artifact) }
                }, for: .primaryActionTriggered)
                addWidthMeasured(card) { _ in TranscriptChangeSetCard.height(for: diff) }
            } else if let chip = item.chip {
                var config = UIButton.Configuration.filled()
                config.title = chip.title
                config.image = UIImage(systemName: chip.icon)
                config.imagePadding = 8
                config.baseForegroundColor = AgentPagePalette.UIColors.ink
                config.baseBackgroundColor = .secondarySystemFill
                config.titleLineBreakMode = .byTruncatingTail
                if let diff = item.diff {
                    config.subtitle = diff.subtitle
                    config.subtitleLineBreakMode = .byTruncatingTail
                    config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                        var attributes = attributes
                        attributes.foregroundColor = AgentPagePalette.UIColors.inkSoft
                        return attributes
                    }
                }
                let button = UIButton(configuration: config)
                button.contentHorizontalAlignment = .leading
                button.accessibilityIdentifier = "transcript-message-\(item.kind)"
                if let diff = item.diff { button.accessibilityLabel = diff.spokenLabel }
                button.addAction(UIAction { [weak self, weak button] _ in
                    if let diff = item.diff, let artifact = item.artifact {
                        self?.linkScope?.openSpokenDiff?(diff, artifact)
                    } else if let url = item.webURL {
                        ChatLinks.shared.open(.web(url), words: item.chip?.title ?? "", source: button)
                    } else if let artifact = item.artifact, let scope = self?.linkScope {
                        Task { _ = await scope.confirmAndOpen(.artifact(id: artifact), from: button) }
                    }
                }, for: .primaryActionTriggered)
                addWidthMeasured(button) { item.height(at: $0) ?? 0 }
            }
        }
        for reference in part.videoThumbnailDemands(messageID: messageID) { onRequestThumbnail?(reference) }
        applyHiddenSpokenImages()
    }

    private func makeWakeNoticeCard(_ notice: WakeNotice, roomTitles: [String: String]) -> WakeNoticeCard {
        switch notice.content {
        case let .room(id, first, _):
            let route = RoomRoute(roomID: id, postSeq: first)
            let open = linkScope?.openWakeRoom.map { push in { push(route) } }
            return WakeNoticeCard(notice: notice, roomTitle: roomTitles[id], open: open)
        case let .workResult(id):
            let open = linkScope?.openWakeWorkItem.map { push in { push(id) } }
            return WakeNoticeCard(notice: notice, open: open)
        default:
            return WakeNoticeCard(notice: notice)
        }
    }

    private func addTurn(_ message: AgentTranscriptMessage, rich: RichReplyPrepared? = nil) {
        // Synthetic host-only turns draw their local notes, not an empty message.
        if message.isHostOnly { return }
        if let measurement = message.noticeMeasurement, let source = message.wakeResolution?.notice {
            let open = source.page.flatMap { _ in linkScope?.openNoticePage }.map { present in { present(source) } }
            let card = NoticeCardView(measurement: measurement, context: ToolComponentContext(client: linkScope?.client), open: open)
            addWidthMeasured(card) { _ in NoticeCardView.height(measurement) }
            return
        }
        let wakeCards = message.wakeCards
        for wakeCard in wakeCards {
            switch wakeCard {
            case let .peer(received):
                let card = ReceivedPeerMessageCard(message: received)
                card.addAction(UIAction { [weak self] _ in
                    self?.linkScope?.openPeerThread?(received)
                }, for: .touchUpInside)
                addWidthMeasured(card) { ReceivedPeerMessageCard.height(for: received, width: $0) }
            case let .askAnswer(answer):
                let card = WakeAskAnswerCard(answer: answer)
                card.addAction(UIAction { _ in ChatLinks.shared.openAsk?(answer.askID) }, for: .touchUpInside)
                addWidthMeasured(card) { _ in WakeAskAnswerCard.height }
            case let .notice(notice):
                let card = makeWakeNoticeCard(notice, roomTitles: message.wakeRoomTitles)
                addWidthMeasured(card) { _ in WakeNoticeCard.height }
            }
        }
        if !wakeCards.isEmpty, !message.keepsPlainWakeCard { return }
        if let notice = message.notice {
            let row = TranscriptNoticeRowView(mark: notice, text: message.text, expanded: message.noticeExpanded)
            row.onQuote = linkScope?.quoteSelection
            row.onToggle = { [weak self] in self?.onToggleNotice?(nil) }
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return
        }
        let previewSlots = Self.previewSlots(for: message)
        addPreviews(previewSlots)
        for video in Self.undescribedLocalVideos(in: message) { addLocalFileLine(video) }

        // A realised row requests only previews with a stable reference.
        // Measurement never reaches this path, so off-screen sizing remains pure.
        for reference in Self.thumbnailDemands(for: message) { onRequestThumbnail?(reference) }

        // A fetched thumbnail maps to one exact descriptor, so only descriptors
        // without a tile stay named. Before any fetch succeeds, locally retained
        // previews remain unkeyed; partial local coverage therefore keeps every
        // name rather than guessing which file a preview represents.
        if Self.showsDescriptions(for: message) {
            for file in Self.describedFiles(for: message) {
                stack.addArrangedSubview(filePill(
                    Self.fileLabel(for: file),
                    systemImage: Self.fileIcon(for: file),
                    accent: message.isOwnMessage))
            }
        }

        if !message.reasoning.isEmpty {
            addReasoning(text: message.reasoningText)
        }

        let userContent = message.isFromUser ? message.userContent : []
        if message.hasSenderMark {
            let card = MarkedMessageRowView(message: message)
            card.onQuote = linkScope?.quoteSelection
            card.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else if !userContent.isEmpty {
            addUserContent(userContent, message: message)
            if !message.changedBy.isEmpty {
                let modules = message.changedBy
                addWidthMeasured(ChangedByLineView(modules: modules)) { ChangedByLineView.height(modules, width: $0) }
            }
        } else if !message.isFromUser, !message.text.isEmpty {
            if let rich {
                // A prepared rich reply replaces the Markdown body with its
                // segments at their prepared boxes. The preparation was fed
                // these exact words, so the drawn row matches the measured one.
                addRichBody(rich)
            } else {
                addAgentBody(text: message.text)
            }
        } else if message.isFromUser, message.blockSummaries.isEmpty,
            message.files.isEmpty, message.localFiles.isEmpty, previewSlots.isEmpty, message.unreadableParts == 0,
            !message.hasOnlyHostParts {
            // A turn of the reader's own with no words, no tool activity, no
            // files described and no picture. Stored captionless turns can lack
            // descriptors, so this keeps those file-only messages visible.
            //
            // Named rather than skipped. Drawing only the timestamp leaves a
            // date floating against a blank row, and skipping the turn removes
            // a message the reader definitely sent — this says what is known,
            // which is that something was sent and its content is not readable
            // here. The condition matches the row's measurement exactly, so the
            // pill is never drawn in space the row did not reserve.
            stack.addArrangedSubview(filePill(
                String(localized: .Projects.chatSentFile), systemImage: "paperclip", accent: true))
        }

        // Tool activity, flowing across the line and wrapping. The render filter
        // clears these arrays when the reader hides tools, so rows and measurement
        // both receive the same selected content.
        //
        // Flowing rather than one per line because a summary is a tool
        // NAME ("bash", "read") — a few characters given a whole row each,
        // which turns a burst of activity into a screen of scrolling and
        // pushes the agent's actual words out of view.
        if !message.blockSummaries.isEmpty {
            if toolRows.isEmpty {
                addChips(names: message.blockSummaries, calls: message.toolCalls, messageID: message.messageID)
            } else {
                addMixedTools(names: message.blockSummaries, calls: message.toolCalls,
                              messageIDs: Array(repeating: message.messageID, count: message.blockSummaries.count))
            }
        }
        if message.role == "assistant", let fallback = message.modelFallback {
            let note = TranscriptModelFallbackView(fallback: fallback,
                names: linkScope.map { ModelNamesStore.shared(client: $0.client) })
            addWidthMeasured(note) { TranscriptModelFallbackView.height(for: fallback, width: $0) }
        }
        if let error = message.replyError {
            let sentence = error.reportingText()
            let caption = TranscriptReplyNoteView(text: sentence)
            replyNote = caption
            caption.accessibilityLabel = sentence
            let line: UIView
            if error.message.isEmpty {
                line = caption
            } else {
                let button = TranscriptReplyNoteButton(frame: .zero)
                button.isAccessibilityElement = true
                button.accessibilityLabel = sentence
                button.accessibilityTraits = .button
                button.accessibilityHint = String(localized: .Projects.chatProviderHint)
                button.accessibilityIdentifier = "transcript-reply-error"
                caption.isAccessibilityElement = false
                caption.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(caption)
                NSLayoutConstraint.activate([
                    caption.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                    caption.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                    caption.topAnchor.constraint(equalTo: button.topAnchor),
                    caption.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                ])
                button.addAction(UIAction { [weak self] _ in
                    self?.linkScope?.openReplyError?(error)
                }, for: .touchUpInside)
                line = button
            }
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else if message.isAbandoned() {
            let warning = TranscriptReplyNoteView(text: TranscriptReplyNoteView.unfinishedText)
            replyNote = warning
            stack.addArrangedSubview(warning)
            warning.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func addUserContent(_ content: [TranscriptUserContent], message: AgentTranscriptMessage) {
        var previousBubble: UserMessageBubbleView?
        for item in content {
            switch item {
            case let .words(words):
                let bubble = addBubble(text: words, spoken: message.fromRecording)
                if let previousBubble { stack.setCustomSpacing(Self.userBubbleSpacing, after: previousBubble) }
                previousBubble = bubble
            case let .notice(key, mark, text):
                let expanded = message.expandedFramedNoticeKeys.contains(key)
                let card = TranscriptNoticeRowView(mark: mark, text: text, expanded: expanded)
                card.onQuote = linkScope?.quoteSelection
                card.onToggle = { [weak self] in self?.onToggleNotice?(key) }
                addWidthMeasured(card) { TranscriptNoticeRowView.height(text: text, width: $0, expanded: expanded) }
                previousBubble = nil
            }
        }
    }

    @discardableResult
    private func addBubble(text: String, spoken: Bool = false, selectable: Bool = true) -> UserMessageBubbleView {
        let bubble = ChatRowViewPool.bubble()
        bubble.isTextSelectable = selectable
        bubble.onQuote = linkScope?.quoteSelection
        bubble.render(text: text, spoken: spoken)
        bubble.translatesAutoresizingMaskIntoConstraints = false
        let width = bubble.widthAnchor.constraint(equalToConstant: 1)
        bubbleWidthConstraints.append(width)
        stack.addArrangedSubview(bubble)
        NSLayoutConstraint.activate([width])
        return bubble
    }

    private func addReasoning(text: String, transient: Bool = false) {
        let reasoning = ReasoningBodyView()
        reasoning.onQuote = linkScope?.quoteSelection
        reasoning.onReport = linkScope?.reportWords
        reasoning.render(text: text, retention: transient ? .transient : .retained)
        reasoning.translatesAutoresizingMaskIntoConstraints = false
        let width = reasoning.widthAnchor.constraint(equalToConstant: 1)
        reasoningWidthConstraint = width
        stack.addArrangedSubview(reasoning)
        NSLayoutConstraint.activate([width])
    }

    private func addAgentBody(text: String, transient: Bool = false) {
        let body = AgentTurnBodyView()
        body.linkScope = linkScope
        body.onQuote = linkScope?.quoteSelection
        body.render(text: text, trailingRetention: transient ? .transient : .retained)
        body.translatesAutoresizingMaskIntoConstraints = false
        bodyView = body
        if wrapsReplyInBubble {
            replyContentStack().addArrangedSubview(body)
            return
        }
        let width = body.widthAnchor.constraint(equalToConstant: 1)
        bodyWidthConstraint = width
        stack.addArrangedSubview(body)
        NSLayoutConstraint.activate([width])
    }

    /// A prepared rich reply's body, at the width it was prepared for.
    /// The height is the preparation's own: the stack gives it the width,
    /// and its intrinsic size carries the committed height.
    private func addRichBody(_ rich: RichReplyPrepared) {
        let body = RichReplyBodyView(
            prepared: rich, width: rich.width - Self.horizontalPadding * 2)
        body.linkScope = linkScope
        body.onQuote = linkScope?.quoteSelection
        body.translatesAutoresizingMaskIntoConstraints = false
        richBodyView = body
        if wrapsReplyInBubble {
            replyContentStack().addArrangedSubview(body)
            return
        }
        let width = body.widthAnchor.constraint(equalToConstant: 1)
        richBodyWidthConstraint = width
        stack.addArrangedSubview(body)
        NSLayoutConstraint.activate([width])
    }

    private func replyContentStack() -> UIStackView {
        if let replyBubbleStack { return replyBubbleStack }
        let bubble = UIStackView()
        bubble.accessibilityIdentifier = "transcript-reply-bubble"
        bubble.axis = .vertical
        bubble.spacing = Self.stackSpacing
        bubble.isLayoutMarginsRelativeArrangement = true
        // The row's height counts exactly these margins. UIKit would otherwise
        // grow them by any safe area the row overlaps (a row passing under the
        // floating header), pushing the words down past the bubble's bottom.
        bubble.insetsLayoutMarginsFromSafeArea = false
        bubble.directionalLayoutMargins = .init(top: ChatReplyBubble.vertical, leading: ChatReplyBubble.horizontal,
            bottom: ChatReplyBubble.vertical, trailing: ChatReplyBubble.horizontal)
        bubble.backgroundColor = ChatReplyBubble.fill
        bubble.layer.cornerRadius = ChatReplyBubble.cornerRadius
        stack.addArrangedSubview(bubble)
        let width = bubble.widthAnchor.constraint(equalToConstant: ChatReplyBubble.width(stack.bounds.width))
        width.isActive = true
        replyBubbleStack = bubble
        replyBubbleWidth = width
        return bubble
    }

    func proseTextView(segment: Int, part: Int, width: CGFloat) -> SelectableMarkdownTextView? {
        richBodyView?.proseTextView(segment: segment, part: part, width: width)
    }

    func visibleToolMessageIDs(in viewport: CGRect, relativeTo view: UIView) -> [String] {
        ([directChild].compactMap { $0 } + arrangedParts).flatMap { subview -> [String] in
            if let line = subview as? ChatCallLineView, let id = line.contextMessageID,
               line.convert(line.bounds, to: view).intersects(viewport) {
                return [id]
            }
            if let line = subview as? ChatFoldLineView, let id = line.contextMessageID,
               line.convert(line.bounds, to: view).intersects(viewport) {
                return [id]
            }
            if let flow = subview as? ToolChipFlowView {
                return flow.visibleToolMessageIDs(in: viewport, relativeTo: view)
            }
            if let tools = subview as? ToolCallRowsView {
                return tools.visibleToolMessageIDs(in: viewport, relativeTo: view)
            }
            return []
        }
    }

    private func addMixedTools(names: [String], calls: [AgentToolCall], messageIDs: [String?]) {
        var context = ToolComponentContext(client: linkScope?.client)
        context.linkScope = linkScope
        context.workItemAction = { [weak scope = linkScope] id in
            scope?.openWakeWorkItem.map { open in { open(id) } }
        }
        let tools = ToolCallRowsView(names: names, calls: calls, rows: toolRows, context: context,
                                     notices: notices, toolDetails: toolDetails, messageIDs: messageIDs,
                                     onSelectTemplate: { [weak self] call in
                                         if let open = self?.onSelectTemplateCall { open(call) }
                                         else { self?.onSelectCall?(call) }
                                     }) { [weak self] call in
            self?.onSelectCall?(call)
        }
        mixedToolRows = tools
        addWidthMeasured(tools) { [weak tools] in tools?.height(for: $0) ?? 0 }
    }

    private func addChips(names: [String], calls: [AgentToolCall], messageID: String?) {
        let flow = ToolChipFlowView()
        flow.configure(names: names, calls: calls, notices: notices, toolDetails: toolDetails,
                       messageIDs: toolDetails == nil ? [] : Array(repeating: messageID, count: names.count)) { [weak self] call in
            self?.onSelectCall?(call)
        }
        flow.translatesAutoresizingMaskIntoConstraints = false
        let width = flow.widthAnchor.constraint(equalToConstant: 1)
        chipWidthConstraint = width
        chipFlow = flow
        stack.addArrangedSubview(flow)
        NSLayoutConstraint.activate([width])
    }

    private func applyWidths(for width: CGFloat) {
        let contentWidth = max(width - Self.horizontalPadding * 2, 1)
        runOutcomeNote?.reserveCountdownHeight(width: contentWidth)
        heldSendStatus?.setWidth(contentWidth)
        replyNote?.setWidth(contentWidth)
        for (constraint, height) in widthMeasuredSizes { constraint.constant = height(contentWidth) }
        // UserMessageBubbleView keeps its own leading gap and sizes the blue
        // capsule inside that space. Constraining the outer view to the capsule's
        // width would subtract the gap twice and wrap more lines than height(for:)
        // measured.
        for constraint in bubbleWidthConstraints {
            constraint.constant = contentWidth
            (constraint.firstItem as? UserMessageBubbleView)?.prepare(width: contentWidth)
        }
        replyBubbleWidth?.constant = ChatReplyBubble.width(contentWidth)
        bodyWidthConstraint?.constant = contentWidth
        if directChild == nil {
            bodyView?.prepare(width: replyBubbleStack == nil ? contentWidth : ChatReplyBubble.textWidth(contentWidth))
        }
        (reasoningWidthConstraint?.firstItem as? ReasoningBodyView)?.prepare(width: contentWidth)
        // A rich body keeps the frames it was prepared at: its boxes were
        // measured for that width, and restating them from a new width
        // would draw geometry no preparation promised. The width-change
        // re-preparation replaces the model, and the row rebuilds then.
        richBodyWidthConstraint?.constant = contentWidth
        reasoningWidthConstraint?.constant = contentWidth
        if let chipFlow, let chipWidthConstraint {
            chipWidthConstraint.constant = chipFlow.naturalWidth(for: contentWidth)
        }
        for group in previewGroups {
            guard let layout = Self.previewLayout(
                for: group.sizes, width: contentWidth)
            else { continue }
            group.row.spacing = layout.spacing
            group.widthConstraint.constant = layout.size.width
            group.heightConstraint.constant = layout.size.height
            for (constraints, size) in zip(group.itemConstraints, layout.itemSizes) {
                constraints.width.constant = size.width
                constraints.height.constant = size.height
            }
        }
        for arranged in arrangedParts {
            arranged.setNeedsLayout()
        }
    }

    private func addPreviews(_ slots: [TranscriptRowView.PreviewSlot]) {
        guard !slots.isEmpty else { return }

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .fill
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false

        var itemConstraints: [(width: NSLayoutConstraint, height: NSLayoutConstraint)] = []
        for (index, slot) in slots.enumerated() {
            let control = PreviewControl(image: slot.image, source: slot.source)
            control.video = slot.video
            let imageView = control.imageView
            imageView.contentMode = slots.count == 1 && !slot.cropsToFill ? .scaleAspectFit : .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = Self.previewCornerRadius
            if slot.image == nil {
                // Held space for a picture still being fetched. Filled rather
                // than outlined, because an empty outline at an image's exact
                // shape reads as a picture that failed; a quiet fill reads as one
                // on its way.
                imageView.backgroundColor = .secondarySystemFill
            }
            let identifier = slot.image == nil && slot.video == nil
                ? "message-attachment-placeholder"
                : "message-attachment-preview"
            imageView.accessibilityIdentifier = identifier
            control.isAccessibilityElement = true
            control.accessibilityIdentifier = identifier
            control.accessibilityLabel = Self.previewLabel(
                index: index, count: slots.count, loaded: slot.image != nil)
            if let video = slot.video {
                control.accessibilityLabel = video.accessibilityLabel
                control.accessibilityTraits = [.button]
                AttachmentMediaOverlays.addVideoChrome(duration: video.durationLabel, to: imageView)
            }
            control.isEnabled = slot.source != nil || slot.video?.canOpen == true
            control.accessibilityHint = control.isEnabled ? String(localized: .Projects.chatMediaHint) : nil
            if let attachmentIndex = slot.sentAttachmentIndex {
                attachmentProgressViews[attachmentIndex] = { [weak control] in control?.applyProgress($0) }
            }
            control.addTarget(self, action: #selector(previewTapped(_:)), for: .touchUpInside)
            control.translatesAutoresizingMaskIntoConstraints = false
            row.addArrangedSubview(control)

            let width = control.widthAnchor.constraint(equalToConstant: 1)
            let height = control.heightAnchor.constraint(equalToConstant: 1)
            NSLayoutConstraint.activate([width, height])
            itemConstraints.append((width, height))
        }

        let width = row.widthAnchor.constraint(equalToConstant: 1)
        let height = row.heightAnchor.constraint(equalToConstant: 1)
        NSLayoutConstraint.activate([width, height])
        previewGroups.append(PreviewGroup(
            sizes: slots.map(\.size), row: row, itemConstraints: itemConstraints,
            widthConstraint: width, heightConstraint: height))
        applyHiddenImage()
        stack.addArrangedSubview(row)
    }

    @objc private func previewTapped(_ sender: PreviewControl) {
        if let video = sender.video {
            switch video {
            case .local(let attachment): linkScope?.openSentVideo?(attachment)
            case .served(let file): linkScope?.openTranscriptVideo?(file, sender)
            case .spoken(let artifact, let item):
                let mime = item.mime.flatMap { $0.hasPrefix("video/") ? $0 : nil } ?? "video/*"
                linkScope?.openDocument?(.artifact(.init(id: artifact, title: item.videoName, kind: "file", mime: mime,
                                                        byteCount: item.byteCount, url: nil)), sender)
            }
            return
        }
        guard let source = sender.source else { return }
        onSelectImage?(source, sender)
    }

    /// The picture of the image `identity` in this row, or nil when the row
    /// doesn't show it in `window`. The zoom transition grows the viewer out
    /// of this view and collapses it back into it, and hides it meanwhile.
    func thumbnail(
        for identity: TranscriptImageSource.Identity,
        in window: UIWindow
    ) -> UIView? {
        if let image = arrangedParts.compactMap({ $0 as? TranscriptSpokenImageView }).first(where: {
            $0.identity == identity && $0.window === window
        }) { return image.pictureView }
        return sourceControl(for: identity, in: window)?.imageView
    }

    /// The image the full-screen viewer shows, whose thumbnail this row
    /// leaves undrawn (`TranscriptCollectionController.hiddenImageIdentity`).
    /// The whole control goes transparent rather than its picture, because
    /// the zoom transition hides and shows the picture itself and would undo
    /// our hiding when it finishes. `isHidden` isn't used either: the control
    /// is arranged in a stack view, which would close up the space it leaves.
    var hiddenImageIdentity: TranscriptImageSource.Identity? {
        didSet { applyHiddenImage() }
    }

    private func applyHiddenImage() {
        applyHiddenSpokenImages()
        for group in previewGroups {
            for case let control as PreviewControl in group.row.arrangedSubviews {
                let hidden = hiddenImageIdentity != nil
                    && control.source?.identity == hiddenImageIdentity
                control.alpha = hidden ? 0 : 1
            }
        }
    }

    private func applyHiddenSpokenImages() {
        for case let image as TranscriptSpokenImageView in arrangedParts {
            image.alpha = image.identity == hiddenImageIdentity ? 0 : 1
        }
    }

    private func sourceControl(
        for identity: TranscriptImageSource.Identity,
        in window: UIWindow
    ) -> PreviewControl? {
        let controls = previewGroups.flatMap { group in
            group.row.arrangedSubviews.compactMap { $0 as? PreviewControl }
        }
        return controls.first {
            $0.source?.identity == identity && $0.window === window
        }
    }

    /// What a reader using VoiceOver hears in place of the picture.
    ///
    /// A held place says so, because "image attachment" over an empty rectangle
    /// describes something the reader cannot yet reach.
    static func previewLabel(index: Int, count: Int, loaded: Bool) -> String {
        let subject = loaded ? String(localized: .Projects.chatImage) : String(localized: .Projects.chatImageLoading)
        guard count > 1 else { return subject }
        return loaded
            ? String(localized: .Projects.chatImageOf(number: index + 1, count: count))
            : String(localized: .Projects.chatImageOfLoading(number: index + 1, count: count))
    }

    /// A file's name in its pill: caption words, an icon, and the pill's
    /// padding, coloured for the side of the conversation it sits on.
    private func filePill(
        _ text: String, systemImage: String, accent: Bool
    ) -> UIView {
        let label = pillLabel(text, systemImage: systemImage)
        label.textColor = .secondaryLabel
        let background = accent
            ? AgentPagePalette.UIColors.bubble
            : UIColor.gray.withAlphaComponent(0.08)
        return wrapInPill(label, background: background)
    }

    private func pillLabel(_ text: String, systemImage: String) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12)
        label.numberOfLines = 1
        // Keep the icon and the words as separate attributed pieces rather
        // than one composite glyph, so a style that collapses or hides the
        // image still leaves the label readable beside it.
        let withIcon = NSMutableAttributedString()
        if let image = UIImage(
            systemName: systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12)) {
            let icon = NSTextAttachment()
            icon.image = image
            icon.bounds = CGRect(x: 0, y: -2, width: 12, height: 12)
            withIcon.append(NSAttributedString(attachment: icon))
            withIcon.append(NSAttributedString(string: " "))
        }
        withIcon.append(NSAttributedString(string: text))
        label.attributedText = withIcon
        // A long name is cut in the middle, as the desktop cuts it, so the
        // file's kind and size stay readable.
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }

    private func wrapInPill(_ label: UILabel, background: UIColor) -> UIView {
        let pill = UIView()
        pill.layer.cornerRadius = Self.previewCornerRadius
        pill.backgroundColor = background
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
            pill.heightAnchor.constraint(equalToConstant: Self.fileLineHeight),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -12),
        ])
        return pill
    }

    // MARK: Measurement

    static func outerVerticalPadding(for entry: AlfonChatEntry) -> CGFloat {
        switch entry {
        // Call lines carry their own top and bottom padding. Adding the
        // transcript's padding as well separates related calls. Rows in a
        // work box sit against each other; the box's top and end rows hold
        // its room.
        case .fold(let row):
            return row.style == .call || row.boxed || row.style == .boxTop || row.style == .boxEnd ? 0 : verticalPadding
        case .sent, .heldSend: return messagePadding
        case .turn(let message):
            return isWords(message, bubbled: entry.drawsReplyBubble) ? messagePadding : verticalPadding
        case .message:
            return entry.drawsReplyBubble || entry.replyTurn?.text.isEmpty != false ? verticalPadding : messagePadding
        default: return verticalPadding
        }
    }

    /// Whether a stored turn draws a message: the person's own, or an
    /// Alfonso's words without a bubble. A turn drawn as a card or a note,
    /// such as another agent's marked words, keeps a card's room instead.
    private static func isWords(_ message: AgentTranscriptMessage, bubbled: Bool) -> Bool {
        guard !message.unreadable, !message.isSystemPrompt, !message.isHostOnly, !message.hasSenderMark,
              !message.handOff, message.wakeCards.isEmpty || message.keepsPlainWakeCard
        else { return false }
        return message.isOwnMessage || (!message.isFromUser && !bubbled && !message.text.isEmpty)
    }

    /// The height the entry needs at the offered width, exact and side-effect
    /// free.
    ///
    /// Answered from the row components' own measurements with nothing on
    /// screen read or laid out, so the transcript can call it before insertion
    /// — which is when it chooses each row's height. The laid-out row renders
    /// at exactly this height, because it is built from the same components at
    /// the same width. A stamped turn prepared through the engine answers
    /// from its preparation when `store` is given; without one — and for
    /// every other turn — it answers from today's Markdown measurement, so
    /// existing callers keep their heights unchanged.
    static func height(
        entry: AlfonChatEntry, width: CGFloat, store: RichReplyStore? = nil,
        notices: SessionNoticesStore? = nil,
        project: ProjectInformation? = nil,
        runOutcomeContext: TranscriptRunOutcomeView.ReportingContext? = nil,
        showsToolDetails: Bool = false,
        toolRows: [Int: ToolRowPrepared] = [:],
        runOutcomeSize: UIContentSizeCategory = .large
    ) -> CGFloat {
        let entry = entry.referenceLinked(project: project)
        guard width > 0 else { return 0 }
        let contentWidth = max(width - horizontalPadding * 2, 1)
        let replyWidth = entry.drawsReplyBubble ? ChatReplyBubble.textWidth(contentWidth) : contentWidth
        let replyPadding = entry.drawsReplyBubble ? ChatReplyBubble.vertical * 2 : 0
        if case let .turn(message) = entry, message.endedCall != nil {
            return VoiceCallCard.height + verticalPadding * 2
        }
        if case let .turn(message) = entry, let text = message.callHandOffNote {
            return ceil(TranscriptHostNoteView.callPresentation(for: text, width: contentWidth).height + verticalPadding * 2)
        }
        if case .fold(let row) = entry, row.style == .boxTop || row.style == .boxEnd {
            // The chat's room outside the box, then the box's edge and room.
            return verticalPadding + TranscriptWorkBoxView.cap
        }
        var heights: [CGFloat] = []
        var hasFractionalMarkdownHeight = false
        switch entry {
        case .fold(let row) where ChatCallLineView.draws(row):
            heights.append(ChatCallLineView.height(for: row, width: contentWidth, size: runOutcomeSize))
        case .fold(let row) where ChatArrivalLineView.draws(row):
            heights.append(ChatArrivalLineView.height(for: row, width: contentWidth, size: runOutcomeSize))
        case .fold(let row):
            heights.append(ChatFoldLineView.height(for: row, width: contentWidth, size: runOutcomeSize))
        case let .message(_, part):
            if let quote = part.verifiedQuote?.quote {
                heights.append(TranscriptSpokenQuoteView.height(for: quote, width: replyWidth))
            }
            if let turn = entry.replyTurn?.referenceLinked(project: project), !turn.text.isEmpty {
                if let rich = richHeight(store: store, entry: entry, message: turn, rowWidth: width) {
                    heights.append(rich + replyPadding)
                } else {
                    let body = AgentTurnBodyView.height(for: turn.text, width: replyWidth)
                    hasFractionalMarkdownHeight = body != ceil(body)
                    heights.append(body + replyPadding)
                }
            }
            heights.append(contentsOf: part.media.compactMap { $0.height(at: contentWidth) })
        case let .heldSend(message, presentation):
            return height(entry: .sent(message), width: width, store: store)
                + stackSpacing + HeldSendStatusView.height(for: presentation, width: contentWidth)
        case let .display(_, display):
            return TranscriptInFlightRowView.height(display, width: width, rich: store?.preparedForRow(entry, width: width),
                                                    project: project)
        case let .turn(message) where message.unreadable:
            heights.append(TranscriptUnreadableRowView.contentHeight)
        case let .turn(message) where message.isSystemPrompt:
            heights.append(SystemPromptRowView.height)
        case let .sent(message):
            let images = message.attachments.compactMap { localPreview($0) }
            if let previewLayout = previewLayout(
                for: images.map(\.size), width: contentWidth) {
                heights.append(previewLayout.size.height)
            }
            for _ in images.count..<message.attachments.count {
                heights.append(bareLineHeight)
            }
            if !message.text.isEmpty {
                heights.append(UserMessageBubbleView.height(
                    for: message.text, width: contentWidth, spoken: message.fromRecording))
            }
        case let .turn(message):
            let previewSlots = previewSlots(for: message)
            if message.isHostOnly { break }
            if let measurement = message.noticeMeasurement, message.wakeResolution?.notice != nil {
                heights.append(NoticeCardView.height(measurement))
                break
            }
            let wakeCards = message.wakeCards
            heights += wakeCards.map { card in
                switch card {
                case let .peer(received): ReceivedPeerMessageCard.height(for: received, width: contentWidth)
                case .askAnswer: WakeAskAnswerCard.height
                case .notice: WakeNoticeCard.height
                }
            }
            if !wakeCards.isEmpty, !message.keepsPlainWakeCard { break }
            if message.notice != nil {
                heights.append(TranscriptNoticeRowView.height(
                    text: message.text, width: contentWidth, expanded: message.noticeExpanded))
                break
            }
            if let previewLayout = previewLayout(
                for: previewSlots.map(\.size), width: contentWidth) {
                heights.append(previewLayout.size.height)
            }
            for _ in undescribedLocalVideos(in: message) { heights.append(bareLineHeight) }
            for _ in describedFiles(for: message) {
                heights.append(fileLineHeight)
            }
            if !message.reasoning.isEmpty {
                heights.append(ReasoningBodyView.height(
                    for: message.reasoningText, width: contentWidth))
            }
            let userContent = message.isFromUser ? message.userContent : []
            if message.hasSenderMark {
                heights.append(MarkedMessageRowView.height(for: message.text, width: contentWidth))
            } else if !userContent.isEmpty {
                heights.append(userContentHeight(userContent, message: message, width: contentWidth))
                if !message.changedBy.isEmpty { heights.append(ChangedByLineView.height(message.changedBy, width: contentWidth)) }
            } else if !message.isFromUser, !message.text.isEmpty {
                // A prepared rich reply contributes its prepared height
                // instead of the Markdown body's. Prepared from these exact
                // words at this width, it is the height the row will draw
                // at; any interim width answers the last committed height
                // until the re-preparation lands. User turns never prepare.
                if let rich = richHeight(store: store, entry: entry, message: message, rowWidth: width) {
                    heights.append(rich + replyPadding)
                } else {
                    let body = AgentTurnBodyView.height(for: message.text, width: replyWidth)
                    hasFractionalMarkdownHeight = body != ceil(body)
                    heights.append(body + replyPadding)
                }
            } else if message.isFromUser, message.blockSummaries.isEmpty,
                message.files.isEmpty, message.localFiles.isEmpty, previewSlots.isEmpty, message.unreadableParts == 0,
                !message.hasOnlyHostParts {
                heights.append(fileLineHeight)
            }
            if !message.blockSummaries.isEmpty {
                heights.append(ToolCallRowsLayout.height(
                    names: message.blockSummaries, calls: message.toolCalls, rows: toolRows, width: contentWidth,
                    notices: notices, showsToolDetails: showsToolDetails))
            }
            if message.role == "assistant", let fallback = message.modelFallback {
                heights.append(TranscriptModelFallbackView.height(for: fallback, width: contentWidth))
            }
            if let error = message.replyError {
                heights.append(TranscriptReplyNoteView.height(
                    for: error.reportingText(), width: contentWidth))
            } else if message.isAbandoned() {
                heights.append(TranscriptReplyNoteView.height(
                    for: TranscriptReplyNoteView.unfinishedText, width: contentWidth))
            }
        case .loadingOlder:
            heights.append(TranscriptPagingIndicatorView.contentHeight)
        case .olderMissing(let sentence):
            heights.append(OlderMessagesMissingView.height(for: sentence, width: contentWidth, category: runOutcomeSize))
        case .ask(_, _, let question):
            heights.append(TranscriptAskCard.height(for: question, width: contentWidth))
        case .runOutcome(let outcome):
            heights.append(TranscriptRunOutcomeView.height(for: outcome, width: contentWidth,
                context: runOutcomeContext, sizeCategory: runOutcomeSize))
        case .modelNow(_, let model):
            heights.append(TranscriptModelNowView.height(for: model, width: contentWidth))
        }
        if case let .turn(message) = entry, !message.unreadable, message.unreadableParts > 0 {
            heights.append(TranscriptUnreadableRowView.contentHeight)
        }
        if case let .turn(message) = entry, !message.unreadable {
            heights.append(contentsOf: message.hostNotes.map { _ in TranscriptUnreadableRowView.contentHeight })
            if message.isHostOnly, heights.isEmpty { return 0 }
        }
        guard !heights.isEmpty else { return outerVerticalPadding(for: entry) * 2 }
        let content = heights.reduce(0, +)
            + stackSpacing * CGFloat(heights.count - 1)
        let height = content + outerVerticalPadding(for: entry) * 2
        // A segmented Markdown body already fits on the pixel grid. Rounding
        // the row again would give its stack extra space to stretch the prose.
        return hasFractionalMarkdownHeight ? AgentReplyPixelGrid.align(height) : ceil(height)
    }

    private static func userContentHeight(
        _ content: [TranscriptUserContent], message: AgentTranscriptMessage, width: CGFloat
    ) -> CGFloat {
        var height: CGFloat = 0
        var previousWasBubble = false
        for (index, item) in content.enumerated() {
            switch item {
            case let .words(words):
                if index > 0 { height += previousWasBubble ? userBubbleSpacing : stackSpacing }
                height += UserMessageBubbleView.height(for: words, width: width, spoken: message.fromRecording)
                previousWasBubble = true
            case let .notice(key, _, text):
                if index > 0 { height += stackSpacing }
                height += TranscriptNoticeRowView.height(text: text, width: width,
                    expanded: message.expandedFramedNoticeKeys.contains(key))
                previousWasBubble = false
            }
        }
        return height
    }

    /// The prepared height for an assistant turn: the preparation the row
    /// draws (`RichReplyStore.preparedForRow`), or the last committed one
    /// while a width change re-prepares. Nil when the turn stays Markdown.
    private static func richHeight(
        store: RichReplyStore?, entry: AlfonChatEntry,
        message: AgentTranscriptMessage, rowWidth: CGFloat
    ) -> CGFloat? {
        if let exact = store?.preparedForRow(entry, width: rowWidth) {
            return exact.height
        }
        if let stale = store?.stalePrepared(for: entry, message: message, width: rowWidth),
           stale.sourceText == message.text {
            return stale.height
        }
        return nil
    }

    static func previewImage(from data: Data?) -> UIImage? {
        guard let data else { return nil }
        return UIImage(data: data)
    }

    private static func localPreview(_ attachment: SentAttachment) -> (image: UIImage?, size: CGSize)? {
        let image = attachment.displayImage ?? previewImage(from: attachment.thumbnail)
        if let video = attachment.libraryVideo {
            guard attachment.libraryVideoAvailable else { return nil }
            return (image, image?.size ?? video.posterSize)
        }
        return image.map { ($0, $0.size) }
    }

    private static func localVideoSlot(_ attachment: SentAttachment, index: Int?) -> PreviewSlot? {
        localPreview(attachment).map {
            PreviewSlot(image: $0.image, size: $0.size, source: nil, cropsToFill: true,
                        video: .local(attachment), sentAttachmentIndex: index)
        }
    }

    enum PreviewVideo {
        case local(SentAttachment)
        case served(AgentMessageFile)
        case spoken(artifact: String, item: TranscriptSpokenMessage.Media)

        var durationLabel: String? {
            switch self {
            case .local(let attachment): attachment.libraryVideo?.durationLabel
            case .served(let file): file.video?.durationLabel
            case .spoken(_, let item): item.video?.durationLabel
            }
        }

        var accessibilityLabel: String {
            let name = switch self {
            case .local(let attachment): attachment.filename
            case .served(let file): file.displayName
            case .spoken(_, let item): item.videoName
            }
            return [String(localized: .Projects.docVideo), durationLabel, name].compactMap { $0 }.joined(separator: ", ")
        }

        var canOpen: Bool {
            switch self {
            case .local, .spoken: true
            case .served(let file): file.sha256 != nil
            }
        }
    }

    /// A place in the row for one picture, which may not have arrived yet.
    ///
    /// Carrying the size separately from the image is what lets a row hold a
    /// picture's place before holding its pixels: measurement reads the size, and
    /// the realised row draws the image if there is one and a placeholder if
    /// there is not. Both read the SAME size, so the row cannot change height at
    /// the moment the picture lands.
    struct PreviewSlot {
        let image: UIImage?
        let size: CGSize
        let source: TranscriptImageSource?
        var cropsToFill = false
        var video: PreviewVideo? = nil
        var sentAttachmentIndex: Int? = nil
    }

    /// Chooses one coherent source of images for a landed turn.
    ///
    /// Host thumbnails take precedence once any arrives because they map to exact
    /// descriptors. Before that, locally retained previews preserve the handover
    /// for a message sent from this phone.
    static func previewImages(for message: AgentTranscriptMessage) -> [UIImage] {
        previewSlots(for: message).compactMap(\.image)
    }

    static func thumbnailDemands(for message: AgentTranscriptMessage) -> [TranscriptAttachmentThumbnailReference] {
        message.files.indices.compactMap { index in
            let file = message.files[index]
            guard !file.mediaUnavailable, file.mime?.hasPrefix("image/") == true || file.isMediaImage || file.video != nil,
                  previewImage(from: file.thumbnail) == nil else { return nil }
            if file.video != nil, hasLocalVideo(for: file, in: message) { return nil }
            if file.isMediaImage, let own = ownMediaPreview(message, index: index), previewImage(from: own.bytes) != nil { return nil }
            return message.thumbnailReference(forFileAt: index)
        }
    }

    private static func ownMediaPreview(_ message: AgentTranscriptMessage, index: Int) -> (bytes: Data, key: SentPhotoKey)? {
        guard let position = message.localPhotoKeys.firstIndex(where: { $0.index == index }),
              message.localPreviews.indices.contains(position) else { return nil }
        return (message.localPreviews[position], message.localPhotoKeys[position])
    }

    private static func mediaPreviewSlots(for message: AgentTranscriptMessage) -> [PreviewSlot] {
        message.files.enumerated().compactMap { index, file -> PreviewSlot? in
            guard !file.mediaUnavailable, file.video == nil else { return nil }
            let own = ownMediaPreview(message, index: index)
            let bytes = file.thumbnail ?? own?.bytes
            let image = previewImage(from: bytes)
            guard file.isMediaImage || image != nil else { return nil }
            let key = file.localPhotoKey ?? own?.key
            let served = bytes.flatMap { TranscriptImageDelivery(bytes: $0, pixelSize: file.thumbnail != nil ? file.thumbnailPixelSize : nil) }
            let local = own.flatMap { TranscriptImageDelivery(bytes: $0.bytes) }
            // The viewer opens on the sharpest pixels already held. The tile
            // still uses its served thumbnail and keeps the same layout size.
            let opening = [served, local].compactMap { $0 }.max { $1.hasMorePixels(than: $0) }
            let source = opening.flatMap { opening in
                TranscriptImageSource(identity: message.thumbnailReference(forFileAt: index).map { .attachment($0) }
                    ?? .localTurn(messageID: MessageIdentity(message).stableKey, previewIndex: index), bytes: opening.bytes,
                    pixelSize: opening.pixelSize, keptPhotoKey: key)
            }
            let ownSize = key != nil ? image?.size : nil
            let size = file.mediaLayoutSize ?? ownSize ?? file.declaredPixelSize ?? CGSize(width: 1, height: 1)
            return PreviewSlot(image: image, size: size, source: source,
                               cropsToFill: file.mediaCropsToFill || (file.mediaLayoutSize == nil && ownSize == nil && file.declaredPixelSize == nil),
                               sentAttachmentIndex: key?.index)
        }
    }

    /// The previews shared by row measurement and drawing. A video uses the
    /// send-time poster geometry or the page facts, never the fetched still's size.
    static func previewSlots(for message: AgentTranscriptMessage) -> [PreviewSlot] {
        let images = imagePreviewSlots(for: message)
        let local = message.localVideos.enumerated().compactMap { offset, video in
            localVideoSlot(video, index: message.localVideoIndices.indices.contains(offset) ? message.localVideoIndices[offset] : nil)
        }
        let served = message.files.compactMap { file -> PreviewSlot? in
            guard let facts = file.video, !hasLocalVideo(for: file, in: message) else { return nil }
            return PreviewSlot(image: previewImage(from: file.thumbnail), size: facts.size, source: nil,
                               cropsToFill: true, video: .served(file))
        }
        // Keep outgoing attachments in their original order when combining the previews.
        let previews = images + local
        if !message.localVideoIndices.isEmpty {
            return previews.enumerated().sorted {
                ($0.element.sentAttachmentIndex ?? Int.max, $0.offset) < ($1.element.sentAttachmentIndex ?? Int.max, $1.offset)
            }.map(\.element) + served
        }
        return previews + served
    }

    private static func hasLocalVideo(for file: AgentMessageFile, in message: AgentTranscriptMessage) -> Bool {
        message.localVideos.contains { $0.libraryVideoAvailable && $0.filename == file.filename && $0.mime == file.mime }
    }

    private static func undescribedLocalVideos(in message: AgentTranscriptMessage) -> [SentAttachment] {
        message.localVideos.filter { video in
            localPreview(video) == nil && !message.files.contains {
                $0.video != nil && $0.filename == video.filename && $0.mime == video.mime
            }
        }
    }

    private static func imagePreviewSlots(for message: AgentTranscriptMessage) -> [PreviewSlot] {
        if message.files.contains(where: \.isMediaImage) { return mediaPreviewSlots(for: message) }
        let localIdentity = message.messageID
            ?? "ordinal:\(message.ordinal):\(message.createdAtMs ?? 0)"
        let fetched = message.files.enumerated().compactMap {
            index, file -> PreviewSlot? in
            guard file.video == nil, let bytes = file.thumbnail,
                  let image = previewImage(from: bytes)
            else { return nil }
            let previewIndex = message.files.prefix(index).filter { $0.mime?.hasPrefix("image/") == true }.count
            let localBytes = message.localPreviews.indices.contains(previewIndex)
                ? message.localPreviews[previewIndex] : nil
            let key = file.localPhotoKey ?? (message.localPhotoKeys.indices.contains(previewIndex) ? message.localPhotoKeys[previewIndex] : nil)
            let localDelivery = localBytes.flatMap {
                TranscriptImageDelivery(bytes: $0)
            }
            let initialDelivery = TranscriptImageDelivery(
                bytes: bytes, pixelSize: file.thumbnailPixelSize)
            let source: TranscriptImageSource?
            if let reference = message.thumbnailReference(forFileAt: index) {
                // A LANDED turn always sources the viewer from its attachment
                // reference, even when the sender's own preview is held — the
                // reference is what lets the viewer fetch the original from the
                // host. The send-time preview store deliberately retains only
                // render-sized thumbnails, so a phone-sent photo whose viewer
                // sourced from the local preview opened permanently soft: the
                // best pixels it could ever show were the ones made for a 180pt
                // row. The larger of the held preview and the served thumbnail
                // opens first so the reader is never behind the row's quality
                // while the original loads.
                let best = [initialDelivery, localDelivery]
                    .compactMap { $0 }
                    .max { $1.hasMorePixels(than: $0) }
                source = best.flatMap { opening in
                    TranscriptImageSource(
                        identity: .attachment(reference),
                        bytes: opening.bytes,
                        pixelSize: opening.pixelSize,
                        keptPhotoKey: key)
                }
            } else if localBytes != nil || file.localPhotoKey != nil {
                // Not yet landed with a fetchable reference: the sender's own
                // preview is the only picture that exists anywhere.
                source = TranscriptImageSource(
                    identity: .localTurn(
                        messageID: localIdentity, previewIndex: index),
                    bytes: bytes,
                    pixelSize: file.thumbnailPixelSize,
                    keptPhotoKey: key,
                    subsequentDeliveries: {
                        AsyncStream { continuation in
                            if let localDelivery, let initialDelivery,
                               localDelivery.hasMorePixels(than: initialDelivery) {
                                continuation.yield(localDelivery)
                            }
                            continuation.finish()
                        }
                    })
            } else {
                source = nil
            }
            return PreviewSlot(image: image, size: image.size, source: source, sentAttachmentIndex: key?.index)
        }
        if fetched.isEmpty == false {
            // A partly-served turn keeps its unserved descriptors named rather
            // than reserved: mixing a picture beside a placeholder of a different
            // shape reads as a broken layout, where a picture beside a named file
            // reads as one still arriving.
            return fetched
        }

        let imageFileIndices = message.files.indices.filter { message.files[$0].mime?.hasPrefix("image/") == true }
        let local = message.localPreviews.enumerated().compactMap {
            index, bytes -> PreviewSlot? in
            let key = message.localPhotoKeys.indices.contains(index) ? message.localPhotoKeys[index] : nil
            let fileIndex = imageFileIndices.indices.contains(index) ? imageFileIndices[index] : nil
            guard let image = previewImage(from: bytes),
                  let source = TranscriptImageSource(
                    identity: fileIndex.flatMap { message.thumbnailReference(forFileAt: $0) }.map { .attachment($0) }
                        ?? .localTurn(messageID: localIdentity, previewIndex: index),
                    bytes: bytes, keptPhotoKey: key)
            else { return nil }
            return PreviewSlot(image: image, size: image.size, source: source, sentAttachmentIndex: key?.index)
        }
        if local.isEmpty == false { return local }

        return message.files.compactMap { file in
            guard file.video == nil else { return nil }
            return file.declaredPixelSize.map {
                PreviewSlot(image: nil, size: $0, source: nil)
            }
        }
    }

    /// Descriptors that still need the text fallback, then the files this
    /// phone sent that the stored turn doesn't describe (`localFiles`).
    static func describedFiles(for message: AgentTranscriptMessage) -> [AgentMessageFile] {
        servedDescribedFiles(for: message) + message.localFiles
    }

    private static func servedDescribedFiles(for message: AgentTranscriptMessage) -> [AgentMessageFile] {
        var message = message
        message.files.removeAll { $0.video != nil }
        if !message.localVideos.isEmpty {
            message.files.removeAll { file in
                message.localVideos.contains { $0.filename == file.filename && $0.mime == file.mime }
            }
        }
        if message.files.contains(where: \.isMediaImage) {
            return message.files.filter { $0.mediaUnavailable || (!$0.isMediaImage && previewImage(from: $0.thumbnail) == nil) }
        }
        let fetchedCount = message.files.reduce(into: 0) { count, file in
            if previewImage(from: file.thumbnail) != nil { count += 1 }
        }
        if fetchedCount > 0 {
            return message.files.filter { previewImage(from: $0.thumbnail) == nil }
        }
        // A file whose place is already reserved is not named as well: the
        // placeholder is what tells the reader a picture is coming, and a name
        // beside it would describe the same file twice.
        if message.localPreviews.isEmpty == false {
            // Counted rather than decoded, as coverage has always been judged
            // here: a preview that cannot be decoded is still a preview the
            // sender kept, and treating it as missing would name files the
            // reader can see.
            guard message.localPreviews.count < message.files.count else { return [] }
        }
        return message.files.filter { $0.declaredPixelSize == nil }
    }

    /// The geometry shared by pre-insertion measurement and the realised row.
    ///
    /// A lone image keeps its aspect ratio at a bounded long edge. A group is
    /// one horizontal component made of square, centre-cropped tiles; shrinking
    /// all tiles together keeps even a larger group inside the offered width.
    static func previewLayout(for sizes: [CGSize], width: CGFloat) -> PreviewLayout? {
        guard width > 0, !sizes.isEmpty,
              sizes.allSatisfy({ $0.width > 0 && $0.height > 0 })
        else { return nil }

        if let size = sizes.first, sizes.count == 1 {
            let longest = max(size.width, size.height)
            var scale = singlePreviewMaxSide / longest
            if size.width * scale > width {
                scale = width / size.width
            }
            let preview = CGSize(
                width: min(width, ceil(size.width * scale)),
                height: ceil(size.height * scale))
            return PreviewLayout(itemSizes: [preview], spacing: 0)
        }

        let count = CGFloat(sizes.count)
        let gapCount = count - 1
        let spacing = min(
            previewSpacing,
            gapCount > 0 ? max((width - count) / gapCount, 0) : 0)
        let available = max(width - spacing * gapCount, 0)
        let side = floor(min(previewTileSide, available / count))
        return PreviewLayout(
            itemSizes: Array(
                repeating: CGSize(width: side, height: side), count: sizes.count),
            spacing: spacing)
    }

    /// Whether a turn's described files should be named beside it.
    ///
    /// Fetched thumbnails suppress only the descriptor they address. Locally
    /// retained previews have no descriptor identity, so they suppress names only
    /// when their count covers the complete file list.
    static func showsDescriptions(for message: AgentTranscriptMessage) -> Bool {
        describedFiles(for: message).isEmpty == false
    }

    /// What a described file reads as: its name, and its size when known.
    ///
    /// The size is worth stating because a descriptor is all the reader gets — it
    /// separates a screenshot from a video without either being shown. Omitted
    /// rather than guessed when the producer had no bytes to measure.
    static func fileLabel(for file: AgentMessageFile) -> String {
        if file.isStoredPart {
            let kind: String?
            switch file.mime {
            case let mime? where mime.hasPrefix("image/"): kind = String(localized: .Projects.filePhoto)
            case let mime? where mime.hasPrefix("video/"): kind = String(localized: .Projects.docVideo)
            case let mime? where mime.hasPrefix("audio/"): kind = String(localized: .Projects.fileAudio)
            case "application/pdf": kind = "PDF"
            case let mime?: kind = mime
            default: kind = nil
            }
            let name = file.filename.flatMap { $0.isEmpty ? nil : file.displayName }
            let size = file.byteCount.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            let fields = [name, kind, size].compactMap { $0 }
            return fields.isEmpty ? String(localized: .Projects.fileUnnamed) : fields.joined(separator: " · ")
        }
        guard let byteCount = file.byteCount, byteCount > 0 else { return file.displayName }
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        return "\(file.displayName) · \(size)"
    }

    /// A glyph for the kind of file, so a photo is recognisable at a glance.
    static func fileIcon(for file: AgentMessageFile) -> String {
        guard let mime = file.mime else { return "paperclip" }
        if mime.hasPrefix("image/") { return "photo" }
        if mime.hasPrefix("video/") { return "video" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime == "application/pdf" { return "doc.richtext" }
        return "paperclip"
    }

    /// The stamp shown when a reader presses a message.
    ///
    /// Full date and time rather than the relative wording used in a list: the
    /// reader is asking WHEN this happened, and "Tue 09:41" answers a different,
    /// vaguer question. Empty when the harness recorded no time, which reads as
    /// a menu with no header rather than a guessed date.
    static func menuStamp(for createdAtMs: Int64?, now: Date = Date(), locale: Locale = .current) -> String {
        guard let createdAtMs, createdAtMs > 0 else { return "" }
        let sent = Date(timeIntervalSince1970: Double(createdAtMs) / 1000)
        return SentenceValues(now: now, locale: locale).dayAndTime(sent, year: .never)
    }

    /// "Sent 09:41" for today, "Sent Fri 09:41" within the week, then a date.
    /// A bare clock time on a days-old message reads as recent, which is the
    /// misreading a timestamp exists to prevent.
    static func sentLabel(
        for date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let values = SentenceValues(now: now, locale: locale, calendar: calendar)
        let time = values.time(date)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: .Projects.chatSentAt(time: time))
        }
        let days = calendar.dateComponents([.day], from: date, to: now).day ?? 0
        if days < 7 {
            return String(localized: .Projects.chatSentAt(time: "\(values.weekday(date)) \(time)"))
        }
        return String(localized: .Projects.chatSentAt(time: "\(values.day(date, month: .abbreviated, year: .never)) \(time)"))
    }
}

@MainActor
enum ChatReplyBubble {
    static let horizontal: CGFloat = 16
    static let vertical: CGFloat = 8
    static let cornerRadius: CGFloat = 18

    /// A reply bubble's fill, also under a stretch's capsule and a card.
    static let fill = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return AgentPagePalette.UIColors.ink.resolvedColor(with: traits).withAlphaComponent(0.06)
        }
        return UIColor(red: 242 / 255, green: 239 / 255, blue: 231 / 255, alpha: 1)
    }

    // At 402 points wide the reply bubble occupies 316 points of
    // the 370-point transcript interior.
    static func width(_ content: CGFloat) -> CGFloat { max(1, content - min(54, content * 0.15)) }
    static func textWidth(_ content: CGFloat) -> CGFloat { max(1, width(content) - horizontal * 2) }
    static func preparationWidth(_ width: CGFloat) -> CGFloat {
        let margins = TranscriptRowView.horizontalPadding * 2
        return width > 0 ? textWidth(width - margins) + margins : 0
    }
}

/// Every fold line but a call and an arrival: a stretch's line, a piece of
/// thinking, an ask, words between calls and the working line. Calls are
/// `ChatCallLineView`'s, arrivals `ChatArrivalLineView`'s.
@MainActor
final class ChatFoldLineView: UIControl, ChatPooledLine {
    /// What a line is drawn on. A stretch line sits on a capsule with the
    /// reply bubble's fill, inset from the line's edges; thinking, asks and
    /// the rest sit on the chat itself, or on the box of the work they are
    /// part of.
    private enum Surface { case none, capsule }
    private static let surfaceInset: CGFloat = 4
    private static let surfaceRadius: CGFloat = 10
    /// A capsule is never shorter than one line of words with room around
    /// them; its words are centred in it.
    private static let capsuleHeight: CGFloat = 32

    private static func surface(for row: ChatFoldLine) -> Surface {
        row.style == .stretch ? .capsule : .none
    }

    /// The room above the words and below them.
    private static func verticalPadding(for row: ChatFoldLine) -> CGFloat {
        if row.style == .reasoning { return 6 }
        return surface(for: row) == .capsule ? 7 : plainPadding
    }

    private static let plainPadding: CGFloat = 5
    /// The working line's height, at rest too, as the desktop keeps it.
    static let workingLineHeight: CGFloat = 28
    /// Where the working line's spinner is centred.
    private static let spinnerCenterX: CGFloat = 16

    private var row: ChatFoldLine
    /// The working line's spinner and the light that sweeps its words, while
    /// this line is the working line.
    private var spinner: WorkingSpinner?
    private var glow: WorkingWordsGlow?

    /// Whether `row` is the line that says the Alfonso works, with its words:
    /// the same line at rest keeps only its room.
    private static func isWorking(_ row: ChatFoldLine) -> Bool { row.style == .now && !row.title.isEmpty }
    private var action: () -> Void
    private let fill = UIView()
    /// The title, then each detail, then the output, top to bottom.
    private var wordLabels: [UILabel] = []
    /// The title of thinking whose words still come, a label for each of its
    /// pieces (`LiveThinkingWords`). `wordLabels` is empty while these show.
    private var growingLabels: [(label: UILabel, piece: LiveThinkingWords.Piece)] = []
    /// The font a piece of thinking's title was drawn in. Its words carry
    /// their own fonts, bold ones too, so a new font redraws them rather
    /// than setting one font over all of them.
    private var thinkingFont: UIFont?
    private let icon = UIImageView()
    private let chevron = UIImageView()
    /// Made the first time a row has a separator, as the marks below are made
    /// the first time a row is dropped: each view a line holds costs its share
    /// when the line joins the window.
    private var rule: UIView?
    /// Across a piece of thinking Magic Context dropped, with what it took
    /// over them, as the desktop marks it. Magic Context's answer comes after
    /// the row is drawn, so the mark covers the words rather than taking room
    /// from them: the row keeps its height.
    private var stripes: UIView?
    private var dropped: UILabel?
    /// Counts the rows this line has shown, so an observation made for an
    /// earlier row stops when it fires.
    private var factsObservation = 0
    /// The size and text size the frames were last placed for.
    private var placedFor: (size: CGSize, textSize: UIContentSizeCategory)?

    private var isTappable: Bool { Self.isTappable(row) }

    /// The message whose Magic Context facts this line shows: a piece of
    /// thinking, where the level shows what Magic Context marks.
    var contextMessageID: String? { row.partKey == nil ? nil : row.facts?.messageID }

    init(_ row: ChatFoldLine, toolDetails: ToolContextDetailsStore? = nil, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in
            guard let self, self.isTappable else { return }
            self.action()
        }, for: .touchUpInside)
        fill.backgroundColor = ChatReplyBubble.fill
        fill.layer.cornerRadius = Self.surfaceRadius
        fill.layer.cornerCurve = .continuous
        fill.isUserInteractionEnabled = false
        addSubview(fill)
        for image in [icon, chevron] {
            image.contentMode = .scaleAspectFit
            addSubview(image)
        }
        configure(row, toolDetails: toolDetails, action: action)
    }

    required init?(coder: NSCoder) { nil }

    private func madeRule() -> UIView {
        if let rule { return rule }
        let view = UIView()
        view.backgroundColor = .separator
        view.isUserInteractionEnabled = false
        insertSubview(view, aboveSubview: chevron)
        rule = view
        placedFor = nil
        setNeedsLayout()
        return view
    }

    /// The stripes and the pill saying what Magic Context dropped, over the
    /// words.
    private func madeDropMarks() -> (stripes: UIView, dropped: UILabel) {
        if let stripes, let dropped { return (stripes, dropped) }
        let stripes = UIView()
        stripes.backgroundColor = ChatWorkMarks.stripes
        stripes.layer.cornerRadius = 6
        stripes.clipsToBounds = true
        let dropped = UILabel()
        dropped.font = Self.droppedFont(size: traitCollection.preferredContentSizeCategory)
        dropped.adjustsFontForContentSizeCategory = true
        dropped.numberOfLines = 2
        dropped.textColor = AgentPagePalette.UIColors.inkSoft
        dropped.backgroundColor = PaperPalette.sunken
        dropped.textAlignment = .center
        dropped.layer.cornerRadius = 4
        dropped.clipsToBounds = true
        for view in [stripes, dropped] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        (self.stripes, self.dropped) = (stripes, dropped)
        placedFor = nil
        setNeedsLayout()
        return (stripes, dropped)
    }

    /// Shows another row in this line. A chat row that stays a fold line keeps
    /// its view this way: a level change turns most rows into other lines at
    /// once, and setting their words costs far less than building new views.
    func park() {
        factsObservation &+= 1
        isHighlighted = false
    }

    func configure(_ row: ChatFoldLine, toolDetails: ToolContextDetailsStore? = nil, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        // An empty line only keeps its room.
        isAccessibilityElement = !row.title.isEmpty || !row.details.isEmpty
        accessibilityIdentifier = row.style == .stretch ? "chat-stretch-line" : "chat-fold-\(row.style.rawValue)"
        accessibilityTraits = isTappable ? .button : .staticText
        // A line with nothing to open leaves touches to the chat around it.
        isUserInteractionEnabled = isTappable
        if row.expanded == true { accessibilityTraits.insert(.selected) }
        fill.isHidden = Self.surface(for: row) == .none

        let labels = Self.isGrowing(row) ? []
            : Self.labels(for: row, size: traitCollection.preferredContentSizeCategory, width: nil)
        showGrowingWords()
        while wordLabels.count < labels.count {
            let label = UILabel()
            insertSubview(label, aboveSubview: fill)
            wordLabels.append(label)
        }
        while wordLabels.count > labels.count { wordLabels.removeLast().removeFromSuperview() }
        thinkingFont = nil
        for (index, (label, (text, font, secondary))) in zip(wordLabels, labels).enumerated() {
            if index == 0, Self.drawsMarkdown(row) {
                label.attributedText = Self.thinkingWords(text, font: font)
                thinkingFont = font
            } else {
                label.text = text
                label.font = font
            }
            label.textColor = secondary ? AgentPagePalette.UIColors.inkSoft : AgentPagePalette.UIColors.ink
            label.adjustsFontSizeToFitWidth = false
            label.minimumScaleFactor = 0
            if let lines = Self.lineLimit(for: row, label: index) {
                label.lineBreakMode = .byTruncatingTail
                label.numberOfLines = lines
            } else {
                label.lineBreakMode = .byWordWrapping
                label.numberOfLines = 0
            }
        }

        if let symbol = row.symbol {
            let look = Self.iconLook(for: row)
            icon.image = Self.symbolImage(symbol, look: look)
            icon.tintColor = look.ink
        } else {
            icon.image = nil
        }
        icon.isHidden = row.symbol == nil
        // A piece of thinking folds and unfolds where it is; it has no page
        // to open, so it has no chevron.
        let showsChevron = isTappable && row.style != .reasoning
        if showsChevron {
            let look = Self.chevronLook(for: row)
            chevron.image = Self.symbolImage(row.expanded == true ? "chevron.down" : "chevron.right", look: look)
            chevron.tintColor = look.ink
        } else {
            chevron.image = nil
        }
        chevron.isHidden = !showsChevron
        if row.separator { madeRule().isHidden = false } else { rule?.isHidden = true }
        if Self.isWorking(row) {
            if spinner == nil {
                let view = WorkingSpinner()
                addSubview(view)
                spinner = view
            }
            if glow == nil, let title = wordLabels.first { glow = WorkingWordsGlow(over: title) }
        } else {
            spinner?.removeFromSuperview()
            spinner = nil
            glow?.remove()
            glow = nil
        }
        placedFor = nil
        setNeedsLayout()
        factsObservation &+= 1
        if let toolDetails, contextMessageID != nil {
            observeFacts(toolDetails, token: factsObservation)
        } else {
            present(nil)
        }
    }

    private func observeFacts(_ store: ToolContextDetailsStore, token: Int) {
        guard let key = row.partKey, let messageID = contextMessageID else { return }
        let details = withObservationTracking {
            store.details(forPart: key, messageID: messageID)
        } onChange: { [weak self, weak store] in
            guard let self, let store else { return }
            Task { @MainActor in
                // A line given another row since then follows that row's facts.
                guard self.factsObservation == token else { return }
                self.observeFacts(store, token: token)
            }
        }
        present(details)
    }

    /// Marks a dropped piece of thinking: its words dimmed under grey stripes,
    /// and what it took, where the level shows it.
    private func present(_ details: ToolContextDetails?) {
        let isDropped = details?.isDropped == true
        if isDropped {
            let marks = madeDropMarks()
            marks.stripes.isHidden = false
            marks.dropped.isHidden = false
            // On two lines, as a call's facts are, to fit the column.
            marks.dropped.text = Self.droppedWords(details?.droppedSize, showsSize: row.facts?.showsTokens == true)
                .replacingOccurrences(of: " \u{b7} ", with: "\n")
        } else {
            stripes?.isHidden = true
            dropped?.isHidden = true
        }
        if row.style == .reasoning {
            for label in wordLabels {
                label.textColor = isDropped ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.inkSoft
            }
        }
        // A piece of thinking shows only its words; VoiceOver names it first,
        // and reads its words without their Markdown marks.
        let title = Self.isGrowing(row) ? growingLabels.map { $0.piece.words.string }.joined(separator: "\n")
            : Self.drawsMarkdown(row) ? Self.thinkingWords(row.title, font: Self.title(for: row).0).string : row.title
        let words = ([title] + row.details + [row.output ?? ""]).filter { !$0.isEmpty }.joined(separator: ", ")
        let mark = isDropped ? Self.droppedWords(details?.droppedSize, showsSize: row.facts?.showsTokens == true) : ""
        let label = row.style == .reasoning ? [String(localized: .Projects.chatThinking), mark, words]
            .filter { !$0.isEmpty }.joined(separator: ", ") : words
        if accessibilityLabel != label { accessibilityLabel = label }
        placedFor = nil
        setNeedsLayout()
    }

    /// \"dropped · 462 tok\", as the desktop says it; the size only where the
    /// level shows what results cost.
    static func droppedFont(size: UIContentSizeCategory) -> UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 11),
                                                          compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
    }

    static func droppedWords(_ size: ToolContextDetails.DroppedSize?, showsSize: Bool) -> String {
        switch showsSize ? size : nil {
        case .tokens(let tokens)?: String(localized: .Projects.chatRowDroppedTokens(count: ChatFold.thousands(UInt64(max(0, tokens)))))
        case .bytes(let bytes)?: String(localized: .Projects.chatRowDroppedSize(size: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        case nil: String(localized: .Projects.chatRowDropped)
        }
    }

    /// Places everything by frame, as `height(for:width:size:)` measures the
    /// line: the words in one column, each label at its own height with the
    /// line's spacing between them, and the symbols beside the title. Frames
    /// rather than constraints, because a level change lays out a screenful
    /// of new lines at once.
    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let size = traitCollection.preferredContentSizeCategory
        guard width > 0, placedFor?.size != bounds.size || placedFor?.textSize != size else { return }
        placedFor = (bounds.size, size)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let available = Self.textWidth(row, offered: width)
        let labels = Self.labels(for: row, size: size, width: available)
        for (index, (label, spec)) in zip(wordLabels, labels).enumerated() {
            if index == 0, Self.drawsMarkdown(row) {
                guard thinkingFont != spec.1 else { continue }
                let (ink, mode) = (label.textColor, label.lineBreakMode)
                label.attributedText = Self.thinkingWords(spec.0, font: spec.1)
                (label.textColor, label.lineBreakMode) = (ink, mode)
                thinkingFont = spec.1
            } else if label.font != spec.1 {
                label.font = spec.1
            }
        }

        var column: [(view: UIView, height: CGFloat)] = []
        for label in wordLabels {
            let fitted = label.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
            column.append((label, (fitted.height * scale).rounded(.up) / scale))
        }
        let spacing = Self.wordSpacing
        let contentHeight = column.reduce(CGFloat.zero) { $0 + $1.height } + CGFloat(max(0, column.count - 1)) * spacing
        let separator: CGFloat = row.separator ? 1 : 0
        // A capsule taller than its words centres them, as the working line
        // does; otherwise they start under the padding above them.
        let top = Self.surface(for: row) == .capsule || row.style == .now
            ? pixel((bounds.height + separator - contentHeight) / 2)
            : Self.verticalPadding(for: row) + separator
        let leading = Self.leadingInset(for: row)
        var y = top
        for (index, item) in column.enumerated() {
            if index > 0 { y += spacing }
            item.view.frame = CGRect(x: leading, y: y, width: available, height: item.height)
            y += item.height
        }
        if Self.isGrowing(row), let words = labels.first {
            showGrowingWords()
            var y = top
            let heights = LiveThinkingWords.shared.heights(of: words.0, font: words.1, width: available)
            for (shown, height) in zip(growingLabels, heights) {
                shown.label.frame = CGRect(x: leading, y: pixel(y), width: available,
                                           height: (height * scale).rounded(.up) / scale)
                y += height
            }
        }

        fill.frame = CGRect(x: Self.surfaceInset, y: separator, width: width - Self.surfaceInset * 2,
                            height: bounds.height - separator)
        // A symbol's square is its alignment rectangle, as constraints set
        // it: a symbol image has insets around its glyph, so the view's frame
        // is a little larger than the square it is drawn in.
        let titleFont = labels.first?.1 ?? .systemFont(ofSize: 13)
        if row.symbol != nil {
            let look = Self.iconLook(for: row)
            let center = top + Self.iconCenter(for: row, titleFont: titleFont)
            icon.frame = icon.frame(forAlignmentRect: CGRect(x: look.inset, y: center - look.side / 2,
                                                             width: look.side, height: look.side))
        }
        let chevronLook = Self.chevronLook(for: row)
        let chevronCenter = top + titleFont.lineHeight / 2
        chevron.frame = chevron.frame(forAlignmentRect: CGRect(
            x: width - chevronLook.inset - chevronLook.side, y: chevronCenter - chevronLook.side / 2,
            width: chevronLook.side, height: chevronLook.side))
        // Constraints put every edge on a pixel; so does this.
        for view in [icon, chevron] {
            let frame = view.frame
            let minX = pixel(frame.minX), minY = pixel(frame.minY)
            view.frame = CGRect(x: minX, y: minY, width: pixel(frame.maxX) - minX, height: pixel(frame.maxY) - minY)
        }
        rule?.frame = CGRect(x: leading, y: 0, width: width - leading, height: 1)
        stripes?.frame = CGRect(x: 4, y: 1, width: max(0, width - 8), height: max(0, bounds.height - 2))
        if let dropped, !dropped.isHidden {
            let font = Self.droppedFont(size: size)
            if dropped.font != font { dropped.font = font }
            let measured = dropped.intrinsicContentSize
            let pill = CGSize(width: ceil(measured.width) + 8, height: ceil(measured.height) + 2)
            // At the end of the first line, over the faded words.
            dropped.frame = CGRect(x: width - ChatCallLineView.inset - pill.width,
                                   y: max(2, min(top + (titleFont.lineHeight - pill.height) / 2, bounds.height - 2 - pill.height)),
                                   width: pill.width, height: pill.height)
        }
        if let spinner {
            let side = WorkingSpinner.side
            spinner.frame = CGRect(x: pixel(Self.spinnerCenterX - side / 2), y: pixel(bounds.midY - side / 2),
                                   width: side, height: side)
        }
        glow?.refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        glow?.refresh()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        glow?.refresh()
    }

    private struct SymbolKey: Hashable {
        let name: String
        let pointSize: CGFloat
        let weight: Int
    }

    /// Symbol images by name, size and weight. Looking a symbol up by name
    /// costs more than drawing the line around it, and a chat redraws many
    /// lines with the same few symbols each time its level changes.
    private static var symbolImages: [SymbolKey: UIImage] = [:]

    private static func symbolImage(_ name: String, look: SymbolLook) -> UIImage? {
        let key = SymbolKey(name: name, pointSize: look.pointSize, weight: look.weight.rawValue)
        if let image = symbolImages[key] { return image }
        let image = UIImage(systemName: name,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: look.pointSize, weight: look.weight))
        symbolImages[key] = image
        return image
    }

    /// A symbol's size, the side of the square it is drawn in, that square's
    /// distance from the line's leading edge (or trailing edge, for a
    /// chevron) and its ink.
    private struct SymbolLook {
        let pointSize: CGFloat
        let weight: UIImage.SymbolWeight
        let side: CGFloat
        let inset: CGFloat
        let ink: UIColor
    }

    private static func iconLook(for row: ChatFoldLine) -> SymbolLook {
        let soft = AgentPagePalette.UIColors.inkSoft
        // Thinking's symbol stands where a call's does, in the faintest ink.
        if row.style == .reasoning {
            return .init(pointSize: 13, weight: .regular, side: ChatCallLineView.symbolSide,
                         inset: ChatCallLineView.inset, ink: AgentPagePalette.UIColors.inkFaint)
        }
        switch surface(for: row) {
        case .capsule: return .init(pointSize: 11, weight: .medium, side: 14, inset: 12, ink: soft)
        case .none: return .init(pointSize: 13, weight: .regular, side: 16, inset: 7, ink: soft)
        }
    }

    private static func chevronLook(for row: ChatFoldLine) -> SymbolLook {
        let soft = AgentPagePalette.UIColors.inkSoft
        guard surface(for: row) == .capsule else {
            return .init(pointSize: 10, weight: .medium, side: 12, inset: 7, ink: soft)
        }
        // Inside the capsule, in ink while the stretch is open.
        return .init(pointSize: 12, weight: .medium, side: 14, inset: 17.5,
                     ink: row.expanded == true ? AgentPagePalette.UIColors.ink : soft)
    }

    /// How far below the top of the words a leading symbol's centre sits: at
    /// the first line's middle.
    private static func iconCenter(for row: ChatFoldLine, titleFont: UIFont) -> CGFloat {
        titleFont.lineHeight / 2
    }

    private struct ScaledFontKey: Hashable {
        let base: UIFont
        let size: UIContentSizeCategory
    }

    /// Fonts scaled to a text size, kept because a line measures and draws
    /// its words more than once and a chat draws many lines in the same few
    /// fonts.
    private static var scaledFonts: [ScaledFontKey: UIFont] = [:]

    private static func scaled(_ base: UIFont, at size: UIContentSizeCategory) -> UIFont {
        let key = ScaledFontKey(base: base, size: size)
        if let font = scaledFonts[key] { return font }
        let font = UIFontMetrics(forTextStyle: .caption1)
            .scaledFont(for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
        scaledFonts[key] = font
        return font
    }

    private struct ThinkingKey: Hashable {
        let text: String
        let font: UIFont
    }

    /// Thinking's words as drawn, by text and font. A chat measures and draws
    /// each piece more than once, and reading its Markdown costs more than
    /// looking it up.
    private static var thinkingDrawn: [ThinkingKey: NSAttributedString] = [:]

    /// Whether the title is a piece of thinking shown whole, which draws its
    /// Markdown. Kept short, its words are already plain lines without the
    /// marks (`ChatRowWords.plainLines`). The desktop draws a short and a
    /// whole piece the same way.
    private static func drawsMarkdown(_ row: ChatFoldLine) -> Bool {
        row.style == .reasoning && row.expanded != false
    }

    /// Whether the title is thinking shown whole whose words still come.
    private static func isGrowing(_ row: ChatFoldLine) -> Bool {
        row.growing && drawsMarkdown(row)
    }

    /// Gives each piece of growing thinking its label, touching only the
    /// labels whose piece changed. Any other line has none of these labels.
    private func showGrowingWords() {
        var pieces: [LiveThinkingWords.Piece] = []
        if Self.isGrowing(row) {
            // A word wider than the line shrinks the font, so the font is
            // known only with the width.
            let width = bounds.width > 0 ? Self.textWidth(row, offered: bounds.width) : nil
            let size = traitCollection.preferredContentSizeCategory
            if let words = Self.labels(for: row, size: size, width: width).first {
                pieces = LiveThinkingWords.shared.pieces(of: words.0, font: words.1)
            }
        }
        while growingLabels.count > pieces.count { growingLabels.removeLast().label.removeFromSuperview() }
        for (index, piece) in pieces.enumerated() {
            if index < growingLabels.count, growingLabels[index].piece === piece { continue }
            let label: UILabel
            if index < growingLabels.count {
                label = growingLabels[index].label
                growingLabels[index].piece = piece
            } else {
                label = UILabel()
                insertSubview(label, aboveSubview: growingLabels.last?.label ?? fill)
                growingLabels.append((label, piece))
            }
            label.attributedText = piece.words
            label.textColor = AgentPagePalette.UIColors.inkSoft
            label.lineBreakMode = .byWordWrapping
            label.numberOfLines = 0
        }
    }

    /// A piece of thinking's words with their Markdown drawn: models title
    /// their thinking `**like this**`, so the title reads bold, without the
    /// marks. The label sets the ink, over every word.
    static func thinkingWords(_ text: String, font: UIFont) -> NSAttributedString {
        let key = ThinkingKey(text: text, font: font)
        if let drawn = thinkingDrawn[key] { return drawn }
        let drawn = MarkdownAttributedText.toolText(text, font: font, color: AgentPagePalette.UIColors.inkSoft)
        if thinkingDrawn.count >= 512 { thinkingDrawn.removeAll(keepingCapacity: true) }
        thinkingDrawn[key] = drawn
        return drawn
    }

    private static func labels(for row: ChatFoldLine, size: UIContentSizeCategory, width: CGFloat?) -> [(String, UIFont, Bool)] {
        let (titleFont, softTitle) = title(for: row)
        // Details are notes under a title.
        let detailFont = UIFont.systemFont(ofSize: 12)
        func fit(_ text: String, _ base: UIFont, secondary: Bool, scales: Bool = true) -> (String, UIFont, Bool) {
            let font = scales ? scaled(base, at: size) : base
            // A search pattern can be one long word. The status label beside
            // the spinner cuts off the tail instead of shrinking to fit it.
            guard row.style != .now, let width else { return (text, font, secondary) }
            let widest = isGrowing(row) ? LiveThinkingWords.shared.widestWord(in: text, font: font, over: width)
                : widestWord(in: text, font: font, over: width)
            guard widest > width else { return (text, font, secondary) }
            return (text, font.withSize(max(1, (width - 1) / widest * font.pointSize)), secondary)
        }
        // Commentary keeps the type of the answers, whose size doesn't follow
        // the text size.
        return [fit(row.title, titleFont, secondary: softTitle, scales: row.style != .commentary)]
            + (row.details + [row.output ?? ""]).filter { !$0.isEmpty }.map { fit($0, detailFont, secondary: true) }
    }

    /// The width of the widest word that may be wider than `width`, or zero.
    static func widestWord(in text: String, font: UIFont, over width: CGFloat) -> CGFloat {
        text.split(whereSeparator: \.isWhitespace).lazy.filter {
            // Short words fit even if every character takes two ems.
            CGFloat($0.utf16.count) * font.pointSize * 2 > width
        }.map {
            (String($0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
    }

    /// The title's font before text-size scaling, and whether it is in the
    /// soft ink. An open stretch's line is in ink and a shut one is soft; a
    /// piece of thinking and an ask's question are soft.
    private static func title(for row: ChatFoldLine) -> (UIFont, soft: Bool) {
        if row.monospaced { return (.monospacedSystemFont(ofSize: 14, weight: .medium), false) }
        switch row.style {
        case .stretch:
            return row.expanded == true ? (.systemFont(ofSize: 13, weight: .medium), false) : (.systemFont(ofSize: 13), true)
        case .reasoning: return (.systemFont(ofSize: 13), true)
        case .ask: return (.systemFont(ofSize: 14), true)
        case .now: return (.systemFont(ofSize: 13, weight: .medium), false)
        // The Alfonso's own words, in the type and the ink of its answers.
        case .commentary: return (.systemFont(ofSize: AgentTurnBodyView.defaultProsePointSize), false)
        default: return (.systemFont(ofSize: 13), false)
        }
    }

    /// How many lines a label may take, when it is limited (`titleLines` for
    /// the title, `detailLines` for every label under it).
    private static func lineLimit(for row: ChatFoldLine, label index: Int) -> Int? {
        let limit = index == 0 ? row.titleLines : row.detailLines
        return limit > 0 ? limit : nil
    }

    private static func isTappable(_ row: ChatFoldLine) -> Bool {
        row.expanded != nil || row.call != nil || row.notice != nil
    }

    private static func trailingInset(for row: ChatFoldLine) -> CGFloat {
        // Thinking has no chevron, and its words take the row's whole width,
        // as on the desktop: the mark a dropped one carries goes over their
        // end. In a box, a row keeps the box's room.
        if row.style == .reasoning || row.boxed { return ChatCallLineView.inset }
        switch surface(for: row) {
        // Clear of the chevron inside the capsule.
        case .capsule: return isTappable(row) ? 36 : 16
        case .none: return isTappable(row) ? 26 : 8
        }
    }

    private static let wordSpacing: CGFloat = 2

    private static func leadingInset(for row: ChatFoldLine) -> CGFloat {
        // Thinking's words start where a call's title does.
        if row.style == .reasoning { return ChatCallLineView.wordsX }
        // The working line's words start after its spinner.
        if isWorking(row) { return 36 }
        switch surface(for: row) {
        case .capsule: return row.symbol == nil ? 16 : 34
        case .none: return row.symbol == nil ? (row.boxed ? ChatCallLineView.inset : 8) : 33
        }
    }

    private static func textWidth(_ row: ChatFoldLine, offered width: CGFloat) -> CGFloat {
        max(1, width - leadingInset(for: row) - trailingInset(for: row))
    }

    /// The height of a line's words, wrapped at `width`.
    static func wordsHeight(_ words: NSAttributedString, width: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let wrapped = NSMutableAttributedString(attributedString: words)
        wrapped.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: wrapped.length))
        return wrapped.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
    }

    static func height(for row: ChatFoldLine, width: CGFloat, size: UIContentSizeCategory) -> CGFloat {
        let available = textWidth(row, offered: width)
        let labels = labels(for: row, size: size, width: available)
        let heights = labels.enumerated().reduce(CGFloat.zero) { total, element in
            let (index, label) = element
            let (text, font, _) = label
            if index == 0, isGrowing(row) {
                let words = LiveThinkingWords.shared.heights(of: text, font: font, width: available).reduce(0, +)
                return total + ceil(max(words, font.lineHeight))
            }
            let words = index == 0 && drawsMarkdown(row) ? thinkingWords(text, font: font)
                : NSAttributedString(string: text, attributes: [.font: font])
            var height = max(wordsHeight(words, width: available), font.lineHeight)
            if let limit = lineLimit(for: row, label: index) {
                // Every line of one font is the same height, so the limited
                // label is that many of the lines the whole text takes.
                let lines = max(1, (height / font.lineHeight).rounded())
                height = min(height, height / lines * CGFloat(limit))
            }
            return total + ceil(height)
        }
        let contentHeight = heights + CGFloat(max(0, labels.count - 1)) * wordSpacing
        let padding = verticalPadding(for: row)
        var minimum: CGFloat = 0
        if surface(for: row) == .capsule { minimum = max(minimum, capsuleHeight) }
        if row.style == .now { minimum = max(minimum, workingLineHeight) }
        // A piece of thinking that may come to carry "dropped" over what it
        // took keeps room for those two lines from the start.
        if row.style == .reasoning, row.facts?.showsSeal == true, row.facts?.showsTokens == true {
            minimum = max(minimum, ceil(droppedFont(size: size).lineHeight * 2) + 2 + 4)
        }
        return max(minimum, contentHeight + padding * 2) + (row.separator ? 1 : 0)
    }
}

extension AlfonChatEntry {
    var hasFoldContextDetails: Bool {
        guard case .fold(let row) = self else { return false }
        return row.facts?.showsTokens == true || row.facts?.showsSeal == true
    }

    var hasToolChips: Bool {
        switch self {
        case let .turn(message): return !message.blockSummaries.isEmpty
        default: return false
        }
    }
}
