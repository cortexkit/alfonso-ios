import UIKit

/// A dot and a short shell state, in the same colours as the Shells tab.
@MainActor
enum ShellStateMark {
    static func box(_ mark: ShellsWording.Mark, tint: CreatureTint, width: CGFloat) -> MenuBox {
        let color: UIColor = switch mark.tone {
        case .running: tint.accentColor
        case .quiet: PaperPalette.inkFaint
        case .succeeded: PaperPalette.moss
        case .failed: PaperPalette.brick
        case .neutral: PaperPalette.hairline
        }
        var pieces = [MenuBox.dot(7, color: color)]
        if !mark.text.isEmpty {
            pieces.append(.text(mark.text, FlowRow.meta, mark.tone == .running ? PaperPalette.ink : PaperPalette.inkSoft, width: width - 12))
        }
        return .line(pieces, gap: 5)
    }
}
