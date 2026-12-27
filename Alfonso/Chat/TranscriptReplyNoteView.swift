import UIKit

/// A quiet reply note that wraps its words beside a first-line warning icon.
@MainActor
final class TranscriptReplyNoteView: UIView {
    static let unfinishedText = String(localized: .Chat.replyUnfinished)
    private static let font = UIFont.systemFont(ofSize: 12)
    private static let iconSide: CGFloat = 12
    private static let spacing: CGFloat = 4
    private let text: String
    private var exactHeight: NSLayoutConstraint?

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = text

        let label = UILabel()
        label.font = Self.font
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.text = text
        label.isAccessibilityElement = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        let icon = UIImageView(image: UIImage(
            systemName: "exclamationmark.triangle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: Self.font.pointSize)))
        icon.tintColor = label.textColor
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSide),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSide),
            icon.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -Self.font.capHeight / 2),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.spacing),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Match the rounded height TranscriptRowView reserves for this note.
    /// Otherwise the row's vertical stack stretches the reply's text views to
    /// fill the difference from the label's fractional natural height.
    func setWidth(_ width: CGFloat) {
        let height = Self.height(for: text, width: width)
        if let exactHeight {
            exactHeight.constant = height
        } else {
            let constraint = heightAnchor.constraint(equalToConstant: height)
            exactHeight = constraint
            constraint.isActive = true
        }
    }

    /// Use the drawing view's own constraints so font, icon spacing and offered
    /// width cannot drift from the height reserved before the row is inserted.
    static func height(for text: String, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return ceil(TranscriptReplyNoteView(text: text).systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height)
    }
}

/// The caption's constraints determine its height, not a stock button minimum.
@MainActor
final class TranscriptReplyNoteButton: UIButton {
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }
}
