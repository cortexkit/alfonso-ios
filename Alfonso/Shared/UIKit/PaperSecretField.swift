import UIKit

/// A text field row within a card. The caller owns the value and whether it is secure.
final class PaperSecretField: UIView {
    let field = UITextField()
    static let insets = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

    init(placeholder: String, secure: Bool = true) {
        super.init(frame: .zero)
        field.placeholder = placeholder
        field.isSecureTextEntry = secure
        field.textColor = PaperPalette.ink
        field.tintColor = PaperPalette.ink
        field.borderStyle = .none
        addSubview(field)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(category: UIContentSizeCategory) -> CGFloat {
        PaperText.lineHeight(PaperText.font(.body, category: category)) + insets.top + insets.bottom
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(category: traitCollection.preferredContentSizeCategory))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        field.font = PaperText.font(.body, category: traitCollection.preferredContentSizeCategory)
        field.frame = bounds.inset(by: Self.insets)
    }
}
