import UIKit

/// An app action in the paper sheet's capsule style.
package final class PaperButton: UIControl {
    /// `stop` is filled with red, for the one press that ends something for good.
    package enum Kind { case primary, quiet, danger, stop }

    package struct Style {
        package var kind: Kind = .quiet
        package var compact = false
        package var horizontal: CGFloat { compact ? 12 : 18 }
        package var vertical: CGFloat { compact ? 6 : 12 }
        package var border: PaperBorder? {
            switch kind {
            case .primary, .stop: nil
            case .quiet: PaperBorder(width: 1, color: PaperPalette.inkFaint.withAlphaComponent(0.6))
            case .danger: PaperBorder(width: 1, color: PaperPalette.brick.withAlphaComponent(0.45))
            }
        }
        package var ink: UIColor {
            switch kind {
            case .primary: PaperPalette.paper
            case .quiet: PaperPalette.ink
            case .danger: PaperPalette.brick
            case .stop: PaperPalette.onAmber
            }
        }
        package var ground: UIColor {
            switch kind {
            case .primary: PaperPalette.ink
            case .quiet, .danger: PaperPalette.card
            case .stop: PaperPalette.brick
            }
        }

        package init(kind: Kind = .quiet, compact: Bool = false) {
            self.kind = kind
            self.compact = compact
        }
    }

    package var title: String {
        didSet {
            guard title != oldValue else { return }
            text.text = title
            updateAccessibilityLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// A quiet second line below the title that says what the press means. A button with an icon has none.
    package var note: String? {
        didSet {
            guard note != oldValue else { return }
            noteText.text = note
            noteText.isHidden = note == nil
            updateAccessibilityLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    package let symbol: String?
    package let iconOnly: Bool
    package let style: Style
    private let text: UILabel
    private let noteText: UILabel
    private let icon = UIImageView()
    private var spinner: UIActivityIndicatorView?
    /// What the button has started is under way: it shows a spinner, stays strong, and can't be pressed again.
    package var isWorking = false {
        didSet {
            guard isWorking != oldValue else { return }
            spinner?.removeFromSuperview()
            spinner = nil
            if isWorking {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.color = style.ink
                spinner.isAccessibilityElement = false
                spinner.startAnimating()
                addSubview(spinner)
                self.spinner = spinner
            }
            isUserInteractionEnabled = !isWorking
            refreshState()
            setNeedsLayout()
        }
    }
    private var fixedIconSide: CGFloat? { iconOnly ? 20 : nil }

    package init(_ title: String, symbol: String? = nil, iconOnly: Bool = false, style: Style = .init(),
         action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.iconOnly = iconOnly
        self.style = style
        text = PaperText.label(title, color: style.ink)
        noteText = PaperText.label("", color: style.ink.withAlphaComponent(0.72))
        super.init(frame: .zero)
        noteText.textAlignment = .center
        noteText.isAccessibilityElement = false
        noteText.isHidden = true
        text.textAlignment = .center
        text.isAccessibilityElement = false
        icon.tintColor = style.ink
        icon.contentMode = .center
        if !iconOnly { addSubview(text); addSubview(noteText) }
        if symbol != nil { addSubview(icon) }
        backgroundColor = style.ground
        isAccessibilityElement = true
        updateAccessibilityLabel()
        accessibilityTraits = .button
        addAction(UIAction { _ in action() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
        refreshEdge()
    }

    private func updateAccessibilityLabel() {
        let action = VerificationWords.accessibilityLabel(for: title, symbol: symbol)
        accessibilityLabel = [action, note].compactMap(\.self).joined(separator: ", ")
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package static func font(_ category: UIContentSizeCategory, style: Style) -> UIFont {
        PaperText.font(style.compact ? .footnote : .subheadline, category: category, weight: .semibold, design: .rounded)
    }

    package static func size(for title: String, width: CGFloat, category: UIContentSizeCategory, style: Style = .init(),
                     symbol: String? = nil, iconOnly: Bool = false) -> CGSize {
        let font = font(category, style: style)
        let icon = iconSize(symbol, font: font, fixedSide: iconOnly ? 20 : nil)
        let gap: CGFloat = iconOnly || symbol == nil ? 0 : 6
        let measured = iconOnly ? .zero : PaperText.size(title, font: font, width: width - 2 * style.horizontal - icon.width - gap)
        return CGSize(width: min(width, measured.width + icon.width + gap + 2 * style.horizontal),
                      height: max(measured.height, icon.height) + 2 * style.vertical)
    }

    package static func height(for title: String, width: CGFloat, category: UIContentSizeCategory, style: Style = .init(),
                       symbol: String? = nil, iconOnly: Bool = false) -> CGFloat {
        size(for: title, width: width, category: category, style: style, symbol: symbol, iconOnly: iconOnly).height
    }

    private static func noteFont(_ category: UIContentSizeCategory) -> UIFont { PaperText.font(.caption1, category: category) }

    private func noteSize(width: CGFloat, category: UIContentSizeCategory) -> CGSize {
        guard let note else { return .zero }
        return PaperText.size(note, font: Self.noteFont(category), width: width - 2 * style.horizontal)
    }

    private static func iconSize(_ symbol: String?, font: UIFont, fixedSide: CGFloat?) -> CGSize {
        if let fixedSide { return CGSize(width: fixedSide, height: fixedSide) }
        guard let symbol else { return .zero }
        return UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))?.size ?? .zero
    }

    package func measuredSize(width: CGFloat, category: UIContentSizeCategory) -> CGSize {
        let own = Self.size(for: title, width: width, category: category, style: style, symbol: symbol, iconOnly: iconOnly)
        let below = noteSize(width: width, category: category)
        return CGSize(width: max(own.width, min(width, below.width + 2 * style.horizontal)), height: own.height + below.height)
    }

    package override var intrinsicContentSize: CGSize {
        measuredSize(width: .greatestFiniteMagnitude, category: traitCollection.preferredContentSizeCategory)
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        // Two lines of words in a full capsule would touch its ends.
        layer.cornerRadius = min(bounds.width, bounds.height, note == nil ? .infinity : 52) / 2
        let category = traitCollection.preferredContentSizeCategory
        let font = Self.font(category, style: style)
        let below = noteSize(width: bounds.width, category: category)
        text.font = font
        let iconSize = Self.iconSize(symbol, font: font, fixedSide: fixedIconSide)
        let gap: CGFloat = iconOnly || symbol == nil ? 0 : 6
        let size = iconOnly ? .zero : PaperText.size(title, font: font, width: bounds.width - 2 * style.horizontal - iconSize.width - gap)
        let width = size.width + iconSize.width + gap
        let x = bounds.midX - width / 2
        if let symbol {
            let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
            // Text grows with the font. An icon-only capsule keeps its box,
            // so shrink oversized symbols without enlarging smaller ones.
            if iconOnly, let image {
                icon.contentMode = image.size.width > iconSize.width || image.size.height > iconSize.height
                    ? .scaleAspectFit : .center
            }
            icon.image = image
            icon.frame = CGRect(x: x, y: bounds.midY - iconSize.height / 2, width: iconSize.width, height: iconSize.height)
        }
        let drawingWidth = PaperText.drawingWidth(size.width, scale: traitCollection.displayScale)
        text.frame = CGRect(x: x + iconSize.width + gap - (drawingWidth - size.width) / 2,
            y: bounds.midY - (size.height + below.height) / 2, width: drawingWidth, height: size.height)
        if note != nil {
            noteText.font = Self.noteFont(category)
            noteText.frame = CGRect(x: style.horizontal, y: text.frame.maxY, width: bounds.width - 2 * style.horizontal, height: below.height)
        }
        if let spinner {
            // As tall as a line, so the button needs no more room than with its words alone.
            let side = min(20, PaperText.lineHeight(font))
            spinner.transform = CGAffineTransform(scaleX: side / 20, y: side / 20)
            let room = side + 6
            text.frame.origin.x += min(room / 2, max(0, bounds.width - style.horizontal - text.frame.maxX))
            spinner.center = CGPoint(x: text.frame.minX - 6 - side / 2, y: bounds.midY)
        }
    }

    private func refreshEdge() { style.border?.apply(to: layer, traits: traitCollection) }

    package override var isHighlighted: Bool { didSet { refreshState() } }
    package override var isEnabled: Bool { didSet { refreshState() } }

    private func refreshState() {
        alpha = isEnabled ? (isHighlighted ? 0.65 : 1) : 0.35
        if isEnabled, !isWorking { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) }
    }

    package override func accessibilityActivate() -> Bool {
        guard isEnabled, !isWorking else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}
