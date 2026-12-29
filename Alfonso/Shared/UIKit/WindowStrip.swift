import UIKit

/// A sentence and one button above the page. `AppWindow` gives the strip
/// enough room for both to remain readable without covering the page.
class WindowStrip: UIView {
    private static let side: CGFloat = 16
    private static let vertical: CGFloat = 8
    private static let gap: CGFloat = 12
    /// The least that a finger needs.
    private static let finger: CGFloat = 44

    private let sentence: String
    private let title: String
    private let style: PaperButton.Style
    private let edge: UIColor
    private let message: UILabel
    private let button: PaperButton
    private let hairline = CALayer()

    init(sentence: String, button title: String, style: PaperButton.Style, paper: UIColor, edge: UIColor,
         action: @escaping () -> Void) {
        self.sentence = sentence
        self.title = title
        self.style = style
        self.edge = edge
        message = PaperText.label(sentence)
        button = PaperButton(title, style: style, action: action)
        super.init(frame: .zero)
        backgroundColor = paper
        addSubview(message)
        addSubview(button)
        accessibilityElements = [message, button]
        layer.addSublayer(hairline)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: WindowStrip, _) in
            view.setNeedsLayout()
            view.superview?.setNeedsLayout()
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: WindowStrip, _) in view.refreshEdge() }
        refreshEdge()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private struct Layout {
        let message: CGRect
        let button: CGRect
        let height: CGFloat
    }

    private static func font(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category, weight: .medium, design: .rounded)
    }

    /// Frames for a left-to-right strip, below whatever covers its top.
    private func layout(width: CGFloat, category: UIContentSizeCategory) -> Layout {
        let side = Self.side, vertical = Self.vertical, font = Self.font(category)
        let inside = max(1, width - 2 * side)
        let button = PaperButton.size(for: title, width: inside, category: category, style: style)
        guard !category.isAccessibilityCategory else {
            let text = PaperText.size(sentence, font: font, width: inside)
            let top = vertical + text.height + vertical
            return Layout(message: CGRect(origin: CGPoint(x: side, y: vertical), size: text),
                          button: CGRect(origin: CGPoint(x: width - side - button.width, y: top), size: button),
                          height: ceil(top + button.height + vertical))
        }
        let text = PaperText.size(sentence, font: font, width: max(1, inside - button.width - Self.gap))
        let height = max(44, ceil(max(text.height, button.height) + 2 * vertical))
        return Layout(message: CGRect(origin: CGPoint(x: side, y: (height - text.height) / 2), size: text),
                      button: CGRect(origin: CGPoint(x: width - side - button.width, y: (height - button.height) / 2), size: button),
                      height: height)
    }

    /// The strip's own height, without the status bar above it.
    func contentHeight(width: CGFloat) -> CGFloat {
        layout(width: width, category: traitCollection.preferredContentSizeCategory).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let layout = layout(width: bounds.width, category: category)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        // The strip's paper reaches up behind the status bar.
        func placed(_ frame: CGRect) -> CGRect {
            CGRect(x: rtl ? bounds.width - frame.maxX : frame.minX, y: bounds.height - layout.height + frame.minY,
                   width: frame.width, height: frame.height)
        }
        message.font = Self.font(category)
        message.frame = placed(layout.message)
        message.frame.size.width = PaperText.drawingWidth(layout.message.width, scale: traitCollection.displayScale)
        button.frame = placed(layout.button)
        let edge = PaperBorder.hairline.width
        hairline.frame = CGRect(x: 0, y: bounds.height - edge, width: bounds.width, height: edge)
    }

    /// Where a touch belongs to the button. It is lower than a finger needs,
    /// so its reach is larger than its drawing.
    var buttonReach: CGRect {
        button.frame.insetBy(dx: min(0, (button.frame.width - Self.finger) / 2),
                             dy: min(0, (button.frame.height - Self.finger) / 2))
    }

    /// The rest of the strip keeps touches from the page.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return buttonReach.contains(point) ? button : hit
    }

    private func refreshEdge() { hairline.backgroundColor = edge.resolvedColor(with: traitCollection).cgColor }
}
