import SignedKit
import UIKit

@MainActor
enum ConfigurationViews {
    static func label(_ text: String, style: UIFont.TextStyle = .subheadline, weight: UIFont.Weight = .regular,
                      color: UIColor = PaperPalette.ink) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = PaperText.font(style, category: UITraitCollection.current.preferredContentSizeCategory, weight: weight)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        return label
    }

    /// Lets a label's text grow with the person's text size up to `largest` points and no further, for
    /// lines that stay above the scrolling content and would otherwise crowd it out.
    static func cap(_ label: UILabel, style: UIFont.TextStyle, weight: UIFont.Weight = .regular, largest: CGFloat) {
        label.adjustsFontForContentSizeCategory = false
        label.font = cappedFont(style, weight: weight, largest: largest, category: UITraitCollection.current.preferredContentSizeCategory)
        label.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: UILabel, _) in
            label.font = cappedFont(style, weight: weight, largest: largest, category: label.traitCollection.preferredContentSizeCategory)
        }
    }

    /// Gives a button's title a fixed size of at most `largest` points at the current text size.
    static func capTitle(_ button: UIButton, largest: CGFloat) {
        guard var appearance = button.configuration, let title = appearance.title else { return }
        let font = cappedFont(.body, weight: .regular, largest: largest, category: UITraitCollection.current.preferredContentSizeCategory)
        appearance.attributedTitle = AttributedString(NSAttributedString(string: title, attributes: [.font: font]))
        button.configuration = appearance
    }

    private static func cappedFont(_ style: UIFont.TextStyle, weight: UIFont.Weight, largest: CGFloat,
                                   category: UIContentSizeCategory) -> UIFont {
        let font = PaperText.font(style, category: category, weight: weight)
        return font.pointSize > largest ? font.withSize(largest) : font
    }

    static func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical, gap: CGFloat = 0) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.spacing = gap
        return stack
    }

    static func inset(_ view: UIView, _ edges: UIEdgeInsets) -> UIView {
        let wrap = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: edges.left),
            view.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -edges.right),
            view.topAnchor.constraint(equalTo: wrap.topAnchor, constant: edges.top),
            view.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -edges.bottom),
        ])
        return wrap
    }

    static func divider() -> UIView {
        let view = UIView()
        view.backgroundColor = PaperPalette.hairline
        view.heightAnchor.constraint(equalToConstant: 1 / 3).isActive = true
        return inset(view, .init(top: 0, left: 14, bottom: 0, right: 14))
    }

    static func card(_ rows: [UIView]) -> UIStackView {
        let body = stack(divided(rows))
        body.backgroundColor = PaperPalette.card
        body.layer.cornerRadius = 16
        body.clipsToBounds = true
        return body
    }

    static func divided(_ rows: [UIView]) -> [UIView] {
        rows.enumerated().flatMap { $0.offset == 0 ? [$0.element] : [divider(), $0.element] }
    }

    /// Keep surviving rows attached so an editor inside one can retain focus through a redraw.
    static func update(_ stack: UIStackView, with rows: [UIView]) {
        let keep = Set(rows)
        for view in stack.arrangedSubviews where !keep.contains(view) { view.removeFromSuperview() }
        for (index, view) in rows.enumerated() {
            if stack.arrangedSubviews.indices.contains(index), stack.arrangedSubviews[index] === view { continue }
            if view.superview === stack { stack.removeArrangedSubview(view) }
            stack.insertArrangedSubview(view, at: index)
        }
    }

    static func section(_ title: String, count: String? = nil, explanation: String? = nil, rows: [UIView]) -> UIView {
        let heading = label(title.inCapitals, style: .caption1, weight: .semibold, color: PaperPalette.inkSoft)
        heading.accessibilityLabel = title
        heading.accessibilityTraits.insert(.header)
        let header = stack([heading, UIView(), count.map { label($0, style: .caption1, color: PaperPalette.inkSoft) } ?? UIView()],
                           axis: .horizontal, gap: 8)
        header.alignment = .firstBaseline
        var parts: [UIView] = [header]
        if let explanation { parts.append(label(explanation, style: .footnote, color: PaperPalette.inkSoft)) }
        if !rows.isEmpty { parts.append(card(rows)) }
        return stack(parts, gap: 7)
    }

    /// A group of rows on one of the page's tabs: its heading with the count beside it, an optional control
    /// at the heading's end (under the heading at accessibility text sizes), then any views that open under
    /// the heading, a short hint, and the rows.
    static func group(_ title: String, count: String? = nil, accessory: UIView? = nil, hint: String? = nil,
                      below: [UIView] = [], rows: [UIView]) -> UIView {
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let text = [large ? title : title.inCapitals, count].compactMap { $0 }.joined(separator: "  ")
        let heading = label(text, style: .caption1, weight: .semibold, color: PaperPalette.inkSoft)
        heading.accessibilityLabel = [title, count].compactMap { $0 }.joined(separator: ", ")
        heading.accessibilityTraits.insert(.header)
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var parts: [UIView] = []
        if let accessory, !large {
            accessory.setContentHuggingPriority(.required, for: .horizontal)
            accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = stack([heading, accessory], axis: .horizontal, gap: 8)
            line.alignment = .center
            parts.append(line)
        } else {
            parts.append(heading)
            if let accessory { parts.append(accessory) }
        }
        parts += below
        if let hint { parts.append(label(hint, style: .footnote, color: PaperPalette.inkSoft)) }
        if !rows.isEmpty { parts.append(card(rows)) }
        return stack(parts, gap: 7)
    }

    /// A text button that opens or closes the views under a heading.
    static func disclosure(_ title: String, open: Bool, action: @escaping () -> Void) -> UIButton {
        let category = UITraitCollection.current.preferredContentSizeCategory
        var appearance = UIButton.Configuration.plain()
        appearance.attributedTitle = AttributedString(NSAttributedString(string: title, attributes: [
            .font: PaperText.font(.footnote, category: category, weight: .medium),
        ]))
        appearance.image = UIImage(systemName: open ? "chevron.up" : "chevron.down",
                                   withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small))
        appearance.imagePlacement = .trailing
        appearance.imagePadding = 4
        appearance.baseForegroundColor = PaperPalette.info
        appearance.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
        let button = UIButton(configuration: appearance, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = title
        button.accessibilityValue = open ? String(localized: .Configuration.makeupExpanded) : String(localized: .Configuration.makeupCollapsed)
        return button
    }

    static func paragraph(_ text: String, color: UIColor = PaperPalette.inkSoft) -> UIView {
        inset(label(text, style: .footnote, color: color), .init(top: 10, left: 14, bottom: 10, right: 14))
    }

    /// One row: a check box or lock on the left, the title with its lines, then the value and a chevron on
    /// the right. The check box edits on its own; the rest of the row opens the item. At accessibility text
    /// sizes the check box, value and chevron share one line above the full-width text.
    static func row(
        _ title: String?, lines: [String] = [], state: String? = nil, warning: String? = nil,
        checked: Bool? = nil, mark: TickList.Mark? = nil, round: Bool = false, locked: Bool = false, disabled: Bool = false,
        muted: Bool = false, value: String? = nil, tint: UIColor = PaperPalette.ink, showLock: Bool = false,
        isExpanded: Bool? = nil, toggle: (() -> Void)? = nil, open: (() -> Void)? = nil
    ) -> UIView {
        let main = stack([], gap: 3)
        if let title {
            main.addArrangedSubview(label(title, style: .subheadline, weight: .semibold, color: disabled ? PaperPalette.inkSoft : tint))
        }
        for line in lines where !line.isEmpty { main.addArrangedSubview(label(line, style: .footnote, color: PaperPalette.inkSoft)) }
        if let state { main.addArrangedSubview(label(state, style: .caption1, color: muted ? PaperPalette.brick : PaperPalette.inkSoft)) }
        if let warning { main.addArrangedSubview(label(warning, style: .footnote, color: PaperPalette.amber)) }
        let large = UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
        let control: UIButton? = if let mark = mark ?? checked.map({ $0 ? .on : .off }) {
            checkBox(title, mark: mark, round: round, locked: locked, disabled: disabled, toggle: toggle, top: !large)
        } else if showLock {
            checkBox(title, mark: .off, round: false, locked: true, disabled: disabled, toggle: nil, top: !large)
        } else {
            nil
        }
        let trailing = value.map { text in
            let trailing = label(text, style: .footnote, color: PaperPalette.inkSoft)
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            trailing.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            return trailing
        }
        let arrow = open.map { _ in
            // At accessibility sizes the chevron keeps a fixed size on the line above the text.
            let size = large ? UIImage.SymbolConfiguration(pointSize: 18) : UIImage.SymbolConfiguration(textStyle: .caption1)
            let arrow = UIImageView(image: UIImage(systemName: isExpanded == true ? "chevron.down" : "chevron.right", withConfiguration: size))
            arrow.contentMode = .center
            arrow.tintColor = PaperPalette.inkFaint
            arrow.setContentHuggingPriority(.required, for: .horizontal)
            arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
            return arrow
        }
        let description = ([title].compactMap { $0 } + lines + [state, warning].compactMap { $0 }).joined(separator: ", ")
        let spokenValue = value ?? isExpanded.map { String(localized: $0 ? .Configuration.makeupExpanded : .Configuration.makeupCollapsed) }
        if large, control != nil || trailing != nil || arrow != nil {
            return stacked(main, control: control, value: trailing, arrow: arrow, description: description, spokenValue: spokenValue, open: open)
        }

        var columns: [UIView] = control.map { [$0] } ?? []
        let info = stack([main], axis: .horizontal, gap: 8)
        info.alignment = .center
        if let trailing { info.addArrangedSubview(trailing) }
        if let arrow { info.addArrangedSubview(arrow) }
        let padded = inset(info, .init(top: 10, left: control == nil ? 14 : 0, bottom: 10, right: 14))
        if let open {
            let action = UIControl()
            padded.translatesAutoresizingMaskIntoConstraints = false
            padded.isUserInteractionEnabled = false
            action.addSubview(padded)
            NSLayoutConstraint.activate([
                action.leadingAnchor.constraint(equalTo: padded.leadingAnchor), action.trailingAnchor.constraint(equalTo: padded.trailingAnchor),
                action.topAnchor.constraint(equalTo: padded.topAnchor), action.bottomAnchor.constraint(equalTo: padded.bottomAnchor),
                action.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            describe(action, description, value: spokenValue, open: open)
            columns.append(action)
        } else {
            columns.append(padded)
        }
        let row = stack(columns, axis: .horizontal)
        row.alignment = .top
        return row
    }

    private static func checkBox(_ title: String?, mark: TickList.Mark, round: Bool, locked: Bool, disabled: Bool,
                                 toggle: (() -> Void)?, top: Bool) -> UIButton {
        let checked = mark.isTicked
        let symbol: String
        if locked { symbol = "lock.fill" }
        else if mark == .partly { symbol = round ? "circle" : "minus.square.fill" }
        else if round { symbol = checked ? "largecircle.fill.circle" : "circle" }
        else { symbol = checked ? "checkmark.square.fill" : "square" }
        let control = UIButton(type: .system)
        // At accessibility sizes the box keeps a fixed size on the line above the text.
        let size = top ? UIImage.SymbolConfiguration(textStyle: .subheadline) : UIImage.SymbolConfiguration(pointSize: 26)
        control.setImage(UIImage(systemName: symbol, withConfiguration: size), for: .normal)
        // Paler where the tick comes from the row that this one lies in.
        let amber = mark == .through ? PaperPalette.amber.withAlphaComponent(0.45) : PaperPalette.amber
        control.tintColor = mark != .off && !locked && !disabled ? amber : PaperPalette.inkFaint
        control.widthAnchor.constraint(equalToConstant: 44).isActive = true
        control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        if top {
            control.contentVerticalAlignment = .top
            control.contentEdgeInsets = UIEdgeInsets(top: 12, left: 0, bottom: 0, right: 0)
        }
        control.accessibilityLabel = title
        control.accessibilityValue = String(localized: locked ? .Configuration.makeupLocked : mark == .partly ? .Configuration.makeupBoxPartly
            : checked ? .Configuration.makeupBoxOn : .Configuration.makeupBoxOff)
        if checked { control.accessibilityTraits.insert(.selected) }
        if let toggle, !disabled, !locked { control.addAction(UIAction { _ in toggle() }, for: .touchUpInside) }
        else { control.isEnabled = false }
        return control
    }

    private static func describe(_ action: UIControl, _ description: String, value: String?, open: @escaping () -> Void) {
        action.isAccessibilityElement = true
        action.accessibilityTraits = .button
        action.accessibilityLabel = description
        action.accessibilityValue = value
        action.addAction(UIAction { _ in open() }, for: .touchUpInside)
    }

    /// The accessibility-size row. The whole row opens the item, while the check box above the text
    /// still takes its own taps.
    private static func stacked(_ main: UIStackView, control: UIButton?, value: UILabel?, arrow: UIImageView?,
                                description: String, spokenValue: String?, open: (() -> Void)?) -> UIView {
        let space = UIView()
        space.isUserInteractionEnabled = false
        let top = PassThroughStack(arrangedSubviews: [control, value, space, arrow].compactMap { $0 })
        top.axis = .horizontal
        top.spacing = 10
        top.alignment = .center
        main.isUserInteractionEnabled = false
        main.isLayoutMarginsRelativeArrangement = true
        main.directionalLayoutMargins = .init(top: 0, leading: control == nil ? 0 : 12, bottom: 0, trailing: 0)
        let column = PassThroughStack(arrangedSubviews: [top, main])
        column.axis = .vertical
        column.spacing = 6
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = .init(top: control == nil ? 10 : 2, leading: control == nil ? 14 : 4, bottom: 12, trailing: 14)
        column.translatesAutoresizingMaskIntoConstraints = false
        let row = UIView()
        if let open {
            let action = UIControl()
            action.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(action)
            NSLayoutConstraint.activate([
                action.leadingAnchor.constraint(equalTo: row.leadingAnchor), action.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                action.topAnchor.constraint(equalTo: row.topAnchor), action.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            ])
            describe(action, description, value: spokenValue, open: open)
            main.accessibilityElementsHidden = true
            value?.isAccessibilityElement = false
        }
        row.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: row.leadingAnchor), column.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            column.topAnchor.constraint(equalTo: row.topAnchor), column.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        return row
    }

    static func button(_ title: String, primary: Bool, enabled: Bool = true, symbol: String? = nil,
                       action: @escaping () -> Void) -> UIButton {
        var appearance = UIButton.Configuration.filled()
        appearance.title = title
        appearance.image = symbol.flatMap { UIImage(systemName: $0) }
        appearance.imagePadding = 6
        appearance.cornerStyle = .capsule
        appearance.baseBackgroundColor = primary ? PaperPalette.ink : PaperPalette.card
        appearance.baseForegroundColor = primary ? PaperPalette.paper : PaperPalette.ink
        appearance.contentInsets = .init(top: 8, leading: 14, bottom: 8, trailing: 14)
        let button = UIButton(configuration: appearance, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = VerificationWords.accessibilityLabel(for: title, symbol: symbol)
        button.isEnabled = enabled
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}

/// A stack laid over a row's open control. Touches on the stack itself reach the control behind it;
/// touches on its own buttons stay with them.
private final class PassThroughStack: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
