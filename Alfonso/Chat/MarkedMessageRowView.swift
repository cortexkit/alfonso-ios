import UIKit
import Observation

@MainActor
struct TranscriptAgentIdentity {
    /// Nil if the fleet doesn't name the Fonso.
    let name: String?
    let voiceName: String
    let creature: UIImage?

    static func resolve(_ agentId: String, in directory: AgentCreatureDirectory = .shared) -> Self {
        // Approval cards use the same fleet directory; a served id is never a name.
        let agent = directory.entry(agentID: agentId)
        return Self(name: agent?.name, voiceName: agent?.name ?? agentId,
                    creature: agent?.creature)
    }
}

/// A left-sided card for another agent's words or a module's visible message.
/// The fixed, single-line header can adopt a late fleet name without moving rows.
@MainActor
final class MarkedMessageRowView: UIView {
    private static let padding: CGFloat = 12
    private static let headerHeight = CreatureImageView.markedSide
    private static let spacing: CGFloat = 6
    private static let trailingGap = UserMessageBubbleView.leadingGap
    private let message: AgentTranscriptMessage
    /// The words drawn on the card. A wake that prefrontal delivers on another
    /// agent's behalf can arrive as one whole `<system-reminder>` block; the
    /// card's header already says who it's from, so the tag is dropped the same
    /// way a folded notice drops it.
    private let shownText: String
    private let directory: AgentCreatureDirectory
    private let card = UIView()
    private let title = UILabel()
    private let creature = CreatureImageView(side: headerHeight, shape: .transcript)
    let textView = MarkedRowTextView()
    var onQuote: ((String) -> Void)? {
        get { textView.onQuote }
        set { textView.onQuote = newValue }
    }
    private var lastWidth: CGFloat = 0

    init(message: AgentTranscriptMessage, directory: AgentCreatureDirectory = .shared) {
        self.message = message
        shownText = TranscriptInjectedBlockFilter.unwrapNotice(message.text)
        self.directory = directory
        super.init(frame: .zero)
        card.backgroundColor = AgentPagePalette.UIColors.transcriptCard
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        addSubview(card)
        title.font = .systemFont(ofSize: 12)
        title.textColor = AgentPagePalette.UIColors.inkSoft
        title.lineBreakMode = .byTruncatingTail
        card.addSubview(title)
        card.addSubview(creature)
        textView.configure(text: shownText, markdown: true)
        card.addSubview(textView)
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-marked-message"
        observeIdentity()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func observeIdentity() {
        let label: String
        let voice: String
        if let agent = message.speaksFor {
            let identity = withObservationTracking {
                TranscriptAgentIdentity.resolve(agent.agentId, in: directory)
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.observeIdentity() }
            }
            label = String(localized: .Chat.messageFrom(name: identity.name))
            voice = String(localized: .Chat.messageFrom(name: identity.voiceName))
            creature.image = identity.creature
        } else if let origin = message.origin {
            label = String(localized: .Chat.messageRelayed(name: ModuleNames.name(for: origin.module)))
            voice = label
        } else {
            label = String(localized: .Chat.messageFrom(name: ModuleNames.name(for: message.sentBy?.module ?? "")))
            voice = label
        }
        title.text = label
        accessibilityLabel = shownText.isEmpty ? voice : "\(voice): \(shownText)"
        setNeedsLayout()
    }

    static func height(for text: String, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let text = TranscriptInjectedBlockFilter.unwrapNotice(text)
        let textWidth = max(1, width - trailingGap - padding * 2)
        return padding * 2 + headerHeight + (text.isEmpty ? 0 : spacing + MarkedRowTextView.height(
            text: text, width: textWidth, markdown: true))
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(for: shownText, width: max(1, bounds.width)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastWidth != bounds.width {
            lastWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        let width = max(1, bounds.width - Self.trailingGap)
        card.frame = CGRect(x: 0, y: 0, width: width, height: Self.height(for: shownText, width: bounds.width))
        let faceWidth: CGFloat = creature.image == nil ? 0 : Self.headerHeight + Self.spacing
        creature.frame = CGRect(x: Self.padding, y: Self.padding, width: Self.headerHeight, height: Self.headerHeight)
        title.frame = CGRect(x: Self.padding + faceWidth, y: Self.padding,
                             width: max(1, width - Self.padding * 2 - faceWidth), height: Self.headerHeight)
        let textWidth = max(1, width - Self.padding * 2)
        textView.frame = CGRect(x: Self.padding, y: Self.padding + Self.headerHeight + Self.spacing,
                                width: textWidth, height: shownText.isEmpty ? 0 : MarkedRowTextView.height(
                                    text: shownText, width: textWidth, markdown: true))
    }
}

/// Non-editable selectable text with only the shared Copy, Select All and Quote actions.
@MainActor
final class MarkedRowTextView: QuoteTextView, UITextViewDelegate {
    private static let pointSize: CGFloat = 16
    var onQuote: ((String) -> Void)?
    var copyDestination = TextCopyDestination()
    private var rawText = ""

    func configure(text: String, markdown: Bool) {
        rawText = text
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        dataDetectorTypes = []
        delegate = self
        attributedText = markdown ? UserMessageBubbleView.attributedText(for: text, pointSize: Self.pointSize) : Self.plain(text)
    }

    private static func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: pointSize),
            .foregroundColor: AgentPagePalette.UIColors.ink,
        ])
    }

    static func height(text: String, width: CGFloat, markdown: Bool) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        if markdown {
            return AgentProseCache.size(markdown: text, width: width,
                pointSize: pointSize, lineSpacing: 0,
                blockSpacing: UserMessageBubbleView.blockSpacing).height
        }
        let scratch = MarkedRowTextView()
        scratch.configure(text: text, markdown: false)
        return ceil(scratch.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        let copy = UIAction(title: String(localized: .Chat.messageCopy), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            guard let self else { return }
            let selected = textView.selectedRange
            let text = textView.attributedText ?? NSAttributedString()
            let value = selected.length > 0 && NSMaxRange(selected) <= text.length
                ? text.attributedSubstring(from: selected).string : rawText
            copyDestination.copy(value)
        }
        let select = UIAction(title: String(localized: .Chat.messageSelectAll)) { _ in
            textView.selectedRange = NSRange(location: 0, length: textView.attributedText.length)
        }
        return ChatQuoteMenu.menu(textView: textView, ranges: ranges, suggestedActions: [copy, select], quote: onQuote)
    }
}
