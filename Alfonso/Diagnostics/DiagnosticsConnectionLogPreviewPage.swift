import UIKit

final class DiagnosticsConnectionLogPreviewPage: DiagnosticsMenuPage {
    private let lines: [String]

    init(bytes: Data, onBack: @escaping () -> Void) {
        lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n")
        super.init(title: String(localized: .Diagnostics.diagPreview), onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let inset = SettingsRows.inset
        let font = UIFont.monospacedSystemFont(ofSize: SettingsRows.detailFont(category).pointSize, weight: .regular)
        // A line per row lets the menu mount only the visible text of a long report.
        let rows = lines.map {
            MenuBox.text($0, font, PaperPalette.ink, width: max(1, width - 2 * inset), selectable: true)
                .inset(x: inset, top: 4, bottom: 4, width: width)
        }
        return [.scrollGroup(rows, width: width, top: 0, style: SettingsRows.cardStyle)]
    }
}
