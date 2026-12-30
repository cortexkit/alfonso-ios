import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

// MARK: - Screen furniture

/// A pending or failed start can need several lines even before text size grows.
final class ChatStartNoticeView: UIScrollView {
    private let titleLabel = UILabel()
    private let reasonLabel = UILabel()
    private let button = UIButton(configuration: .plain())
    /// Without a button the reason is the last thing on the page.
    private lazy var reasonIsLast = reasonLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentLayoutGuide.bottomAnchor, constant: -16)
    private lazy var buttonIsLast = [
        button.topAnchor.constraint(equalTo: reasonLabel.bottomAnchor, constant: 4),
        button.bottomAnchor.constraint(lessThanOrEqualTo: contentLayoutGuide.bottomAnchor, constant: -16),
    ]
    private var words: ChatStartWords?

    private init(traits: UITraitCollection) {
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        for (label, style) in [(titleLabel, UIFont.TextStyle.title3), (reasonLabel, .footnote)] {
            label.font = .preferredFont(forTextStyle: style, compatibleWith: traits)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = AgentPagePalette.UIColors.inkSoft
            label.textAlignment = .center
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        reasonLabel.isAccessibilityElement = false
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        let area = contentLayoutGuide
        let height = area.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        // Fit the viewport before centering, but let long text grow beyond it and scroll.
        height.priority = UILayoutPriority(749)
        let center = titleLabel.centerYAnchor.constraint(equalTo: area.centerYAnchor)
        center.priority = UILayoutPriority(748)
        let reasonWidth = reasonLabel.widthAnchor.constraint(equalTo: area.widthAnchor, constant: -32)
        reasonWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            area.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor), height, center,
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: area.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -16),
            reasonLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            reasonIsLast,
            button.centerXAnchor.constraint(equalTo: area.centerXAnchor),
            button.widthAnchor.constraint(lessThanOrEqualTo: area.widthAnchor, constant: -32),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            reasonLabel.centerXAnchor.constraint(equalTo: area.centerXAnchor),
            reasonLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320), reasonWidth,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func show(_ words: ChatStartWords, in host: UIView, reusing existing: ChatStartNoticeView?,
                     open: ((TroublePlace) -> Void)?) -> ChatStartNoticeView {
        let notice = existing ?? ChatStartNoticeView(traits: host.traitCollection)
        if existing == nil {
            let safe = host.safeAreaLayoutGuide
            notice.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(notice)
            NSLayoutConstraint.activate([
                notice.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                notice.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                notice.topAnchor.constraint(equalTo: safe.topAnchor),
                notice.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            ])
        }
        notice.show(words, open: open)
        notice.isHidden = false
        return notice
    }

    private func show(_ next: ChatStartWords, open: ((TroublePlace) -> Void)?) {
        guard next != words else { return }
        words = next
        titleLabel.text = next.title
        titleLabel.accessibilityLabel = next.title.hasSuffix(".") ? "\(next.title) \(next.text)" : "\(next.title). \(next.text)"
        reasonLabel.text = next.text
        let way = open == nil ? nil : next.way
        button.isHidden = way == nil
        button.configuration?.title = way?.title
        button.configuration?.baseForegroundColor = PaperPalette.info
        button.removeAction(identifiedBy: .init("way"), for: .touchUpInside)
        if let way, let open { button.addAction(UIAction(identifier: .init("way")) { _ in open(way.place) }, for: .touchUpInside) }
        NSLayoutConstraint.deactivate(way == nil ? buttonIsLast : [reasonIsLast])
        NSLayoutConstraint.activate(way == nil ? [reasonIsLast] : buttonIsLast)
        setContentOffset(.zero, animated: false)
    }
}

/// What an empty conversation says, which depends entirely on WHY it is empty.
/// Only a session that genuinely holds nothing may say so.
///
/// Fills the space a conversation would occupy, so the screen keeps its shape
/// while there is nothing to show.
@MainActor
final class TranscriptEmptyStateView: UIView {
    private let spinner = UIActivityIndicatorView(style: .large)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let content = UIStackView()
    private var startNotice: ChatStartNoticeView?
    /// Stands in the place of ``content`` when the computer says why the chat can't be read. Made the first time it's needed.
    private var reasonView: CenteredReasonView?
    /// Opens a place of the app where the person can do something about the reason.
    var openPlace: ((TroublePlace) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.hidesWhenStopped = true

        iconView.contentMode = .center
        iconView.tintColor = .secondaryLabel
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40)

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        content.axis = .vertical
        content.alignment = .center
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(iconView)
        content.addArrangedSubview(titleLabel)
        content.addArrangedSubview(messageLabel)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        addSubview(content)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func show(_ reason: CenteredReasonView.Content) {
        startNotice?.isHidden = true
        spinner.stopAnimating()
        content.isHidden = true
        let shown: CenteredReasonView
        if let reasonView {
            shown = reasonView
        } else {
            shown = CenteredReasonView(frame: bounds)
            shown.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(shown)
            reasonView = shown
        }
        shown.openPlace = openPlace
        shown.isHidden = false
        shown.show(reason)
    }

    /// - Parameter reason: What the computer says about it. It stands in the place of `message`.
    func showMessageOnly(_ message: String, reason: Trouble? = nil) {
        if let reason {
            show(.init(trouble: reason))
            return
        }
        reasonView?.isHidden = true
        startNotice?.isHidden = true
        spinner.stopAnimating()
        content.isHidden = false
        iconView.isHidden = true
        titleLabel.isHidden = true
        messageLabel.text = message
    }

    /// - Parameter reason: What the computer says about a failure. It stands in the place of the message in `state`.
    func configure(state: ChatReadState, agentLabel: String, hidesHeldTurns: Bool = false, reason: Trouble? = nil) {
        if case .failed = state, let reason {
            show(.init(trouble: reason, symbol: Self.failureSymbol, title: String(localized: .Projects.chatUnavailable)))
            return
        }
        reasonView?.isHidden = true
        startNotice?.isHidden = true
        switch state {
        case .opening:
            spinner.startAnimating()
            content.isHidden = true
        case let .failed(message):
            spinner.stopAnimating()
            content.isHidden = false
            iconView.image = UIImage(systemName: Self.failureSymbol)
            titleLabel.text = String(localized: .Projects.chatUnavailable)
            messageLabel.text = message
        case .empty:
            spinner.stopAnimating()
            content.isHidden = false
            iconView.image = UIImage(systemName: "bubble.left.and.text.bubble.right")
            if hidesHeldTurns {
                titleLabel.text = String(localized: .Projects.chatSimpleEmpty)
                messageLabel.text = String(localized: .Projects.chatSimpleEmptyText(name: agentLabel))
            } else {
                titleLabel.text = String(localized: .Projects.threadEmpty)
                messageLabel.text = String(localized: .Projects.chatEmptyText(name: agentLabel))
            }
        }
    }

    private static let failureSymbol = "wifi.exclamationmark"

    func showChatStart(_ words: ChatStartWords) {
        reasonView?.isHidden = true
        spinner.stopAnimating()
        content.isHidden = true
        startNotice = ChatStartNoticeView.show(words, in: self, reusing: startNotice) { [weak self] in self?.openPlace?($0) }
    }
}

/// Says the conversation could not be read, above whatever can still be shown.
@MainActor
final class TranscriptUnreadableBannerView: UIView {
    private static let horizontalPadding: CGFloat = 16
    private static let verticalPadding: CGFloat = 6

    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AgentPagePalette.UIColors.paper
        let tint = UIView()
        tint.backgroundColor = UIColor.orange.withAlphaComponent(0.10)
        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)

        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .orange
        label.accessibilityIdentifier = "conversation-cache-notice"
        label.numberOfLines = 0
        label.isUserInteractionEnabled = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
            label.bottomAnchor.constraint(
                equalTo: bottomAnchor, constant: -Self.verticalPadding),
            label.leadingAnchor.constraint(
                equalTo: leadingAnchor, constant: Self.horizontalPadding),
            label.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -Self.horizontalPadding),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The message, width and text size the banner was last drawn and
    /// measured for.
    var shown: (message: String, width: CGFloat, textSize: UIContentSizeCategory)?

    func render(message: String) {
        label.attributedText = Self.attributed(message: message)
    }

    /// The height the banner needs at the offered width: the words wrapped at
    /// the banner's own padding, plus that padding. Computed from the text and
    /// the width — never from a laid-out banner — so it can feed the
    /// transcript's top inset without measuring the view the inset belongs to.
    static func height(for message: String, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let textWidth = max(width - horizontalPadding * 2, 1)
        let rect = attributed(message: message).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil)
        return ceil(rect.height) + verticalPadding * 2
    }

    private static func attributed(message: String) -> NSAttributedString {
        let icon = NSTextAttachment()
        icon.image = UIImage(
            systemName: "wifi.exclamationmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12))
        icon.bounds = CGRect(x: 0, y: -2, width: 12, height: 12)
        let text = NSMutableAttributedString(attachment: icon)
        text.append(NSAttributedString(
            string: " " + message,
            attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]))
        return text
    }
}

/// A send failure or informational notice, above the bar, on a card of its own. Without either it can say why a recording wasn't
/// turned into text.
///
/// The conversation scrolls under the bar's glass, so a bare line of text here
/// would sit on top of whatever message passed behind it. The card keeps it
/// readable over any of them. It is measured from its text and the screen's
/// width, never from a laid-out copy of itself, because the composer's height
/// feeds the transcript's inset and must stay a pure function of what it
/// states.
@MainActor
final class ComposerBannerView: UIView {
    enum Tone { case problem, neutral }

    /// What a computer says about a recording that it couldn't turn into text.
    struct Reason {
        let trouble: Trouble
        /// How tall the card may be. A longer reason scrolls.
        let tallest: CGFloat
        let open: ((TroublePlace) -> Void)?
    }

    /// From the screen's edges to the card.
    private static let horizontalMargin: CGFloat = 16
    /// From the card's edges to its text.
    private static let horizontalPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 7

    private let card = UIView()
    private let errorLabel = UILabel()
    private var reasonScroll: UIScrollView?
    private var drawnReason: (trouble: Trouble, width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
    private(set) var requiredHeight: CGFloat = 0
    var showsReason: Bool { reasonScroll?.isHidden == false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = AgentPagePalette.UIColors.transcriptCard
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.75
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        errorLabel.font = .preferredFont(forTextStyle: .caption1)
        errorLabel.numberOfLines = 0
        errorLabel.isUserInteractionEnabled = true
        errorLabel.textColor = .orange
        errorLabel.accessibilityIdentifier = "message-composer-error"
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(errorLabel)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalMargin),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalMargin),
            errorLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.verticalPadding),
            errorLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Self.verticalPadding),
            errorLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.horizontalPadding),
            errorLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Self.horizontalPadding),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A border colour is a CGColor, which holds one appearance; resolved
        // here because an appearance change always lays the view out again.
        card.layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
    }

    private var configured: (sendError: String?, width: CGFloat, tone: Tone, textSize: CGFloat)?

    /// - Parameter reason: Only shows without a `sendError`: a message that wasn't sent comes first.
    func configure(sendError: String?, width: CGFloat, tone: Tone = .problem, reason: Reason? = nil) {
        if sendError?.isEmpty != false, let reason, width > 0 {
            configured = nil
            errorLabel.text = nil
            show(reason, width: width)
            return
        }
        if showsReason {
            reasonScroll?.isHidden = true
            configured = nil
        }
        // The chat configures the card on every redraw. Invalidating its size
        // when nothing changed would lay the message bar out again each time.
        let textSize = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        if let configured, configured.sendError == sendError, configured.width == width,
           configured.tone == tone, configured.textSize == textSize { return }
        configured = (sendError, width, tone, textSize)
        let height = Self.height(sendError: sendError, width: width)
        errorLabel.text = sendError
        errorLabel.textColor = tone == .neutral ? AgentPagePalette.UIColors.inkSoft : .orange
        isHidden = height == 0
        requiredHeight = height
        invalidateIntrinsicContentSize()
    }

    private func show(_ reason: Reason, width: CGFloat) {
        let scroll = reasonScroll ?? makeReasonScroll(), category = traitCollection.preferredContentSizeCategory
        if drawnReason?.trouble != reason.trouble || drawnReason?.width != width || drawnReason?.category != category {
            let textWidth = max(width - (Self.horizontalMargin + Self.horizontalPadding) * 2, 1)
            let box = TroubleView.box(reason.trouble, look: .line(.caption1, .orange), width: textWidth, category: category, open: reason.open)
            scroll.subviews.filter { $0 is TroubleView }.forEach { $0.removeFromSuperview() }
            let words = box.make()
            words.frame = CGRect(origin: .zero, size: box.size)
            scroll.addSubview(words)
            scroll.contentSize = box.size
            scroll.contentOffset = .zero
            drawnReason = (reason.trouble, width, category, box.size.height)
        }
        scroll.isHidden = false
        isHidden = false
        let height = min(ceil(drawnReason?.height ?? 0) + Self.verticalPadding * 2, reason.tallest)
        guard height != requiredHeight else { return }
        requiredHeight = height
        invalidateIntrinsicContentSize()
    }

    private func makeReasonScroll() -> UIScrollView {
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.verticalPadding),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Self.verticalPadding),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.horizontalPadding),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Self.horizontalPadding),
        ])
        reasonScroll = scroll
        return scroll
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: requiredHeight)
    }

    /// The height the card needs at the offered width, answered from the text
    /// alone; zero when there is no message to show.
    static func height(sendError: String?, width: CGFloat) -> CGFloat {
        guard let sendError, !sendError.isEmpty, width > 0 else { return 0 }
        let textWidth = max(width - (horizontalMargin + horizontalPadding) * 2, 1)
        let rect = (sendError as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)],
            context: nil)
        return ceil(rect.height) + verticalPadding * 2
    }
}



/// Exact renderer heights cached by stable entry identity and current width.
@MainActor
final class TranscriptRowHeightCache {
    private struct Key: Hashable {
        let id: String
        let width: CGFloat
    }

    private var activeWidth: CGFloat?
    /// Heights apart from the entries they were measured from: the layout
    /// asks every row's height on each update, and a lookup that copied the
    /// entry with it cost a long chat more than the rest of the answer.
    private var heights: [Key: CGFloat] = [:]
    private var measuredFrom: [Key: AlfonChatEntry] = [:]
    /// The widths heights are cached at. Widths within half a point share the
    /// active width, so a row can have a height at more than one of them.
    private var measuredWidths: Set<CGFloat> = []
    private var toolPresentations: [Key: ToolRowStore.Presentation] = [:]

    func toolPresentation(for id: String, width: CGFloat) -> ToolRowStore.Presentation? {
        toolPresentations[Key(id: id, width: width)]
    }

    func setToolPresentation(_ presentation: ToolRowStore.Presentation, for id: String, width: CGFloat) {
        activate(width: width)
        toolPresentations[Key(id: id, width: width)] = presentation
    }

    func clearToolPresentations() -> Set<String> {
        let measuredIDs = Set(toolPresentations.compactMap { key, presentation in
            presentation.rows.isEmpty ? nil : key.id
        })
        toolPresentations.removeAll(keepingCapacity: true)
        return measuredIDs
    }

    func prepare(
        entries: [AlfonChatEntry],
        width: CGFloat,
        measure: (AlfonChatEntry, CGFloat) -> CGFloat
    ) {
        activate(width: width)
        for entry in entries {
            _ = height(for: entry, width: width) { measure(entry, width) }
        }
    }

    func height(
        for entry: AlfonChatEntry,
        width: CGFloat,
        measure: () -> CGFloat
    ) -> CGFloat {
        activate(width: width)
        let key = Key(id: entry.id, width: width)
        if let cached = heights[key] { return cached }
        let measured = ceil(max(0, measure()))
        heights[key] = measured
        measuredFrom[key] = entry
        measuredWidths.insert(width)
        return measured
    }

    /// The height `height(for:width:measure:)` would answer from its cache,
    /// found by the row's id alone, or nil when the row still needs measuring.
    func measuredHeight(forID id: String, width: CGFloat) -> CGFloat? {
        activate(width: width)
        return heights[Key(id: id, width: width)]
    }

    func cachedHeight(for id: String, width: CGFloat) -> CGFloat? {
        guard let activeWidth, abs(activeWidth - width) <= 0.5 else { return nil }
        return heights[Key(id: id, width: activeWidth)]
    }

    /// A row can leave the list for a moment and come back changed: a stored
    /// reply is taken out while its last words are still revealed live, then
    /// returns longer. Comparing with the previous list misses that change,
    /// because the row wasn't in it. So a returning row is compared with the
    /// entry its cached height was measured from, and measured again if they differ.
    func invalidateIfEntryChanged(for entry: AlfonChatEntry, width: CGFloat) {
        let key = Key(id: entry.id, width: width)
        guard let measured = measuredFrom[key], measured != entry else { return }
        heights.removeValue(forKey: key)
        measuredFrom.removeValue(forKey: key)
    }

    /// Removes the rows' heights at every width they were measured at. A long
    /// chat caches thousands of heights and most calls name a few rows, so
    /// this looks the rows up instead of copying the whole cache without them.
    func invalidate(ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            for width in measuredWidths {
                heights.removeValue(forKey: Key(id: id, width: width))
                measuredFrom.removeValue(forKey: Key(id: id, width: width))
            }
        }
    }

    private func activate(width: CGFloat) {
        guard activeWidth.map({ abs($0 - width) <= 0.5 }) == true else {
            activeWidth = width
            heights.removeAll(keepingCapacity: true)
            measuredFrom.removeAll(keepingCapacity: true)
            measuredWidths.removeAll()
            toolPresentations.removeAll(keepingCapacity: true)
            return
        }
    }
}

@MainActor
final class TranscriptHostNoteView: UILabel {
    private static let noteFont = UIFont.systemFont(ofSize: 12)
    private static let callLineLimit = 6

    init(text: String, wrapsCallWords: Bool = false) {
        super.init(frame: .zero)
        font = Self.noteFont
        textColor = .secondaryLabel
        numberOfLines = wrapsCallWords ? Self.callLineLimit : 1
        if wrapsCallWords { lineBreakMode = .byWordWrapping }
        self.text = text
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = "transcript-host-note"
        if !wrapsCallWords {
            heightAnchor.constraint(equalToConstant: TranscriptUnreadableRowView.contentHeight).isActive = true
        }
    }

    /// Use the same shortened string for the label and VoiceOver; automatic
    /// label truncation would leave the undisplayed words in the spoken text.
    static func callPresentation(for text: String, width: CGFloat) -> (text: String, height: CGFloat) {
        let minimum = TranscriptUnreadableRowView.contentHeight
        guard width > 1 else { return ("…", minimum) }
        let label = UILabel()
        label.font = noteFont
        label.lineBreakMode = .byWordWrapping
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        func height(_ text: String) -> CGFloat {
            label.text = text
            return ceil(label.sizeThatFits(size).height)
        }
        label.numberOfLines = callLineLimit
        let limit = height(text)
        label.numberOfLines = 0
        let fullHeight = height(text)
        guard fullHeight > limit else { return (text, max(minimum, fullHeight)) }

        let characters = Array(text)
        func excerpt(_ count: Int) -> String {
            String(characters.prefix(count)).trimmingCharacters(in: .whitespaces) + "…"
        }
        var lower = 0, upper = characters.count - 1
        while lower < upper {
            let middle = (lower + upper + 1) / 2
            if height(excerpt(middle)) <= limit { lower = middle }
            else { upper = middle - 1 }
        }
        let shortened = excerpt(lower)
        return (shortened, max(minimum, height(shortened)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

@MainActor
final class TranscriptUnreadablePartsView: UILabel {
    init(count: Int) {
        super.init(frame: .zero)
        font = .systemFont(ofSize: 12)
        textColor = .secondaryLabel
        numberOfLines = 1
        text = String(localized: .Projects.chatPartsUnread(count: count))
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = "transcript-unreadable-parts"
        heightAnchor.constraint(equalToConstant: TranscriptUnreadableRowView.contentHeight).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

/// A stored entry keeps its place without exposing the unreadable payload.
@MainActor
final class TranscriptUnreadableRowView: UILabel {
    private static let noteFont = UIFont.systemFont(ofSize: 12)
    static let contentHeight = ceil(noteFont.lineHeight)

    init() {
        super.init(frame: .zero)
        font = Self.noteFont
        textColor = .secondaryLabel
        numberOfLines = 1
        text = String(localized: .Projects.chatEntryUnread)
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = "transcript-unreadable"
        heightAnchor.constraint(equalToConstant: Self.contentHeight).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

/// The latest reply's status note, measured with the same text and font it draws.
@MainActor
final class TranscriptRunOutcomeView: UILabel {
    struct ReportingContext {
        var now: Date
        var calendar: Calendar
        var locale: Locale
        var retryNow: (() -> Date)? = nil
        var countdownSleep: (@MainActor (Duration) async throws -> Void)? = nil
        /// The computer that runs the chat, for an outcome that names it.
        var computerName: String? = nil
    }

    private static let noteFont = UIFont.systemFont(ofSize: 12)
    private let message: TranscriptLastRun.Awaits.Message?
    private let retry: TranscriptLastRun?
    private let limitReset: TranscriptLastRun.LimitReset?
    private let countdownNow: () -> Date
    private let countdownSleep: (@MainActor (Duration) async throws -> Void)?
    private let calendar: Calendar
    private let locale: Locale
    private let resetSizingTexts: [String]?
    private var sentence: String?
    private var reservedHeight: NSLayoutConstraint?
    private var reservedWidth: CGFloat?
    private var isDisplaying = false
    private var countdownTick: Task<Void, Never>?
    var isRetryTicking: Bool { retry != nil && countdownTick != nil }
    var onOpenMessage: ((TranscriptLastRun.Awaits.Message, String) -> Void)?

    init(outcome: TranscriptLastRun, context: ReportingContext? = nil,
         sizeCategory: UIContentSizeCategory = .large) {
        message = outcome.waitingMessage
        retry = outcome.retryWait == nil ? nil : outcome
        countdownNow = context?.retryNow ?? { .now }
        countdownSleep = context?.countdownSleep
        calendar = context?.calendar ?? .current
        locale = context?.locale ?? .current
        limitReset = outcome.limitReset(locale: locale)
        let now = context?.now ?? .now
        resetSizingTexts = limitReset?.sizingTexts(now: now, calendar: calendar, locale: locale)
        sentence = outcome.reportingText(now: now, calendar: calendar, locale: locale, retryNow: countdownNow(),
                                         computerName: context?.computerName)
        super.init(frame: .zero)
        if retry != nil { font = Self.retryFont(sizeCategory) }
        else if limitReset != nil { font = .monospacedDigitSystemFont(ofSize: Self.noteFont.pointSize, weight: .regular) }
        else { font = Self.noteFont }
        textColor = .secondaryLabel
        numberOfLines = 0
        updateAttributedText()
        accessibilityLabel = sentence
        accessibilityIdentifier = "transcript-run-outcome"
        if retry != nil {
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (note: TranscriptRunOutcomeView, _) in
                note.updateRetryFont()
            }
        }
        if message != nil {
            isUserInteractionEnabled = true
            accessibilityTraits.insert(.button)
            accessibilityHint = String(localized: .Projects.chatWaitHint)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openMessage)))
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (note: TranscriptRunOutcomeView, _) in
                note.updateAttributedText()
            }
        }
    }

    private static func retryFont(_ sizeCategory: UIContentSizeCategory) -> UIFont {
        let digits = UIFont.monospacedDigitSystemFont(ofSize: noteFont.pointSize, weight: .regular)
        return UIFontMetrics(forTextStyle: .caption1).scaledFont(for: digits,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: sizeCategory))
    }

    private func updateRetryFont() {
        let updated = Self.retryFont(traitCollection.preferredContentSizeCategory)
        guard font != updated else { return }
        font = updated
        updateAttributedText()
        if let reservedWidth { reserveCountdownHeight(width: reservedWidth) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if retry != nil, window != nil { updateRetryFont() }
        updateCountdownTick()
    }

    func setDisplaying(_ displaying: Bool) {
        isDisplaying = displaying
        updateCountdownTick()
    }

    private func updateCountdownTick() {
        guard isDisplaying, window != nil, let firstDelay = updateCountdownText() else {
            countdownTick?.cancel()
            countdownTick = nil
            return
        }
        guard countdownTick == nil else { return }
        countdownTick = Task { [weak self, countdownSleep] in
            var delay = firstDelay
            while !Task.isCancelled {
                do {
                    if let countdownSleep { try await countdownSleep(delay) }
                    else { try await Task.sleep(for: delay) }
                } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard let next = updateCountdownText() else { countdownTick = nil; return }
                delay = next
            }
        }
    }

    /// Updates the visible line and returns the delay until its next redraw, if any.
    private func updateCountdownText() -> Duration? {
        let now = countdownNow()
        let line: String?
        let next: Duration?
        if let retry, let wait = retry.retryWait {
            let elapsed = retry.retryWaitElapsed(at: now)
            line = wait.text(elapsedMs: elapsed)
            if case .counting(let length, _) = wait, elapsed < length { next = .seconds(1) }
            else { next = nil }
        } else if let limitReset {
            line = limitReset.text(now: now, calendar: calendar, locale: locale)
            let seconds = now.timeIntervalSince1970
            let nextMinute = (floor(seconds / 60) + 1) * 60
            next = now < limitReset.date ? .seconds(nextMinute - seconds) : nil
        } else {
            return nil
        }
        if sentence != line {
            sentence = line
            accessibilityLabel = line
            updateAttributedText()
        }
        return next
    }

    private func updateAttributedText() {
        attributedText = sentence.map(attributedLine)
    }

    private func attributedLine(_ sentence: String) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font as Any, .foregroundColor: UIColor.secondaryLabel]
        let line = NSMutableAttributedString(string: sentence, attributes: attributes)
        if message != nil, let image = UIImage(systemName: "quote.bubble",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize)) {
            let attachment = NSTextAttachment()
            attachment.image = image.withTintColor(.secondaryLabel.resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal)
            let height = font.capHeight
            attachment.bounds = CGRect(x: 0, y: 0, width: height * image.size.width / image.size.height, height: height)
            line.append(NSAttributedString(string: " ", attributes: attributes))
            line.append(NSAttributedString(attachment: attachment))
        }
        return line
    }

    private var countdownSizingTexts: [String]? { retry?.retryWait?.sizingTexts ?? resetSizingTexts }

    private func countdownHeight(width: CGFloat, texts: [String]) -> CGFloat {
        let measure = UILabel()
        measure.numberOfLines = 0
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        return texts.map { text in
            measure.attributedText = attributedLine(text)
            return ceil(measure.sizeThatFits(size).height)
        }.max() ?? 0
    }

    func reserveCountdownHeight(width: CGFloat) {
        guard let texts = countdownSizingTexts else { return }
        reservedWidth = width
        // Reserve room for the tallest remaining countdown line so a tick never moves other rows.
        let height = countdownHeight(width: width, texts: texts)
        if let reservedHeight { reservedHeight.constant = height }
        else {
            let constraint = heightAnchor.constraint(equalToConstant: height)
            // A reset may have passed while the row was offscreen. If the collection
            // already measured a taller countdown, keep that row height when it returns.
            if limitReset != nil { constraint.priority = .defaultHigh }
            constraint.isActive = true
            reservedHeight = constraint
        }
    }

    override func drawText(in rect: CGRect) {
        if reservedHeight != nil {
            let height = sizeThatFits(rect.size).height
            super.drawText(in: CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: height)))
        } else {
            super.drawText(in: rect)
        }
    }

    @objc private func openMessage() {
        guard let message, let sentence else { return }
        onOpenMessage?(message, sentence)
    }

    override func accessibilityActivate() -> Bool {
        guard message != nil else { return false }
        openMessage()
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(for outcome: TranscriptLastRun, width: CGFloat,
                       context: ReportingContext? = nil, sizeCategory: UIContentSizeCategory = .large) -> CGFloat {
        guard width > 0 else { return 0 }
        // UILabel's line metrics differ from NSString's font-leading metrics.
        // Measure an unattached label without layout, just as tool chips do.
        let label = TranscriptRunOutcomeView(outcome: outcome, context: context, sizeCategory: sizeCategory)
        if let texts = label.countdownSizingTexts { return label.countdownHeight(width: width, texts: texts) }
        return ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}
