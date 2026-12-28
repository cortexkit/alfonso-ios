import UIKit

/// Typography and ink for selectable prose.
package struct ProseStyle: Equatable {
    package var font: UIFont = .systemFont(ofSize: 16)
    package var color: UIColor = .label
    package var linkColor: UIColor? = nil
    package var lineSpacing: CGFloat = 0

    package func quote() -> ProseStyle {
        var style = self
        // System primary text uses the semantic secondary label. Explicit ink
        // uses SwiftUI's secondary hierarchy: the same colour at half opacity.
        if color == .label {
            style.color = .secondaryLabel
        } else {
            let ink = color
            style.color = UIColor { traits in
                let resolved = ink.resolvedColor(with: traits)
                return resolved.withAlphaComponent(resolved.cgColor.alpha * 0.5)
            }
        }
        return style
    }

    package func heading(_ level: Int) -> ProseStyle {
        var style = self
        style.font = font.proseWeight(.semibold).withSize(level <= 2 ? 17 : 15)
        return style
    }

    package init(font: UIFont = .systemFont(ofSize: 16), color: UIColor = .label, linkColor: UIColor? = nil, lineSpacing: CGFloat = 0) {
        self.font = font
        self.color = color
        self.linkColor = linkColor
        self.lineSpacing = lineSpacing
    }
}

extension UIFont {
    package func proseWeight(_ weight: UIFont.Weight) -> UIFont {
        // System faces pin their weight by name. Rebuild with the matching design
        // rather than adding a weight trait that the named face can ignore.
        let weighted = UIFont.systemFont(ofSize: pointSize, weight: weight)
        let designs: [UIFontDescriptor.SystemDesign] = [.serif, .rounded, .monospaced, .default]
        for design in designs {
            guard let original = fontDescriptor.withDesign(design),
                  UIFont(descriptor: original, size: pointSize).fontName == fontName,
                  let descriptor = weighted.fontDescriptor.withDesign(design)
            else { continue }
            return UIFont(descriptor: descriptor, size: pointSize)
        }
        var attributes = fontDescriptor.fontAttributes
        var traits = attributes[.traits] as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        traits[.weight] = weight.rawValue
        attributes[.traits] = traits
        attributes[.name] = nil
        attributes[.face] = nil
        return UIFont(descriptor: UIFontDescriptor(fontAttributes: attributes), size: pointSize)
    }
}
