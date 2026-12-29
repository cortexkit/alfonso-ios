import UIKit

/// Says above every page of the demo what it is, and leads out of it.
final class DemoBar: WindowStrip {
    static let sentence = String(localized: .Navigation.demoNotice)
    static let leaveTitle = String(localized: .Navigation.demoLeave)

    init(onLeave: @escaping () -> Void) {
        super.init(sentence: Self.sentence, button: Self.leaveTitle, style: PaperButton.Style(kind: .quiet, compact: true),
                   paper: AgentPagePalette.UIColors.bubble, edge: AgentPagePalette.UIColors.hairline, action: onLeave)
        accessibilityIdentifier = "demo-bar"
    }
}
