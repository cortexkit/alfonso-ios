import UIKit

/// The app icon: the one that follows light and dark, or a color that stays the same day and night.
struct AppIconChoice: Equatable, Sendable {
    /// The color, as in the names of its icon and preview; nil follows light and dark.
    let id: String?
    let name: String

    var iconName: String? { id.map { "AppIcon-\($0)" } }
    var previewName: String { "AppIconPreview-\(id ?? "automatic")" }

    static let automatic = Self(id: nil, name: String(localized: .Settings.iconAutomatic))
    static let all: [Self] = [automatic] + colors.map { Self(id: $0.id, name: $0.name) }

    private static let colors: [(id: String, name: String)] = [
        ("cream", String(localized: .Settings.iconCream)),
        ("sand", String(localized: .Settings.iconSand)),
        ("butter", String(localized: .Settings.iconButter)),
        ("yellow", String(localized: .Settings.iconYellow)),
        ("peach", String(localized: .Settings.iconPeach)),
        ("coral", String(localized: .Settings.iconCoral)),
        ("pink", String(localized: .Settings.iconPink)),
        ("lilac", String(localized: .Settings.iconLilac)),
        ("sky", String(localized: .Settings.iconSky)),
        ("mint", String(localized: .Settings.iconMint)),
        ("lime", String(localized: .Settings.iconLime)),
        ("grey", String(localized: .Settings.iconGrey)),
        ("sunrise", String(localized: .Settings.iconSunrise)),
        ("dawn", String(localized: .Settings.iconDawn)),
        ("lagoon", String(localized: .Settings.iconLagoon)),
        ("night", String(localized: .Settings.iconNight)),
        ("black", String(localized: .Settings.iconBlack)),
        ("plum", String(localized: .Settings.iconPlum)),
    ]
}

/// The icon iOS shows for the app. iOS keeps the choice and confirms each change with its own alert.
@MainActor
struct AppIconSetting {
    var isAvailable: () -> Bool = { [reachesOutside = AppStores.current.reachesOutside] in
        reachesOutside && UIApplication.shared.supportsAlternateIcons
    }
    var current: () -> String? = { UIApplication.shared.alternateIconName }
    var change: (String?) async throws -> Void = { try await UIApplication.shared.setAlternateIconName($0) }
}

/// The icons as they look on the Home Screen, with the current one ringed.
@MainActor
enum AppIconGrid {
    static let side: CGFloat = 60
    /// The corner of a Home Screen icon, as a share of its side.
    static let corner: CGFloat = 0.225
    private static let ring: CGFloat = 2.5
    private static let gap: CGFloat = 3

    static func box(current: String?, width: CGFloat, category: UIContentSizeCategory,
                    choose: @escaping (AppIconChoice) -> Void) -> MenuBox {
        let font = SettingsRows.detailFont(category), bold = PaperText.font(.footnote, category: category, weight: .semibold)
        let widest = AppIconChoice.all.map { ceil(($0.name as NSString).size(withAttributes: [.font: bold]).width) }.max() ?? 0
        let cell = max(side + 2 * (ring + gap), widest) + 8
        let inside = width - 2 * SettingsRows.inset
        let columns = max(1, Int(inside / cell))
        let step = inside / CGFloat(columns)
        var pieces: [(MenuBox, CGPoint)] = []
        var y = SettingsRows.inset
        for start in stride(from: 0, to: AppIconChoice.all.count, by: columns) {
            let row = AppIconChoice.all[start..<min(start + columns, AppIconChoice.all.count)].map { choice in
                tile(choice, isCurrent: choice.iconName == current, width: step, font: choice.iconName == current ? bold : font, choose: choose)
            }
            for (column, box) in row.enumerated() {
                pieces.append((box, CGPoint(x: SettingsRows.inset + CGFloat(column) * step, y: y)))
            }
            y += (row.map(\.size.height).max() ?? 0) + 14
        }
        return MenuBox.positioned(pieces, width: width, height: y - 14 + SettingsRows.inset).card(SettingsRows.cardStyle)
    }

    private static func tile(_ choice: AppIconChoice, isCurrent: Bool, width: CGFloat, font: UIFont,
                             choose: @escaping (AppIconChoice) -> Void) -> MenuBox {
        let outer = side + 2 * (ring + gap)
        let icon = MenuBox(size: CGSize(width: outer, height: outer)) { AppIconTile(choice, isCurrent: isCurrent) }
        let name = SettingsRows.text(choice.name, font: font, color: isCurrent ? PaperPalette.ink : PaperPalette.inkSoft,
                                     width: width - 4, alignment: .center)
        let box = MenuBox.column([icon, name], gap: 5, centered: true, width: width).action(choice.name) { choose(choice) }
        guard isCurrent else { return box }
        return MenuBox(size: box.size) {
            let view = box.make()
            view.accessibilityTraits.insert(.selected)
            return view
        }
    }

    /// The icon with a hairline edge, so the light ones don't melt into the card.
    private final class AppIconTile: UIView {
        private let image: UIImageView

        init(_ choice: AppIconChoice, isCurrent: Bool) {
            image = UIImageView(image: UIImage(named: choice.previewName))
            super.init(frame: .zero)
            image.layer.cornerRadius = side * corner
            image.layer.cornerCurve = .continuous
            image.clipsToBounds = true
            addSubview(image)
            let edge = PaperBorder(width: 0.75, color: PaperPalette.hairline)
            let selection = PaperBorder(width: isCurrent ? ring : 0, color: PaperPalette.moss)
            layer.cornerRadius = side * corner + gap + ring
            layer.cornerCurve = .continuous
            let draw = { (view: AppIconTile) in
                edge.apply(to: view.image.layer, traits: view.traitCollection)
                selection.apply(to: view.layer, traits: view.traitCollection)
            }
            draw(self)
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: AppIconTile, _) in draw(view) }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            image.frame = bounds.insetBy(dx: ring + gap, dy: ring + gap)
        }
    }
}
