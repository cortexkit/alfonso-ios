import SignedKit
import UIKit

@MainActor
struct KeyEditDrawing {
    typealias Palette = AgentPagePalette.UIColors
    let style: SecretLayout
    var says: PermissionSays { PermissionSays(now: .now) }

    func line(_ sentence: SharedSentence, font: SecretTypography = .detail, color: UIColor = Palette.inkSoft,
              width: CGFloat, heading: Bool = false) -> MenuBox {
        let word = says(sentence)
        return style.text(word.text, font, color, width: width, header: heading).speaking(word.language)
    }

    func button(_ sentence: SharedSentence, kind: SecretLayout.Action, width: CGFloat, compact: Bool = false,
                fullWidth: Bool = false, enabled: Bool = true, busy: Bool = false, holdsMark: Bool = false,
                value: String? = nil, perform: @escaping () -> Void) -> MenuBox {
        let word = says(sentence)
        let leading: MenuBox? = if busy {
            SecretGrantRow.spinner(size: 16, color: kind == .primary ? Palette.paper : Palette.inkSoft)
        } else if holdsMark {
            MenuBox(size: CGSize(width: 16, height: 16), make: UIView.init)
        } else { nil }
        // The spinner's space is reserved at rest so its appearance doesn't change the wrapping or the height.
        return style.button(word.text, kind, width: width, compact: compact, fullWidth: fullWidth, enabled: enabled,
                     leading: leading, oneLineRadius: true, perform: perform)
            .modifyingSecretView { $0.accessibilityValue = value }
            .speaking(word.language)
    }

    func notes(_ button: KeyEditRules.Button, width: CGFloat) -> [MenuBox] {
        ([button.why].compactMap { $0 } + button.lines).map { line($0, width: width) }
    }
}
