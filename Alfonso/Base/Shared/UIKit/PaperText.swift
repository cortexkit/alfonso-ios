import UIKit

/// Fonts and measurement used by the paper views. Fixed styles stay fixed;
/// semantic styles use the category of the view being measured, not the device setting.
@MainActor
package enum PaperText {
    package nonisolated static func font(_ size: CGFloat, weight: UIFont.Weight = .regular,
                     design: UIFontDescriptor.SystemDesign = .default, monoDigits: Bool = false) -> UIFont {
        let font = monoDigits ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                              : UIFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? font
    }

    package nonisolated static func font(_ style: UIFont.TextStyle, category: UIContentSizeCategory,
                     weight: UIFont.Weight = .regular, design: UIFontDescriptor.SystemDesign = .default) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
        return font(size, weight: weight, design: design)
    }

    package nonisolated static func attributes(font: UIFont, tracking: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        tracking == 0 ? [.font: font] : [.font: font, .kern: tracking]
    }

    package nonisolated static func size(_ text: String, font: UIFont, width: CGFloat, tracking: CGFloat = 0,
                     wraps: Bool = true) -> CGSize {
        let width = max(1, width)
        let attributes = attributes(font: font, tracking: tracking)
        let natural = (text as NSString).size(withAttributes: attributes)
        guard wraps && (natural.width > width || text.contains("\n")) else {
            return CGSize(width: min(width, natural.width), height: lineHeight(font))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        var wrapping = attributes
        wrapping[.paragraphStyle] = paragraph
        let rect = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: wrapping,
                                                   context: nil)
        // The label's frame encloses its longest drawn line, not all the width
        // it was offered. Round up so that line still fits when drawn.
        let drawnWidth = min(width, (rect.width * 3).rounded(.up) / 3)
        return CGSize(width: drawnWidth, height: max(lineHeight(font), rect.height))
    }

    package nonisolated static func lineHeight(_ font: UIFont) -> CGFloat { (font.lineHeight * 3).rounded() / 3 }

    /// A natural text measurement can sit between pixels. Rounding it to
    /// the nearest pixel can take space away from the last glyph.
    package static func drawingWidth(_ width: CGFloat, scale: CGFloat = UITraitCollection.current.displayScale) -> CGFloat {
        let scale = max(1, scale)
        return ceil(width * scale - 0.00001) / scale
    }

    package static func label(_ text: String, color: UIColor = PaperPalette.ink, header: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.numberOfLines = 0
        if header { label.accessibilityTraits.insert(.header) }
        return label
    }
}

/// A quiet label above a section, fixed on the agent and share pages, semantic on Secrets.
package final class PaperSectionHeader: UILabel {
    package let scales: Bool
    private let title: String
    package static let tracking: CGFloat = 1.1

    package init(_ title: String, scales: Bool = false) {
        self.title = title
        self.scales = scales
        super.init(frame: .zero)
        textColor = PaperPalette.inkSoft
        numberOfLines = 0
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.refresh() }
        refresh()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func font(_ category: UIContentSizeCategory, scales: Bool) -> UIFont {
        scales ? PaperText.font(.caption1, category: category, weight: .bold, design: .rounded)
               : PaperText.font(12, weight: .bold, design: .rounded)
    }

    package static func size(for title: String, width: CGFloat, category: UIContentSizeCategory, scales: Bool = false) -> CGSize {
        PaperText.size(title, font: font(category, scales: scales), width: width, tracking: tracking)
    }

    package static func height(for title: String, width: CGFloat, category: UIContentSizeCategory, scales: Bool = false) -> CGFloat {
        size(for: title, width: width, category: category, scales: scales).height
    }

    private func refresh() {
        attributedText = NSAttributedString(string: title, attributes: PaperText.attributes(
            font: Self.font(traitCollection.preferredContentSizeCategory, scales: scales), tracking: Self.tracking))
        invalidateIntrinsicContentSize()
    }
}

/// The inline empty state used by lists with a search field or a share preview above them.
package final class PaperEmptyState: UIView {
    package let label: UILabel
    package let message: String
    package static let topPadding: CGFloat = 12

    package init(message: String) {
        self.message = message
        label = PaperText.label(message, color: PaperPalette.inkSoft)
        super.init(frame: .zero)
        addSubview(label)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func height(for message: String, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        topPadding + PaperText.size(message, font: PaperText.font(.subheadline, category: category), width: width).height
    }

    package override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(for: message, width: size.width,
                                                       category: traitCollection.preferredContentSizeCategory))
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let font = PaperText.font(.subheadline, category: traitCollection.preferredContentSizeCategory)
        let size = PaperText.size(message, font: font, width: bounds.width)
        label.font = font
        label.frame = CGRect(x: (bounds.width - size.width) / 2, y: Self.topPadding, width: size.width, height: size.height)
    }
}
