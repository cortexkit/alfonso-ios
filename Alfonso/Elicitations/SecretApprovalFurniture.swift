import UIKit

@MainActor enum SecretApprovalFurniture {
    typealias Palette = AgentPagePalette.UIColors

    static func secret(name: String, kind: String, savedKeyID: String? = nil, traits: UITraitCollection) -> UIView {
        let symbolFont = traits.preferredContentSizeCategory.isAccessibilityCategory ? ApprovalUI.scaledFont(.body, traits) : AskPageFonts.body
        let icon = AskPageUI.symbol("key.fill", font: symbolFont, color: Palette.amber)
        let name = ApprovalUI.selectable(name, AskPageFonts.option)
        let detail: UIView
        if let savedKeyID {
            // Show every character before the decision. Use the same literal
            // spelling and wrapping as a selector on a vault permission card.
            let words = VaultAccessCardPresentation.Words("\(kind): ", literal: .init(value: savedKeyID), expanded: true)
            let font = ApprovalUI.scaledFont(.footnote, traits)
            if let range = words.code {
                detail = VaultAccessLiteralLine(words, code: range, font: font, color: Palette.inkSoft, weight: .regular)
            } else {
                detail = ApprovalUI.text(words.text, font, Palette.inkSoft)
            }
        } else {
            detail = ApprovalUI.text(kind, AskPageFonts.meta, Palette.inkSoft)
        }
        let growth = max(0, symbolFont.pointSize - 17)
        let row = ApprovalIconRow(icon, content: ApprovalUI.column([name, detail], gap: 2), width: 14.6667 + growth * 1.0167,
                                  gap: 8, iconHeight: AskPageFonts.body.lineHeight)
        // The scaled symbol lands on a different baseline grid at 2× and 3×.
        let trailing = growth * (0.01 + 0.03 * max(0, traits.displayScale - 2))
        return ApprovalOffsetRow(row, top: 1.6667 + growth * 0.78, bottom: trailing)
    }

    static func scope(_ details: [SecretScopeDetail], traits: UITraitCollection) -> UIView {
        let metrics = UIFontMetrics(forTextStyle: .subheadline)
        let iconWidth = metrics.scaledValue(for: 18, compatibleWith: traits)
        let gap = metrics.scaledValue(for: 8, compatibleWith: traits)
        let rows = details.map { detail -> UIView in
            @MainActor func line(_ text: String) -> UIView {
                let label = ApprovalUI.text(text, AskPageFonts.body, Palette.inkSoft)
                guard let symbol = detail.systemImage else { return label }
                let icon = ScopeSymbol(symbol)
                return ApprovalIconRow(icon, content: label, width: iconWidth, gap: gap,
                                       iconHeight: icon.image?.size.height, fitIcon: true)
            }
            switch detail {
            case let .destination(text, explanation):
                let line = line(text)
                guard let explanation else { return line }
                let note = ApprovalUI.text(explanation, ApprovalUI.scaledFont(.footnote, traits), Palette.inkSoft)
                let indented = AskPageColumn([.init(view: note, fillsWidth: false)],
                    padding: .init(top: 0, left: iconWidth + gap, bottom: 0, right: 0))
                return ApprovalUI.column([line, indented], gap: 3)
            case let .location(text):
                return AskPageColumn([.init(view: line(text), before: 4, fillsWidth: false)])
            case let .methods(text), let .program(text), let .unreadable(text):
                return line(text)
            }
        }
        return ApprovalUI.column(rows, gap: 8)
    }

    static func warning(_ text: String) -> UIView { ApprovalUI.padded(ApprovalUI.warning(text), horizontally: 4) }

    static func unconfirmed() -> UIView {
        ApprovalUI.padded(ApprovalUI.column([
            AskPageUI.caption(SecretUseCard.unconfirmedTitle, symbol: "questionmark.circle", font: AskPageFonts.action, color: Palette.brick),
            ApprovalUI.text(SecretUseCard.unconfirmedDetail, AskPageFonts.body, Palette.inkSoft),
        ], gap: 6), horizontally: 4)
    }

    static func heldApproval(_ computer: String?) -> UIView {
        ApprovalUI.padded(ApprovalUI.text(String(localized: .Elicitations.approvalHeld(computer: computer.map(SecretsViewModel.capitalized))),
                                          AskPageFonts.body, Palette.inkSoft), horizontally: 4)
    }

    static func statusProgress(_ text: String) -> UIView { ApprovalUI.padded(ApprovalUI.progress(text), horizontally: 4) }

    static func hold(_ hold: RemotePairingVaultHold, fingerprint: String?) -> UIView {
        var lines: [UIView] = [ApprovalUI.selectable(hold.text, AskPageFonts.body, Palette.inkSoft)]
        if let fingerprint {
            let code = ApprovalUI.selectable(RemotePairingVaultHold.command(fingerprint: fingerprint),
                .monospacedSystemFont(ofSize: AskPageFonts.body.pointSize, weight: .regular))
            lines.append(AskPageCard(code, radius: 10, fill: Palette.paper, inset: 10))
        }
        return ApprovalUI.padded(ApprovalUI.column(lines, gap: 8), horizontally: 4)
    }
}

private final class ScopeSymbol: UIImageView {
    init(_ symbol: String) {
        super.init(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: AskPageFonts.body)))
        tintColor = ApprovalUI.Palette.inkSoft
        contentMode = .center
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = symbol
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var accessibilityIdentifier: String? {
        get { nil }
        set { super.accessibilityIdentifier = newValue }
    }

    override var accessibilityFrame: CGRect {
        get {
            let glyph = bounds.insetBy(dx: 1.33, dy: 1).offsetBy(dx: 0.16, dy: 0.5)
            return UIAccessibility.convertToScreenCoordinates(glyph, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}

final class ApprovalIconRow: UIView {
    private let icon: UIView
    private let content: UIView
    private let width: CGFloat
    private let gap: CGFloat
    private let iconHeight: CGFloat
    private let centered: Bool
    private let fitIcon: Bool

    init(_ icon: UIView, content: UIView, width: CGFloat, gap: CGFloat, iconHeight: CGFloat? = nil,
         centered: Bool = false, fitIcon: Bool = false) {
        self.icon = icon
        self.content = content
        self.width = width
        self.gap = gap
        self.iconHeight = iconHeight ?? width
        self.centered = centered
        self.fitIcon = fitIcon
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = content.sizeThatFits(CGSize(width: max(0, size.width - width - gap), height: size.height))
        return CGSize(width: width + gap + fitted.width, height: max(iconHeight, fitted.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let available = max(0, bounds.width - width - gap)
        let fit = content.sizeThatFits(CGSize(width: available, height: CGFloat.greatestFiniteMagnitude))
        let symbol = fitIcon ? icon.sizeThatFits(CGSize(width: width, height: iconHeight)) : CGSize(width: width, height: iconHeight)
        icon.frame = CGRect(x: (width - symbol.width) / 2, y: (centered || fitIcon) ? (bounds.height - symbol.height) / 2 : 0,
                            width: symbol.width, height: symbol.height)
        content.frame = CGRect(x: width + gap, y: centered ? (bounds.height - fit.height) / 2 : 0,
                               width: content is UILabel ? min(available, fit.width) : available, height: fit.height)
    }
}

/// Holds the label and the native switch at their measured widths.
final class ApprovalToggle: UIControl {
    private let label: UILabel
    private let toggle = RowSwitch()

    init(_ title: String, on: Bool, changed: @escaping (Bool) -> Void) {
        label = ApprovalUI.text(title, AskPageFonts.action)
        super.init(frame: .zero)
        label.isAccessibilityElement = false
        toggle.accessibilityLabel = title
        toggle.onTintColor = ApprovalUI.Palette.amber
        toggle.isOn = on
        toggle.addAction(UIAction { [weak toggle] _ in
            if let toggle { changed(toggle.isOn) }
        }, for: .valueChanged)
        addAction(UIAction { [weak toggle] _ in
            guard let toggle else { return }
            toggle.setOn(!toggle.isOn, animated: true)
            changed(toggle.isOn)
        }, for: .touchUpInside)
        addSubview(label)
        addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let control = toggle.sizeThatFits(size)
        let title = label.sizeThatFits(CGSize(width: max(0, size.width - control.width - 8), height: size.height))
        return CGSize(width: size.width, height: max(control.height, title.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let control = toggle.sizeThatFits(bounds.size)
        toggle.frame = CGRect(x: bounds.width - control.width, y: (bounds.height - control.height) / 2,
                              width: control.width, height: control.height)
        label.frame = CGRect(x: 0, y: 0, width: max(0, toggle.frame.minX - 8), height: bounds.height)
    }

    private final class RowSwitch: UISwitch {
        override var accessibilityFrame: CGRect {
            get {
                guard let superview else { return super.accessibilityFrame }
                return UIAccessibility.convertToScreenCoordinates(superview.bounds, in: superview)
            }
            set { super.accessibilityFrame = newValue }
        }
    }
}
