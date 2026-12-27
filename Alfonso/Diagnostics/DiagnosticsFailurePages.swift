import UIKit

final class DiagnosticsAvatarsPage: DiagnosticsLocalSnapshotPage<[Date]> {
    init(read: @escaping () async -> [Date], onBack: @escaping () -> Void) {
        super.init(title: String(localized: .Diagnostics.avatarsTitle), read: read, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let rows = snapshot?.map { menu.value(String(localized: .Diagnostics.avatarFailed), DiagnosticsMenu.date($0)) } ?? []
        return menu.section(String(localized: .Diagnostics.renderingFailures), rows.isEmpty
            ? [menu.value(snapshot == nil ? DiagnosticsStatus.notChecked.title : String(localized: .Diagnostics.noFailures))]
            : rows)
    }
}
