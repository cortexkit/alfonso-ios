import Observation
import UIKit

@MainActor
class DiagnosticsMenuPage: SettingsMenuSurfacePage {
    override func scrollFrame(in content: CGRect) -> CGRect {
        let width = min(content.width, 640)
        return CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: content.height)
    }
}

@MainActor
@Observable
final class DiagnosticsTapTask {
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ perform: @escaping @MainActor () async -> Void) {
        guard !isRunning else { return }
        isRunning = true
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await perform()
            guard !Task.isCancelled else { return }
            self?.task = nil
            self?.isRunning = false
        }
    }

    @discardableResult
    func cancel() -> Bool {
        guard isRunning else { return false }
        task?.cancel()
        task = nil
        isRunning = false
        return true
    }

    deinit { task?.cancel() }
}

@MainActor
struct DiagnosticsMenu {
    let width: CGFloat
    let category: UIContentSizeCategory

    private let inset = SettingsRows.inset
    private var inner: CGFloat { max(1, width - 2 * inset) }

    enum Tone {
        case neutral, positive, warning

        var color: UIColor {
            switch self {
            case .neutral: PaperPalette.inkSoft
            case .positive: PaperPalette.moss
            case .warning: PaperPalette.warning
            }
        }
    }

    var gap: MenuBox { .empty(SettingsRows.cardGap) }

    func section(_ title: String, _ rows: [MenuBox], ruleInset: CGFloat = SettingsRows.inset) -> [MenuBox] {
        [.section(title, width: inner, category: category, scales: true, header: true).inset(x: inset, bottom: 8, width: width),
         SettingsRows.group(rows, width: width, ruleInset: ruleInset)]
    }

    func card(_ rows: [MenuBox]) -> MenuBox {
        SettingsRows.group(rows, width: width, ruleInset: inset)
    }

    func note(_ text: String) -> MenuBox {
        SettingsRows.text(text, font: SettingsRows.detailFont(category), color: PaperPalette.inkSoft, width: inner)
            .inset(x: inset, top: 8, width: width)
    }

    func status(_ title: String, detail: String? = nil, symbol: String, tone: Tone = .neutral) -> MenuBox {
        let icon = MenuBox.icon(symbol, size: SettingsRows.titleFont(category).pointSize, color: tone.color)
        let iconColumn = max(SettingsRows.iconColumn, icon.size.width + 12)
        let textWidth = max(1, inner - iconColumn)
        let heading = MenuBox.text(title, SettingsRows.titleFont(category), PaperPalette.ink, width: textWidth)
        let copy = detail.map {
            [heading, MenuBox.text($0, SettingsRows.detailFont(category), PaperPalette.inkSoft, width: textWidth)]
        } ?? [heading]
        let words = MenuBox.column(copy, gap: 4, width: textWidth)
        return MenuBox.positioned([(icon, .zero), (words, CGPoint(x: iconColumn, y: 0))],
                                  width: inner, height: max(words.size.height, icon.size.height))
            .inset(x: inset, top: 18, bottom: 18, width: width)
            .combined(detail.map { "\(title). \($0)" } ?? title)
    }

    func value(_ title: String, _ value: String? = nil, tone: Tone = .neutral) -> MenuBox {
        line(title, value: value, valueColor: tone.color)
            .combined(value.map { "\(title), \($0)" } ?? title)
    }

    func described(_ title: String, detail: String) -> MenuBox {
        line(title, detail: detail).combined("\(title). \(detail)")
    }

    func link(_ title: String, symbol: String? = nil, detail: String? = nil, value: String? = nil,
              valueTone: Tone = .neutral, enabled: Bool = true,
              onTap: @escaping () -> Void) -> MenuBox {
        let row = if let symbol {
            SettingsRows.menuRow(title, icon: symbol, detail: detail, value: value, valueColor: valueTone.color,
                                 width: width, category: category)
        } else {
            line(title, detail: detail, value: value, chevron: true, valueColor: valueTone.color)
        }
        let spoken = [value, detail].compactMap { $0 }.joined(separator: ". ")
        return row.action(title, value: spoken.isEmpty ? nil : spoken, enabled: enabled, perform: onTap)
    }

    func action(_ title: String, symbol: String? = nil, enabled: Bool = true,
                onTap: @escaping () -> Void) -> MenuBox {
        let row = if let symbol {
            SettingsRows.menuRow(title, icon: symbol, chevron: false, color: PaperPalette.info,
                                 width: width, category: category)
        } else {
            line(title, titleColor: PaperPalette.info)
        }
        return row.action(title, enabled: enabled, perform: onTap)
    }

    func anchoredAction(_ title: String, symbol: String, enabled: Bool, onTap: @escaping (UIView) -> Void) -> MenuBox {
        let row = action(title, symbol: symbol, enabled: enabled) {}
        return MenuBox(size: row.size) {
            let source = row.make()
            (source as? UIButton)?.addAction(UIAction { [weak source] _ in
                if let source { onTap(source) }
            }, for: .touchUpInside)
            return source
        }
    }

    private func line(_ title: String, detail: String? = nil, value: String? = nil, chevron: Bool = false,
                      titleColor: UIColor = PaperPalette.ink, valueColor: UIColor = PaperPalette.inkSoft) -> MenuBox {
        let font = SettingsRows.valueFont(category)
        let arrow = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        let textWidth = max(1, inner - (chevron ? arrow.size.width + 12 : 0))
        let valueBox = value.map { MenuBox.text($0, font, valueColor, width: textWidth) }
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let inline = !category.isAccessibilityCategory && detail == nil && valueBox.map {
            titleWidth + 12 + $0.size.width <= textWidth
        } == true
        var text = [MenuBox.text(title, font, titleColor, width: inline ? titleWidth + 1 : textWidth)]
        if let detail { text.append(MenuBox.text(detail, SettingsRows.detailFont(category), PaperPalette.inkSoft, width: textWidth)) }
        if let valueBox, !inline { text.append(valueBox) }
        let words = MenuBox.column(text, gap: 4, width: textWidth)
        let height = max(52, words.size.height + 24)
        var parts: [(MenuBox, CGPoint)] = [(words, CGPoint(x: 0, y: (height - words.size.height) / 2))]
        if let valueBox, inline {
            parts.append((valueBox, CGPoint(x: textWidth - valueBox.size.width, y: (height - valueBox.size.height) / 2)))
        }
        if chevron { parts.append((arrow, CGPoint(x: inner - arrow.size.width, y: (height - arrow.size.height) / 2))) }
        return MenuBox.positioned(parts, width: inner, height: height).inset(x: inset, width: width)
    }

    static func date(_ date: Date) -> String { dateFormatter.string(from: date) }

    static func milliseconds<T: BinaryInteger>(_ milliseconds: T) -> String { String(localized: .Diagnostics.millisecondsShort(value: String(milliseconds))) }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}
