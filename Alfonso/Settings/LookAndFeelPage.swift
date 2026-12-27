import UIKit

@MainActor
final class LookAndFeelPage: SettingsMenuSurfacePage {
    private struct RenderState: Equatable {
        let appearance: AppAppearance
        let avatars: Bool
        let haptics: Bool
        let icon: String?
        let iconFailed: Bool
    }

    private let appearance: AppearancePreference
    private let avatars: AgentPageRobotSettings
    private let readHaptics: () -> Bool
    private let writeHaptics: (Bool) -> Void
    private let icon: AppIconSetting
    private var iconChange: Task<Void, Never>?
    private var iconFailed = false

    init(appearance: AppearancePreference = .shared, onBack: (() -> Void)? = nil,
         avatars: AgentPageRobotSettings = .shared,
         readHaptics: @escaping () -> Bool = { Haptics.isEnabled },
         writeHaptics: @escaping (Bool) -> Void = { Haptics.isEnabled = $0 }, icon: AppIconSetting = AppIconSetting()) {
        self.appearance = appearance
        self.avatars = avatars
        self.readHaptics = readHaptics
        self.writeHaptics = writeHaptics
        self.icon = icon
        super.init(title: String(localized: .Settings.setLook), onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(RenderState(appearance: appearance.selection, avatars: avatars.isOn, haptics: readHaptics(),
                                    icon: icon.current(), iconFailed: iconFailed))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let heading = MenuBox.section(String(localized: .Settings.appearanceHeading), width: width, category: category, scales: true, header: true)
        let choices = AppAppearance.allCases.map { appearanceRow($0, width: width, category: category) }
        let avatarSwitch = ToggleRow.box(String(localized: .Settings.avatarsMoving), detail: String(localized: .Settings.avatarsMovingText),
                                        width: width, category: category, enabled: avatars.isOn) { [avatars] in
            avatars.isOn = $0
        }
        let haptics = ToggleRow.box(String(localized: .Settings.lookHaptics), detail: String(localized: .Settings.lookHapticsText),
                                    width: width, category: category, enabled: readHaptics(), change: writeHaptics)
        let rows = [heading, .empty(10), SettingsRows.group(choices, width: width, ruleInset: SettingsRows.inset),
                    .empty(SettingsRows.cardGap), avatarSwitch, .empty(SettingsRows.cardGap), haptics]
        guard icon.isAvailable() else { return rows }
        let icons = AppIconGrid.box(current: icon.current(), width: width, category: category) { [weak self] in self?.choose($0) }
        let failure = iconFailed ? [.empty(10), SettingsRows.text(String(localized: .Settings.lookIconFailed),
            font: SettingsRows.detailFont(category), color: PaperPalette.brick, width: width)] : []
        return rows + [.empty(SettingsRows.cardGap), .section(String(localized: .Settings.appIconHeading), width: width, category: category, scales: true, header: true),
                       .empty(10), icons] + failure
    }

    /// iOS answers once the person closed its alert, so a second tap waits for that.
    private func choose(_ choice: AppIconChoice) {
        guard iconChange == nil, choice.iconName != icon.current() else { return }
        iconFailed = false
        iconChange = Task { [weak self, icon] in
            var failed = false
            do { try await icon.change(choice.iconName) } catch { failed = true }
            guard let self else { return }
            iconChange = nil
            iconFailed = failed
            refresh()
        }
    }

    private func appearanceRow(_ choice: AppAppearance, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let isSelected = appearance.selection == choice
        let mark = MenuBox.icon("checkmark", size: 15, weight: .semibold, color: PaperPalette.moss)
        let inset = SettingsRows.inset
        let title = SettingsRows.text(choice.rawValue, font: SettingsRows.titleFont(category), color: PaperPalette.ink,
                                      width: width - 2 * inset - mark.size.width - 12)
        let height = max(52, title.size.height + 32)
        var pieces = [(title, CGPoint(x: inset, y: (height - title.size.height) / 2))]
        if isSelected {
            pieces.append((mark, CGPoint(x: width - inset - mark.size.width, y: (height - mark.size.height) / 2)))
        }
        let row = MenuBox.positioned(pieces, width: width, height: height).action(choice.rawValue) { [weak self] in
            self?.appearance.select(choice)
        }
        if !isSelected { return row }
        return MenuBox(size: row.size) {
            let view = row.make()
            view.accessibilityTraits.insert(.selected)
            return view
        }
    }
}

/// A single switch to VoiceOver, whether the reader presses the card or the visible control.
@MainActor
private final class ToggleRow: UIControl {
    static func box(_ title: String, detail: String, width: CGFloat, category: UIContentSizeCategory,
                    enabled: Bool, change: @escaping (Bool) -> Void) -> MenuBox {
        let layout = Layout(title: title, detail: detail, width: width, category: category)
        return MenuBox(size: layout.copy.size) {
            ToggleRow(layout: layout, enabled: enabled, change: change)
        }
    }

    @MainActor
    struct Layout {
        let label: String
        let copy: MenuBox
        let stacked: Bool
        let switchY: CGFloat

        init(title: String, detail: String, width: CGFloat, category: UIContentSizeCategory) {
            label = "\(title), \(detail)"
            stacked = category.isAccessibilityCategory
            let inset = SettingsRows.inset
            let available = width - 2 * inset - (stacked ? 0 : 74)
            let title = SettingsRows.text(title, font: SettingsRows.titleFont(category), color: PaperPalette.ink,
                                          width: available)
            let detail = SettingsRows.text(detail, font: SettingsRows.detailFont(category), color: PaperPalette.inkSoft,
                                           width: available)
            let labels = MenuBox.column([title, detail], gap: 5, width: available)
            let y = stacked ? inset + 36 + 10 : inset
            let height = y + labels.size.height + inset
            switchY = stacked ? inset : (height - 36) / 2
            copy = labels.inset(x: inset, top: y, bottom: inset, width: width)
        }
    }

    private let toggle = UISwitch()
    private let layout: Layout
    private let surface: PaperSurface
    private let change: (Bool) -> Void

    init(layout: Layout, enabled: Bool, change: @escaping (Bool) -> Void) {
        self.layout = layout
        self.change = change
        surface = PaperSurface(style: SettingsRows.cardStyle, content: layout.copy.make())
        super.init(frame: .zero)
        addSubview(surface)
        addSubview(toggle)
        surface.isUserInteractionEnabled = false
        surface.accessibilityElementsHidden = true
        toggle.onTintColor = PaperPalette.moss
        toggle.isOn = enabled
        toggle.accessibilityElementsHidden = true
        toggle.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        addAction(UIAction { [weak self] _ in _ = self?.accessibilityActivate() }, for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = layout.label
        accessibilityTraits = [.toggleButton, .button]
        accessibilityValue = enabled ? "1" : "0"
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let size = toggle.intrinsicContentSize
        let inset = SettingsRows.inset
        toggle.frame = CGRect(x: layout.stacked ? inset : bounds.width - inset - size.width,
                              y: layout.switchY + (36 - size.height) / 2,
                              width: size.width, height: size.height)
    }

    override func accessibilityActivate() -> Bool {
        toggle.setOn(!toggle.isOn, animated: true)
        changed()
        return true
    }

    private func changed() {
        accessibilityValue = toggle.isOn ? "1" : "0"
        change(toggle.isOn)
    }
}
