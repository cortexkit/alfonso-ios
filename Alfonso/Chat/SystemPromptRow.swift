import UIKit

extension AgentTranscriptMessage {
    /// Whether the turn is the session's system prompt: the instructions a
    /// worker starts from, which a worker's transcript holds as its first turn.
    /// It runs to thousands of words and nobody wrote it to be read in line, so
    /// the transcript shows it folded (`SystemPromptRowView`) and opens it on a
    /// tap (`SystemPromptReader`).
    var isSystemPrompt: Bool { role == "system" }
}

/// The folded system prompt in a transcript: one card naming it and its length,
/// which opens the whole prompt when tapped.
///
/// Its height is fixed, so the transcript measures it without laying it out,
/// whatever the prompt holds.
@MainActor
final class SystemPromptRowView: UIControl {
    static let height: CGFloat = 56
    static let title = String(localized: .Chat.contextSystemPrompt)
    static let accessibilityID = "transcript-system-prompt"

    private let onOpen: () -> Void

    init(message: AgentTranscriptMessage, onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.transcriptCard
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous

        let icon = UIImageView(image: UIImage(systemName: "doc.text"))
        icon.tintColor = AgentPagePalette.UIColors.inkSoft
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = UILabel()
        titleLabel.text = Self.title
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = AgentPagePalette.UIColors.ink

        let detailLabel = UILabel()
        detailLabel.text = Self.detail(for: message.text)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = AgentPagePalette.UIColors.inkSoft

        let labels = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        labels.axis = .vertical
        labels.spacing = 1

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = AgentPagePalette.UIColors.inkSoft
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [icon, labels, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        isAccessibilityElement = true
        accessibilityIdentifier = Self.accessibilityID
        accessibilityLabel = "\(Self.title), \(Self.detail(for: message.text))"
        accessibilityTraits = .button
        accessibilityHint = String(localized: .Chat.promptHint)
        addTarget(self, action: #selector(open), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    @objc private func open() { onOpen() }

    /// The prompt's length in words, such as "1,842 words", or "Empty".
    nonisolated static func detail(for text: String) -> String {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        guard words > 0 else { return String(localized: .Chat.promptEmpty) }
        return String(localized: .Chat.promptWords(count: words))
    }
}

/// The whole system prompt, opened from its folded row in a transcript.
final class SystemPromptReader: UIViewController {
    private let blocks: [MarkdownBlock]
    private let mentions: MentionDisplaySnapshot
    private let scroll = UIScrollView()
    private let prose = UIView()
    private lazy var bar = PaperSheetBarView(title: SystemPromptRowView.title,
        trailing: .init(title: String(localized: .Chat.promptDone), style: .init(kind: .primary)) { [weak self] in self?.dismiss(animated: true) },
        trailingKeepsNaturalWidth: true)

    private static var base: ProseStyle { ProseStyle(font: .systemFont(ofSize: 17)) }

    init(text: String, mentions: MentionDisplaySnapshot = MentionDisplay.current) {
        blocks = MarkdownBlock.parse(text)
        self.mentions = mentions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        scroll.addSubview(prose)
        view.addSubview(bar)
        view.accessibilityElements = [bar, scroll]
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
        view.registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { [weak self] (view: UIView, _) in
            self?.measuredWidth = 0
            view.setNeedsLayout()
        }
    }

    private var measuredWidth: CGFloat = 0
    private var measuredCategory: UIContentSizeCategory?
    private var proseHeight: CGFloat = 0

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let width = max(1, view.bounds.width - safe.left - safe.right)
        let barHeight = bar.sizeThatFits(CGSize(width: width, height: 0)).height
        bar.frame = CGRect(x: safe.left, y: safe.top, width: width, height: barHeight)
        let top = safe.top + barHeight
        scroll.setFrameKeepingBounce(CGRect(x: safe.left, y: top, width: width, height: max(0, view.bounds.height - top)))
        scroll.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: safe.bottom + 12, right: 0)
        let inner = max(1, width - 32)
        let category = view.traitCollection.preferredContentSizeCategory
        if inner != measuredWidth || category != measuredCategory {
            measuredWidth = inner
            measuredCategory = category
            updateProse(width: inner, category: category)
        }
        prose.frame = CGRect(x: 16, y: 0, width: inner, height: proseHeight)
        scroll.contentSize = CGSize(width: width, height: proseHeight)
    }

    private func updateProse(width: CGFloat, category: UIContentSizeCategory) {
        let base = Self.base
        let body = ProseStyle(font: PaperText.font(.body, category: category))
        let scale = max(1, view.traitCollection.displayScale)
        let drawings = blocks.flatMap { block in
            let text: [String]
            switch block {
            case .paragraph(let textValue), .quote(let textValue): text = [textValue]
            case .bullet(let list), .numbered(let list): text = list.items
            default: text = []
            }
            // The original system text used the body text style, while the
            // selectable mention chips kept their fixed size.
            let fixed = text.contains { MentionProseRendering(text: $0, verbatim: false, style: base, snapshot: mentions).usesUIKit }
            return RoomMarkdownDrawing.blocks([block], measuring: [], mentions: mentions, width: width,
                                              category: category, style: .page(fixed ? base : body))
        }
        prose.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        prose.accessibilityElements = drawings.map { drawing -> Any in
            let row = RoomRowView.make(drawing.at(0, y), traits: view.traitCollection, perform: { _ in })
            prose.addSubview(row)
            var height = ceil(drawing.height * scale - 0.00001) / scale
            let element: Any
            if let text = row as? SelectableMarkdownTextView, let contents = text.attributedText, contents.length > 0 {
                let range = NSRange(location: 0, length: contents.length)
                var interactive = false
                for key in [NSAttributedString.Key.attachment, .link] {
                    contents.enumerateAttribute(key, in: range) { value, _, stop in
                        if value != nil { interactive = true; stop.pointee = true }
                    }
                }
                if !interactive, let font = contents.attribute(.font, at: 0, effectiveRange: nil) as? UIFont {
                    let lines = max(1, (drawing.height / font.lineHeight).rounded())
                    height = lines * ChatSideText.lineHeight(font)
                    row.frame.size.height = height
                }
                element = interactive ? text as Any : PromptTextAccessibility(text)
            } else {
                element = row
            }
            y += height + MarkdownProseView.blockSpacing
            return element
        }
        proseHeight = max(0, y - MarkdownProseView.blockSpacing)
    }
}

private final class PromptTextAccessibility: UIAccessibilityElement {
    private weak var text: UITextView?

    init(_ text: UITextView) {
        self.text = text
        super.init(accessibilityContainer: text.superview ?? text)
        accessibilityLabel = text.text
        accessibilityTraits = .staticText
    }

    override var accessibilityFrame: CGRect {
        get { text?.accessibilityFrame ?? .zero }
        set { super.accessibilityFrame = newValue }
    }
}
