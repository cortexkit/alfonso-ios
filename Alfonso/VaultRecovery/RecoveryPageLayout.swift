import UIKit

@MainActor
enum RecoveryPageLayout {
    static func button(_ title: String, symbol: String? = nil, width: CGFloat, category: UIContentSizeCategory,
                       action: @escaping () -> Void) -> MenuBox {
        let style = PaperButton.Style(kind: .primary)
        let height = max(44, PaperButton.size(for: title, width: width, category: category, style: style, symbol: symbol).height)
        return MenuBox(size: CGSize(width: width, height: height)) { PaperButton(title, symbol: symbol, style: style, action: action) }
    }

    static func note(_ text: String, symbol: String, width: CGFloat, category: UIContentSizeCategory,
                     style: PaperSurface.Style? = nil) -> MenuBox {
        let inset: CGFloat = style == nil ? 0 : 14
        let inner = width - 2 * inset
        let font = PaperText.font(.footnote, category: category, weight: .semibold)
        let mark = MenuBox.icon(symbol, size: font.pointSize, weight: .semibold, color: PaperPalette.warning)
        let label = SettingsRows.text(text, font: font, color: PaperPalette.ink, width: inner - mark.size.width - 9)
        let row = MenuBox.positioned([(mark, .zero), (label, CGPoint(x: mark.size.width + 9, y: 0))],
                                     width: inner, height: max(mark.size.height, label.size.height))
        return style.map { row.inset(x: inset, top: 12, bottom: 12, width: width).card($0) } ?? row
    }

    static func shortKeyID(_ id: Data) -> String {
        let hex = id.prefix(4).map { String(format: "%02x", $0) }
        return "\(hex.prefix(2).joined()) \(hex.dropFirst(2).joined())"
    }
}
