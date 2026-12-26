import UIKit

@MainActor
class SettingsMenuSurfacePage: MenuScrollPage {
    init(title: String, clock: MenuPageClock = MenuPageClock(), onBack: (() -> Void)? = nil) {
        super.init(clock: clock)
        navigationItem.title = title
        close = onBack
    }

    required init?(coder: NSCoder) { nil }

    override var sides: CGFloat { SettingsRows.inset }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let title = navigationItem.title { setBar(title) }
    }
}

@MainActor
class SettingsPermissionsReaderPage: SettingsMenuSurfacePage {
    let access: AppPermissionAccess?
    private(set) var permissionStatuses: AppPermissionStatuses
    private var readTask: Task<Void, Never>?
    private var sceneState: UIScene.ActivationState
    private var showing = false

    init(title: String, statuses: AppPermissionStatuses, access: AppPermissionAccess?,
         sceneState: UIScene.ActivationState, clock: MenuPageClock = MenuPageClock(), onBack: (() -> Void)?) {
        permissionStatuses = statuses
        self.access = access
        self.sceneState = sceneState
        super.init(title: title, clock: clock, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        showing = true
        readPermissions()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        showing = false
        readTask?.cancel()
        readTask = nil
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        let becameActive = state == .foregroundActive && sceneState != state
        sceneState = state
        if becameActive && showing { readPermissions() }
    }

    func readPermissions() {
        guard let access else { return }
        readTask?.cancel()
        readTask = Task { [weak self] in
            let fresh = await access.read()
            guard !Task.isCancelled, let self else { return }
            permissionStatuses = fresh
            refresh()
        }
    }
}

@MainActor
enum SettingsRows {
    static let inset: CGFloat = 16
    static let cardGap: CGFloat = 24
    static let iconColumn: CGFloat = 34
    static let cardStyle: PaperSurface.Style = .warm(radius: 18)

    static func titleFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.subheadline, category: category, weight: .semibold)
    }

    static func detailFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category)
    }

    static func valueFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.subheadline, category: category)
    }

    static func text(_ text: String, font: UIFont, color: UIColor, width: CGFloat,
                     alignment: NSTextAlignment = .natural) -> MenuBox {
        let width = max(1, width)
        // Keep normal words whole even if the longest one needs more room than the card can give it.
        let widestWord = text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{200B}" })
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let fit = widestWord > width ? font.withSize(font.pointSize * (width - 0.5) / widestWord) : font
        return MenuBox.text(text, fit, color, width: width, alignment: alignment)
    }

    static func group(_ rows: [MenuBox], width: CGFloat, ruleInset: CGFloat) -> MenuBox {
        var pieces: [MenuBox] = []
        for row in rows {
            if !pieces.isEmpty {
                let rule = MenuBox(size: CGSize(width: max(1, width - ruleInset - inset), height: 0.75)) {
                    let line = UIView()
                    line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
                    return line
                }
                pieces.append(rule.inset(x: ruleInset, width: width))
            }
            pieces.append(row)
        }
        return MenuBox.scrollGroup(pieces, width: width, top: 0, style: cardStyle)
    }

    static func menuRow(_ title: String, icon symbol: String, detail: String? = nil, value: String? = nil,
                        chevron: Bool = true, opensWeb: Bool = false, color: UIColor = PaperPalette.ink,
                        valueColor: UIColor = PaperPalette.inkSoft, width: CGFloat,
                        category: UIContentSizeCategory) -> MenuBox {
        let stacked = category.isAccessibilityCategory
        let font = titleFont(category)
        let icon = MenuBox.icon(symbol, size: font.pointSize, color: color)
        let arrow = chevron ? MenuBox.icon(opensWeb ? "arrow.up.right" : "chevron.forward", size: 12, weight: .semibold) : .empty(0)
        let arrowSpace = chevron ? arrow.size.width + 12 : 0
        let bodyWidth = width - 2 * inset - (stacked ? 0 : iconColumn)
        let textWidth = bodyWidth - (stacked ? 0 : arrowSpace)
        let valueBox = value.map { text($0, font: valueFont(category), color: valueColor, width: textWidth) }
        let inlineValue = !stacked && valueBox.map { box in
            ceil((title as NSString).size(withAttributes: [.font: font]).width) + 10 + box.size.width <= textWidth
        } == true
        let titleWidth = inlineValue ? textWidth - (valueBox?.size.width ?? 0) - 10 : textWidth
        let heading = text(title, font: font, color: color, width: titleWidth)
        var copy = [heading]
        if let detail { copy.append(text(detail, font: detailFont(category), color: PaperPalette.inkSoft, width: textWidth)) }
        if let valueBox, !inlineValue { copy.append(valueBox) }
        let labels = MenuBox.column(copy, gap: 4, width: titleWidth)
        if stacked {
            let iconBand = MenuBox.positioned([
                (icon, CGPoint(x: 0, y: 0)),
                (arrow, CGPoint(x: bodyWidth - arrow.size.width, y: (icon.size.height - arrow.size.height) / 2)),
            ], width: bodyWidth, height: icon.size.height)
            return MenuBox.column([iconBand, labels], gap: 12, width: bodyWidth)
                .inset(x: inset, top: 16, bottom: 16, width: width)
        }

        let vertical: CGFloat = detail == nil ? 16 : 14
        let height = max(52, max(labels.size.height, icon.size.height) + 2 * vertical)
        let top = (height - labels.size.height) / 2
        var pieces: [(MenuBox, CGPoint)] = [
            (icon, CGPoint(x: inset + (22 - icon.size.width) / 2, y: top + (heading.size.height - icon.size.height) / 2)),
            (labels, CGPoint(x: inset + iconColumn, y: top)),
            (arrow, CGPoint(x: width - inset - arrow.size.width, y: (height - arrow.size.height) / 2)),
        ]
        if let valueBox, inlineValue {
            pieces.append((valueBox, CGPoint(x: width - inset - arrowSpace - valueBox.size.width,
                                            y: top + (heading.size.height - valueBox.size.height) / 2)))
        }
        return MenuBox.positioned(pieces, width: width, height: height)
    }
}
