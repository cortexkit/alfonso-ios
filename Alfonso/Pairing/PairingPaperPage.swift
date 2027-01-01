import UIKit

@MainActor
struct PairingPaperMenu {
    static let inset: CGFloat = 16
    static let gap: CGFloat = 10
    static let iconGap: CGFloat = 8
    static let detailGap: CGFloat = 4
    let width: CGFloat
    let category: UIContentSizeCategory

    var inner: CGFloat { max(1, width - 2 * Self.inset) }
    var bodyFont: UIFont { scaled(AskPageProse.body.font, .subheadline) }
    var metaFont: UIFont { scaled(MenuFurnitureLayout.meta, .footnote) }

    func scaled(_ font: UIFont, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: font,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    func body(_ text: String, color: UIColor = PaperPalette.ink, width: CGFloat? = nil) -> MenuBox {
        .text(text, bodyFont, color, width: width ?? inner)
    }

    func meta(_ text: String, width: CGFloat? = nil) -> MenuBox {
        .text(text, metaFont, PaperPalette.inkSoft, width: width ?? inner)
    }

    func section(_ title: String, afterFootnote: Bool = false) -> MenuBox {
        let label = MenuBox.section(title, width: width, category: category, scales: category.isAccessibilityCategory, header: true)
        return afterFootnote ? label.inset(top: 14) : label
    }

    func row(_ content: MenuBox) -> MenuBox {
        content.inset(x: Self.inset, top: Self.inset, bottom: Self.inset, width: width)
    }

    func card(_ rows: [MenuBox], retainRows: Bool = false) -> MenuBox {
        let rule = MenuFurnitureLayout.rule(inner).inset(x: Self.inset, width: width)
        let separated = rows.enumerated().flatMap { index, row in index == 0 ? [row] : [rule, row] }
        let style = PaperSurface.Style.warm(radius: 18)
        if retainRows { return .scrollGroup(separated, width: width, top: 0, style: style) }
        return .column(separated, gap: 0, width: width).card(style)
    }

    func button(_ title: String, _ kind: PaperButton.Kind, width: CGFloat? = nil, enabled: Bool = true,
                action: @escaping () -> Void) -> MenuBox {
        let width = width ?? self.width
        let style = PaperButton.Style(kind: kind)
        let height = PaperButton.size(for: title, width: width, category: category, style: style).height
        return MenuBox(size: CGSize(width: width, height: height)) {
            let button = PaperButton(title, style: style, action: action)
            button.isEnabled = enabled
            return button
        }
    }

    func advance(_ boxes: [MenuBox], _ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> [MenuBox] {
        boxes + [button(title, .primary, enabled: enabled, action: action).inset(top: 10)]
    }

    func footnote(_ text: String) -> MenuBox { meta(text).inset(x: Self.inset, width: width) }

    /// Quiet text that does something, large enough for a finger.
    func link(_ title: String, enabled: Bool = true, font: UIFont? = nil, color: UIColor = PaperPalette.info,
              width: CGFloat? = nil, action: @escaping () -> Void) -> MenuBox {
        let text = MenuBox.text(title, font ?? metaFont, color, width: width ?? inner)
        let vertical = max(6, ceil((44 - text.size.height) / 2))
        return text.inset(x: Self.inset, top: vertical, bottom: vertical).action(title, enabled: enabled, perform: action)
    }

    func chevron(_ symbol: String = "chevron.right", color: UIColor = PaperPalette.inkFaint) -> MenuBox {
        .icon(symbol, size: 13, weight: .semibold, color: color)
    }

    func trailing(_ content: MenuBox, _ accessory: MenuBox) -> MenuBox {
        let height = max(content.size.height, accessory.size.height)
        return .positioned([(content, CGPoint(x: 0, y: (height - content.size.height) / 2)),
                            (accessory, CGPoint(x: inner - accessory.size.width, y: (height - accessory.size.height) / 2))],
                           width: inner, height: height)
    }

    func status(_ text: String, symbol: String, color: UIColor, textColor: UIColor? = nil,
                symbolSize: CGFloat = 15) -> MenuBox {
        let icon = MenuBox.icon(symbol, size: symbolSize, color: color)
        return row(.line([icon, body(text, color: textColor ?? color, width: inner - icon.size.width - Self.iconGap)],
                         gap: Self.iconGap))
    }

    func working(_ title: String, width: CGFloat? = nil) -> MenuBox {
        let icon = MenuBox.spinner(category: category)
        return .line([icon, body(title, color: PaperPalette.inkSoft, width: (width ?? inner) - icon.size.width - Self.iconGap)],
                     gap: Self.iconGap)
    }

    func command(_ copy: String, width: CGFloat? = nil) -> MenuBox {
        let limit = width ?? inner
        let mono = PaperText.font(.caption1, category: category, design: .monospaced)
        let command = PairingCommand.shown(font: mono, width: limit)
        return pairingAttributedText(copy.replacingOccurrences(of: PairingCommand.text, with: command),
            accessibilityLabel: copy, highlighted: [command], font: metaFont, monoFont: mono, color: PaperPalette.inkSoft,
            highlightColor: PaperPalette.ink, width: limit)
    }
}

extension PairingPaperMenu {
    /// How a computer shows its code, with what stands on its screen in bold. Without such names it's the text with the command.
    func instructions(_ copy: String, names: [String]) -> MenuBox {
        guard !names.isEmpty else { return command(copy) }
        let bold = metaFont.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? metaFont
        return pairingAttributedText(copy, highlighted: names, font: metaFont, monoFont: bold,
                                     color: PaperPalette.inkSoft, highlightColor: PaperPalette.ink, width: inner)
    }
}

/// The command that shows a computer's pairing code.
enum PairingCommand {
    static let text = "ck callosum pair --qr"

    /// How a person gets a computer's pairing code. Alfonso shows it there; the
    /// command is for a computer without the app.
    static let instructions = String(localized: .Pairing.scanInstructions(command: text))

    /// The command for the screen only. It stays on one line where that fits. At
    /// the largest text sizes it breaks between its words, never inside `--qr`,
    /// which somebody would type as two.
    static func shown(font: UIFont, width: CGFloat) -> String {
        shown(text, font: font, width: width)
    }

    /// The same rule for a longer command with the same flags (`--attest` and a
    /// fingerprint): hyphens are non-breaking, spaces are non-breaking only when
    /// the whole command fits on one line, and otherwise it wraps between words.
    /// A word wider than `width` (a long fingerprint) still wraps at the line edge.
    static func shown(_ text: String, font: UIFont, width: CGFloat) -> String {
        let words = text.replacingOccurrences(of: "-", with: "\u{2011}")
        let whole = words.replacingOccurrences(of: " ", with: "\u{00A0}")
        return ceil((whole as NSString).size(withAttributes: [.font: font]).width) <= width ? whole : words
    }
}

@MainActor
func pairingAttributedText(_ text: String, accessibilityLabel: String? = nil, highlighted: [String], font: UIFont,
                           monoFont: UIFont, color: UIColor, highlightColor: UIColor, width: CGFloat) -> MenuBox {
    let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    for piece in highlighted {
        let range = (text as NSString).range(of: piece)
        if range.location != NSNotFound {
            attributed.addAttributes([.font: monoFont, .foregroundColor: highlightColor], range: range)
        }
    }
    let height = ceil(attributed.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    return MenuBox(size: CGSize(width: width, height: height)) {
        let label = UILabel()
        label.numberOfLines = 0
        label.attributedText = attributed
        label.isAccessibilityElement = true
        label.accessibilityLabel = accessibilityLabel ?? text
        return label
    }
}

@MainActor
class PairingPaperPage: MenuScrollPage {
    let barTitle: String

    init(title: String) {
        barTitle = title
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { PairingPaperMenu.inset }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 12 }

    func readingGroup(for element: UIView) -> Int { 0 }

    override func refresh() {
        super.refresh()
        orderPairingAccessibility(in: scroll, by: readingGroup)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = PairingPaperMenu.gap
        setBar(barTitle)
        if let bar = view.subviews.compactMap({ $0 as? PaperPageTopBar }).first {
            bar.backIsHidden = true
            for title in bar.subviews.compactMap({ $0 as? UILabel }) { title.accessibilityTraits = .header }
            view.accessibilityElements = [scroll, bar]
        }
    }
}

/// List rows precede section headings and footnotes in the setup flow's reading order.
@MainActor
func orderPairingAccessibility(in container: UIView, by group: (UIView) -> Int) {
    guard let elements = container.accessibilityElements as? [UIView] else { return }
    let grouped = elements.enumerated().map { ($0.offset, group($0.element), $0.element) }
    container.accessibilityElements = grouped.sorted {
        $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1
    }.map { $0.2 }
}

@MainActor
func firstPairingLabel(in view: UIView) -> String? {
    guard !view.isHidden, !view.accessibilityElementsHidden else { return nil }
    if view.isAccessibilityElement { return view.accessibilityLabel }
    let children = (view.accessibilityElements as? [UIView]) ?? view.subviews
    return children.lazy.compactMap { firstPairingLabel(in: $0) }.first
}
