import UIKit

final class DiagnosticsAvatarsPage: DiagnosticsLocalSnapshotPage<[Date]> {
    init(read: @escaping () async -> [Date], onBack: @escaping () -> Void) {
        super.init(title: "Avatars", read: read, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let rows = snapshot?.map { menu.value("Avatar couldn’t be shown", DiagnosticsMenu.date($0)) } ?? []
        return menu.section("Recent rendering failures", rows.isEmpty
            ? [menu.value(snapshot == nil ? DiagnosticsStatus.notChecked.title : "No failures recorded")]
            : rows)
    }
}
