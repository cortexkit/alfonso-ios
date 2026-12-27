import UIKit

/// A notice stays one line until the reader chooses to open its plain text.
@MainActor
final class TranscriptNoticeRowView: UIView {
    static let foldedHeight: CGFloat = 32
    private static let gap: CGFloat = 6
    private static let inset: CGFloat = 12
    private let text: String
    private let expanded: Bool
    let button = UIButton(type: .system)
    let textView = MarkedRowTextView()
    var onToggle: (() -> Void)?
    var onQuote: ((String) -> Void)? {
        get { textView.onQuote }
        set { textView.onQuote = newValue }
    }
    private var lastWidth: CGFloat = 0

    init(mark: TranscriptNoticeMark?, text: String, expanded: Bool) {
        let text = TranscriptInjectedBlockFilter.unwrapNotice(text)
        self.text = text
        self.expanded = expanded
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.transcriptCard
        layer.cornerRadius = 10
        var configuration = UIButton.Configuration.plain()
        configuration.title = mark.map { String(localized: .Chat.noticeFrom(name: ModuleNames.name(for: $0.sender))) }
            ?? String(localized: .Chat.noticeTitle)
        configuration.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.right")
        configuration.imagePadding = 6
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Self.inset, bottom: 0, trailing: Self.inset)
        configuration.baseForegroundColor = AgentPagePalette.UIColors.inkSoft
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var value = incoming
            value.font = UIFont.systemFont(ofSize: 12)
            return value
        }
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.titleLabel?.numberOfLines = 1
        button.accessibilityLabel = configuration.title
        button.accessibilityValue = expanded ? String(localized: .Chat.noticeExpanded) : String(localized: .Chat.noticeCollapsed)
        button.accessibilityHint = expanded ? String(localized: .Chat.noticeHides) : String(localized: .Chat.noticeShows)
        button.accessibilityIdentifier = "transcript-notice-toggle"
        button.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
        addSubview(button)
        textView.configure(text: text, markdown: false)
        textView.isHidden = !expanded
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(text: String, width: CGFloat, expanded: Bool) -> CGFloat {
        guard width > 0 else { return 0 }
        let text = TranscriptInjectedBlockFilter.unwrapNotice(text)
        guard expanded, !text.isEmpty else { return foldedHeight }
        return foldedHeight + gap + MarkedRowTextView.height(
            text: text, width: max(1, width - inset * 2), markdown: false) + inset
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(text: text, width: max(1, bounds.width), expanded: expanded))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastWidth != bounds.width {
            lastWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        button.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.foldedHeight)
        textView.frame = CGRect(x: Self.inset, y: Self.foldedHeight + Self.gap,
            width: max(1, bounds.width - Self.inset * 2),
            height: expanded ? MarkedRowTextView.height(
                text: text, width: max(1, bounds.width - Self.inset * 2), markdown: false) : 0)
    }
}
