import CoreText
import UIKit

/// Measured layout helpers used by the quota cards, the drawer and the iPad shell.
@MainActor
enum MenuFurnitureLayout {
    static var meta: UIFont { PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true) }
    static var question: UIFont { PaperText.font(17, weight: .medium, design: .serif) }

    static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        PaperText.font(size, weight: weight, design: .rounded)
    }

    static func edge(_ width: CGFloat, radius: CGFloat = 16, fill: UIColor = PaperPalette.card,
                     border: UIColor = PaperPalette.hairline, shadow: Bool = true) -> PaperSurface.Style {
        .init(radius: radius, fill: fill, border: .init(width: width, color: border),
              shadow: shadow ? PaperSurface.Style.warm().shadow : nil)
    }

    static func trailing(_ left: MenuBox, font: UIFont, _ right: MenuBox, rightFont: UIFont, width: CGFloat) -> MenuBox {
        let baseline = max(font.ascender, rightFont.ascender)
        let ly = align(baseline - font.ascender)
        let ry = align(baseline - rightFont.ascender)
        return .positioned([(left, CGPoint(x: 0, y: ly)), (right, CGPoint(x: width - right.size.width, y: ry))],
                           width: width, height: max(left.size.height + ly, right.size.height + ry))
    }

    static func chipFlow(_ boxes: [MenuBox], width: CGFloat, gap: CGFloat) -> MenuBox {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var height: CGFloat = 0
        var placed: [(MenuBox, CGPoint)] = []
        for box in boxes {
            if x > 0, x + box.size.width > width {
                x = 0
                y += height + gap
                height = 0
            }
            placed.append((box, CGPoint(x: x, y: y)))
            height = max(height, box.size.height)
            x += box.size.width + gap
        }
        return .positioned(placed, width: width, height: y + height)
    }

    static func middleTruncatedWidth(_ text: String, font: UIFont, limit: CGFloat) -> CGFloat {
        let available = max(1, limit)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        if CTLineGetTypographicBounds(line, nil, nil, nil) <= available { return available }
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font]))
        guard let cut = CTLineCreateTruncatedLine(line, Double(available), .middle, ellipsis) else { return available }
        let actual = min(available, PaperText.drawingWidth(CTLineGetTypographicBounds(cut, nil, nil, nil)))
        // Keep the proposed width if tightening to the glyphs would leave room for another letter.
        return available - actual < font.pointSize / 2 ? actual : available
    }

    static func align(_ value: CGFloat) -> CGFloat {
        let scale = max(1, UITraitCollection.current.displayScale)
        return (value * scale).rounded() / scale
    }

    static var hairline: CGFloat { 1 / max(1, UITraitCollection.current.displayScale) }

    static func rule(_ width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: hairline)) {
            let line = UIView()
            line.isUserInteractionEnabled = false
            line.backgroundColor = PaperPalette.hairline
            return line
        }
    }

    static func face(_ image: UIImage?, size: CGFloat, fill: UIColor = PaperPalette.bubble, quiet: QuietMark? = nil) -> MenuBox {
        MenuBox(size: CGSize(width: size, height: size)) {
            let portrait = UIImageView(image: image)
            portrait.backgroundColor = fill
            portrait.contentMode = .scaleAspectFit
            portrait.layer.cornerRadius = size / 2
            portrait.clipsToBounds = true
            portrait.accessibilityElementsHidden = true
            return QuietMarkView.wrap(portrait, mark: quiet, side: size)
        }
    }
}

@MainActor
extension MenuBox {
    func action(_ title: String, selected: Bool, perform: @escaping () -> Void) -> Self {
        let button = action(title, perform: perform)
        return Self(size: button.size) {
            let view = button.make()
            if selected { view.accessibilityTraits.insert(.selected) }
            return view
        }
    }
}
