import UIKit

/// A growing editor that keeps mention attachments on screen and exposes the plain draft.
final class MentionTextBoxView: UIView, UITextViewDelegate {
    let editor = MentionTextView()
    let suggestions = MentionSuggestionListView(sideMargin: 0)
    private let source: MentionSuggestionSource
    private let lines: ClosedRange<Int>
    private let font: UIFont
    private var query: MentionQuery?
    var onChange: ((String) -> Void)?
    var onFocus: ((Bool) -> Void)?
    var onHeightChange: (() -> Void)?
    /// A page with overlapping cards can present the list above all of them.
    var onSuggestionsChange: ((MentionTextBoxView) -> Void)?
    static let listGap: CGFloat = 6

    init(placeholder: String, text: String = "", font: UIFont = .systemFont(ofSize: 15), lines: ClosedRange<Int> = 1...4,
         accessibilityIdentifier: String = "mention-text-box", source: MentionSuggestionSource? = nil) {
        self.font = font
        self.lines = lines
        self.source = source ?? AgentCreatureDirectory.shared.mentionSource
        super.init(frame: .zero)
        editor.font = font
        editor.textColor = PaperPalette.ink
        editor.tintColor = PaperPalette.ink
        editor.placeholder = placeholder
        editor.accessibilityLabel = placeholder
        editor.accessibilityIdentifier = accessibilityIdentifier
        editor.text = text
        editor.refreshPlaceholder()
        editor.delegate = self
        addSubview(editor)
        suggestions.isHidden = true
        suggestions.onPick = { [weak self] target in
            guard let self, let query else { return }
            MentionDraft.insert(target, replacing: query, in: editor)
        }
        addSubview(suggestions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var text: String {
        get { MentionDraft.plainText(of: editor) }
        set {
            guard newValue != text else { return }
            editor.text = newValue
            editor.typingAttributes = [.font: font, .foregroundColor: PaperPalette.ink]
            editor.refreshPlaceholder()
            updateHeight()
            updateSuggestions()
        }
    }

    static func height(text: NSAttributedString, width: CGFloat, category _: UIContentSizeCategory,
                       font: UIFont = .systemFont(ofSize: 15), lines: ClosedRange<Int> = 1...4) -> CGFloat {
        let height = RoomRowTextMeter().size(text, width: width, rounds: false).height
        return ceil(min(max(height, font.lineHeight * CGFloat(lines.lowerBound)), font.lineHeight * CGFloat(lines.upperBound)))
    }

    static func height(text: String, width: CGFloat, category: UIContentSizeCategory,
                       font: UIFont = .systemFont(ofSize: 15), lines: ClosedRange<Int> = 1...4) -> CGFloat {
        height(text: NSAttributedString(string: text, attributes: [.font: font]), width: width,
               category: category, font: font, lines: lines)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(text: editor.textStorage, width: size.width,
            category: traitCollection.preferredContentSizeCategory, font: font, lines: lines))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        editor.frame = bounds
        let fitted = RoomRowTextMeter().size(editor.textStorage, width: editor.bounds.width, rounds: false).height
        let needsScroll = fitted > font.lineHeight * CGFloat(lines.upperBound) + 0.5
        if needsScroll != editor.isScrollEnabled { editor.isScrollEnabled = needsScroll }
        guard suggestions.superview === self else { return }
        let height = MentionSuggestionListView.height(of: suggestions.items)
        suggestions.frame = CGRect(x: 0, y: -height - Self.listGap, width: bounds.width, height: height)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        (suggestions.superview === self && !suggestions.isHidden && suggestions.frame.contains(point))
            || super.point(inside: point, with: event)
    }

    func textViewDidChange(_ textView: UITextView) {
        editor.refreshPlaceholder()
        updateHeight()
        updateSuggestions()
        onChange?(text)
    }

    func textViewDidChangeSelection(_ textView: UITextView) { updateSuggestions() }
    func textViewDidBeginEditing(_ textView: UITextView) { updateSuggestions(); onFocus?(true) }
    func textViewDidEndEditing(_ textView: UITextView) { updateSuggestions(); onFocus?(false) }

    private func updateSuggestions() {
        query = editor.isFirstResponder && editor.isEditable ? MentionDraft.query(in: editor) : nil
        let items = query.map { source($0.prefix) } ?? []
        suggestions.show(items, typed: query?.prefix ?? "")
        suggestions.isHidden = items.isEmpty
        onSuggestionsChange?(self)
        setNeedsLayout()
    }

    private func updateHeight() {
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        // The parent sets this box's frame by hand. When the parent's own
        // frame stays the same (a row held at the microphone's height fits
        // two lines), nothing else asks it to lay the box out again, and the
        // new line stays hidden.
        superview?.setNeedsLayout()
        onHeightChange?()
    }
}
