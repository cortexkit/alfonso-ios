import UIKit

/// A plain text editor with a placeholder and no internal padding.
final class MentionTextView: UITextView {
    var placeholder = "" {
        didSet { if placeholder != oldValue { placeholderLabel.text = placeholder } }
    }

    private let placeholderLabel = UILabel()

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        isScrollEnabled = false
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
        // Pinned to the frame, not the scrollable content, so a long
        // placeholder is cut short rather than widening the content.
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func refreshPlaceholder() {
        placeholderLabel.font = font
        placeholderLabel.isHidden = textStorage.length > 0
    }
}
