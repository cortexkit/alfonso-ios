import UIKit

final class ConfigurationAbilityChangesRow: UIView {
    init(checked: Bool, kind: String?, fonso: String?, enabled: Bool, toggle: @escaping () -> Void) {
        super.init(frame: .zero)
        let row = ConfigurationViews.row(String(localized: .Configuration.makeupChangesTick),
            lines: [ConfigurationWords.abilityChangesHint(kind: kind, fonso: fonso)],
            checked: checked, disabled: !enabled, toggle: toggle)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
