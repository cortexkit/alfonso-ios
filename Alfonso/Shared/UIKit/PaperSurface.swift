import UIKit

/// A reusable card edge. Resolve the dynamic colour against the view, not the drawing context.
struct PaperBorder: Sendable {
    let width: CGFloat
    let color: UIColor

    static let hairline = Self(width: 0.75, color: PaperPalette.hairline)

    func apply(to layer: CALayer, traits: UITraitCollection) {
        layer.borderWidth = width
        layer.borderColor = color.resolvedColor(with: traits).cgColor
    }
}

struct PaperShadow: Sendable {
    let color: UIColor
    let opacity: Float
    let radius: CGFloat
    let offset: CGSize

    static let warm = Self(color: .black, opacity: 0.045, radius: 10, offset: CGSize(width: 0, height: 3))

    func apply(to layer: CALayer, traits: UITraitCollection) {
        layer.shadowColor = color.resolvedColor(with: traits).cgColor
        layer.shadowOpacity = opacity
        layer.shadowRadius = radius
        layer.shadowOffset = offset
    }
}

final class PaperSurface: UIView {
    struct Style: Sendable {
        var radius: CGFloat
        var fill: UIColor
        var border: PaperBorder
        var shadow: PaperShadow?

        static func warm(radius: CGFloat = 20, fill: UIColor = PaperPalette.card, border: PaperBorder = .hairline) -> Self {
            Self(radius: radius, fill: fill, border: border, shadow: .warm)
        }

        static let paper = Self(radius: 18, fill: PaperPalette.card, border: .hairline, shadow: nil)
    }

    let style: Style
    let content: UIView
    let insets: UIEdgeInsets

    init(style: Style, content: UIView = UIView(), insets: UIEdgeInsets = .zero) {
        self.style = style
        self.content = content
        self.insets = insets
        super.init(frame: .zero)
        backgroundColor = style.fill
        layer.cornerRadius = style.radius
        layer.cornerCurve = style.shadow == nil ? .circular : .continuous
        addSubview(content)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
        refreshEdge()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(width: CGFloat, category: UIContentSizeCategory, insets: UIEdgeInsets,
                       contentHeight: (CGFloat, UIContentSizeCategory) -> CGFloat) -> CGFloat {
        insets.top + contentHeight(max(1, width - insets.left - insets.right), category) + insets.bottom
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds.inset(by: insets)
    }

    private func refreshEdge() {
        style.border.apply(to: layer, traits: traitCollection)
        style.shadow?.apply(to: layer, traits: traitCollection)
    }
}
