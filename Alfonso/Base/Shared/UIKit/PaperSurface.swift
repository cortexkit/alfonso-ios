import UIKit

/// A reusable card edge. Resolve the dynamic colour against the view, not the drawing context.
package struct PaperBorder: Sendable {
    package let width: CGFloat
    package let color: UIColor

    package static let hairline = Self(width: 0.75, color: PaperPalette.hairline)

    package func apply(to layer: CALayer, traits: UITraitCollection) {
        layer.borderWidth = width
        layer.borderColor = color.resolvedColor(with: traits).cgColor
    }

    package init(width: CGFloat, color: UIColor) {
        self.width = width
        self.color = color
    }
}

package struct PaperShadow: Sendable {
    package let color: UIColor
    package let opacity: Float
    package let radius: CGFloat
    package let offset: CGSize

    package static let warm = Self(color: .black, opacity: 0.045, radius: 10, offset: CGSize(width: 0, height: 3))

    package func apply(to layer: CALayer, traits: UITraitCollection) {
        layer.shadowColor = color.resolvedColor(with: traits).cgColor
        layer.shadowOpacity = opacity
        layer.shadowRadius = radius
        layer.shadowOffset = offset
    }

    package init(color: UIColor, opacity: Float, radius: CGFloat, offset: CGSize) {
        self.color = color
        self.opacity = opacity
        self.radius = radius
        self.offset = offset
    }
}

package final class PaperSurface: UIView {
    package struct Style: Sendable {
        package var radius: CGFloat
        package var fill: UIColor
        package var border: PaperBorder
        package var shadow: PaperShadow?

        package static func warm(radius: CGFloat = 20, fill: UIColor = PaperPalette.card, border: PaperBorder = .hairline) -> Self {
            Self(radius: radius, fill: fill, border: border, shadow: .warm)
        }

        package static let paper = Self(radius: 18, fill: PaperPalette.card, border: .hairline, shadow: nil)

        package init(radius: CGFloat, fill: UIColor, border: PaperBorder, shadow: PaperShadow? = nil) {
            self.radius = radius
            self.fill = fill
            self.border = border
            self.shadow = shadow
        }
    }

    package let style: Style
    package let content: UIView
    package let insets: UIEdgeInsets

    package init(style: Style, content: UIView = UIView(), insets: UIEdgeInsets = .zero) {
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
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func height(width: CGFloat, category: UIContentSizeCategory, insets: UIEdgeInsets,
                       contentHeight: (CGFloat, UIContentSizeCategory) -> CGFloat) -> CGFloat {
        insets.top + contentHeight(max(1, width - insets.left - insets.right), category) + insets.bottom
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds.inset(by: insets)
    }

    private func refreshEdge() {
        style.border.apply(to: layer, traits: traitCollection)
        style.shadow?.apply(to: layer, traits: traitCollection)
    }
}
