import UIKit

/// A quiet unread count or a count of mentions that need the reader's attention.
package final class PaperCountPill: UILabel {
    package enum Kind { case unread, mentions }
    private static let padding = CGSize(width: 7, height: 3)

    package init(count: Int, kind: Kind) {
        super.init(frame: .zero)
        text = Self.text(for: count, kind: kind)
        font = Self.font
        textAlignment = .center
        textColor = kind == .mentions ? PaperPalette.onAmber : PaperPalette.inkSoft
        backgroundColor = kind == .mentions ? PaperPalette.amber : PaperPalette.bubble
        accessibilityLabel = kind == .mentions
            ? String(localized: .Shared.countMentions(count: count)) : String(localized: .Shared.countUnread(count: count))
        isHidden = count <= 0
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    private static var font: UIFont { PaperText.font(12, weight: .bold, design: .rounded, monoDigits: true) }

    private static func text(for count: Int, kind: Kind) -> String {
        (kind == .mentions ? "@" : "") + (count > 99 ? "99+" : "\(count)")
    }

    package static func height(for count: Int, category _: UIContentSizeCategory) -> CGFloat {
        count > 0 ? PaperText.lineHeight(font) + 2 * padding.height : 0
    }

    package override var intrinsicContentSize: CGSize {
        guard !isHidden else { return .zero }
        let size = PaperText.size(text ?? "", font: Self.font, width: .greatestFiniteMagnitude)
        return CGSize(width: size.width + 2 * Self.padding.width, height: size.height + 2 * Self.padding.height)
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}

package final class PaperChip: UIControl {
    package let title: String
    private let color: UIColor
    private let label: UILabel
    private static let insets = CGSize(width: 14, height: 8)

    package init(_ title: String, selected: Bool = false, color: UIColor = PaperPalette.ink, action: @escaping () -> Void) {
        self.title = title
        self.color = color
        label = PaperText.label(title)
        super.init(frame: .zero)
        label.numberOfLines = 1
        label.textAlignment = .center
        label.isAccessibilityElement = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = title
        addAction(UIAction { _ in action() }, for: .touchUpInside)
        isSelected = selected
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refresh() }
        refresh()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    private static func font(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)
    }

    package static func border(selected: Bool, color: UIColor) -> PaperBorder {
        selected ? PaperBorder(width: 1, color: color.withAlphaComponent(0.4)) : .hairline
    }

    package static func size(for title: String, width: CGFloat, category: UIContentSizeCategory) -> CGSize {
        let size = PaperText.size(title, font: font(category), width: width - 2 * insets.width, wraps: false)
        return CGSize(width: min(width, size.width + 2 * insets.width), height: size.height + 2 * insets.height)
    }

    package static func height(for title: String, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        size(for: title, width: width, category: category).height
    }

    package override var intrinsicContentSize: CGSize {
        Self.size(for: title, width: .greatestFiniteMagnitude, category: traitCollection.preferredContentSizeCategory)
    }

    package override var isSelected: Bool { didSet { refresh() } }

    private func refresh() {
        backgroundColor = isSelected ? color.withAlphaComponent(0.14) : PaperPalette.card
        label.textColor = isSelected ? color : PaperPalette.inkSoft
        accessibilityTraits = isSelected ? [.button, .selected] : .button
        Self.border(selected: isSelected, color: color).apply(to: layer, traits: traitCollection)
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        label.font = Self.font(traitCollection.preferredContentSizeCategory)
        label.frame = bounds.insetBy(dx: Self.insets.width, dy: Self.insets.height)
    }

    package override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

package final class PaperChipGroup: UIView {
    private let chips: [PaperChip]
    package static let spacing: CGFloat = 8

    package init(label: String, chips: [PaperChip]) {
        self.chips = chips
        super.init(frame: .zero)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = label
        chips.forEach(addSubview)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func height(titles: [String], width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        frames(titles: titles, width: width, category: category).last?.maxY ?? 0
    }

    private static func frames(titles: [String], width: CGFloat, category: UIContentSizeCategory) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0
        return titles.map { title in
            let size = PaperChip.size(for: title, width: width, category: category)
            if x > 0, x + size.width > width { x = 0; y += size.height + spacing }
            defer { x += size.width + spacing }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let frames = Self.frames(titles: chips.map(\.title), width: bounds.width, category: traitCollection.preferredContentSizeCategory)
        for (chip, frame) in zip(chips, frames) { chip.frame = frame }
    }
}
