import UIKit

extension FlowBrowserLayout {
    func keyNeed(_ need: FlowKeyNeed, computer: String, open: (() -> Void)?) -> MenuBox {
        let providerName = ProviderNames.byID[need.provider] ?? need.provider
        let title = need.name.utf8.elementsEqual(need.provider.utf8) ? providerName : "\(providerName) · \(need.name)"
        let inside = max(1, width - 28)
        let stacked = category.isAccessibilityCategory
        let button = open.map { open in
            let buttonLimit = stacked ? inside : max(1, inside * 0.45)
            let buttonLabel = MenuBox.text(String(localized: .Flows.flowKeyAdd), badgeFont, PaperPalette.ink, width: max(1, buttonLimit - 24), alignment: .center)
            let padding = max(8, (44 - buttonLabel.size.height) / 2)
            return buttonLabel.inset(x: 12, top: padding, bottom: padding, centered: true)
                .card(.init(radius: 22, fill: PaperPalette.card,
                            border: .init(width: 1, color: PaperPalette.inkFaint.withAlphaComponent(0.6)), shadow: nil))
                .action(String(localized: .Flows.flowKeyAddSpoken(key: title, computer: computer)), perform: open)
        }
        let available = if !stacked, let button { max(1, inside - button.size.width - 12) } else { inside }
        let words = MenuBox.column([
            .text(title, titleFont, PaperPalette.ink, width: available),
            .text(String(localized: .Flows.flowKeyOn(computer: computer)), metaFont, PaperPalette.inkSoft, width: available),
        ], gap: 3, width: available).combined(String(localized: .Flows.flowKeySpoken(key: title, computer: computer)))
        let content = if let button {
            stacked ? MenuBox.column([words, button], gap: 8, width: inside) : .line([words, button], gap: 12)
        } else { words }
        return content.inset(x: 14, top: 10, bottom: 10, width: width)
    }
}
