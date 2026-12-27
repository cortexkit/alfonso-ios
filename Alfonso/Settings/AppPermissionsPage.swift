import UIKit

@MainActor
final class AppPermissionsPage: SettingsPermissionsReaderPage {
    private struct RenderState: Equatable {
        let statuses: AppPermissionStatuses
        let requesting: AppPermission?
    }

    private var requesting: AppPermission?

    init(statuses: AppPermissionStatuses = [:], access: AppPermissionAccess? = nil,
         sceneState: UIScene.ActivationState = .foregroundActive, onBack: (() -> Void)? = nil) {
        super.init(title: String(localized: .Settings.appPermissionsTitle), statuses: statuses, access: access, sceneState: sceneState, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(RenderState(statuses: permissionStatuses, requesting: requesting))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        [SettingsRows.group(AppPermission.allCases.map { row($0, width: width, category: category) },
                            width: width, ruleInset: SettingsRows.inset)]
    }

    private func row(_ permission: AppPermission, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let inside = width - 2 * SettingsRows.inset
        let status = permissionStatuses[permission]
        let titleFont = SettingsRows.titleFont(category)
        let state = status.map {
            SettingsRows.text($0.title, font: SettingsRows.valueFont(category), color: statusColor($0), width: inside)
        }
        let title = SettingsRows.text(permission.title, font: titleFont, color: PaperPalette.ink, width: inside)
        let header: MenuBox
        if let state, !category.isAccessibilityCategory, title.size.width + state.size.width + 12 <= inside {
            header = MenuBox.positioned([(title, .zero), (state, CGPoint(x: inside - state.size.width, y: 0))],
                                        width: inside, height: max(title.size.height, state.size.height))
        } else {
            header = MenuBox.column([title] + (state.map { [$0] } ?? []), gap: 4, width: inside)
        }
        let detail = SettingsRows.text(permission.explanation, font: SettingsRows.detailFont(category),
                                       color: PaperPalette.inkSoft, width: inside)
        let copy = MenuBox.column([header, detail], gap: 4, width: inside)
            .combined([permission.title, status?.title, permission.explanation].compactMap { $0 }.joined(separator: ", "))
        var boxes = [copy]
        if let action = permission.action(for: status) {
            let title = action == .allow ? String(localized: .Settings.actAllow) : String(localized: .Settings.openIosSettings)
            let font = PaperText.font(.footnote, category: category, weight: .semibold)
            boxes.append(MenuBox.capsule(title, font: font, width: inside, compact: true,
                                        enabled: action != .allow || requesting == nil) { [weak self] in
                self?.perform(action, for: permission)
            })
        }
        return MenuBox.column(boxes, gap: 8, width: inside)
            .inset(x: SettingsRows.inset, top: 12, bottom: 12, width: width)
    }

    private func statusColor(_ status: AppPermissionStatus) -> UIColor {
        switch status {
        case .notAllowed: PaperPalette.brick
        case .limited: PaperPalette.warning
        default: PaperPalette.inkSoft
        }
    }

    private func perform(_ action: AppPermission.Action, for permission: AppPermission) {
        guard let access, permission.action(for: permissionStatuses[permission]) == action else { return }
        switch action {
        case .openSettings:
            access.openSettings()
        case .allow:
            guard requesting == nil else { return }
            requesting = permission
            refresh()
            Task { [weak self] in
                await access.request(permission)
                guard let self else { return }
                requesting = nil
                readPermissions()
            }
        }
    }
}
