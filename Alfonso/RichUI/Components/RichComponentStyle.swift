import UIKit

/// The catalog's layout constants for layout version 1 (catalog JSON
/// `layouts.1.k` and `layouts.1.clip`). The library's geometry formulas use
/// the same numbers, so a view that places its parts with these constants
/// lands them exactly where the measured height expects them.
enum RichLayout {
    static let gapXS: CGFloat = 2
    static let gapS: CGFloat = 4
    static let gapM: CGFloat = 8
    static let codePad: CGFloat = 10
    static let cardPad: CGFloat = 12
    static let calloutPad: CGFloat = 12
    static let calloutIcon: CGFloat = 28
    static let badgePadV: CGFloat = 2
    static let badgePadH: CGFloat = 6
    static let chipPadV: CGFloat = 2
    static let chipPadH: CGFloat = 4

    /// Scalar limits after which the catalog cuts a text and appends an
    /// ellipsis before measuring it (catalog `layouts.1.clip`).
    static let clipBadge = 64
    static let clipChip = 24
    static let clipTitle = 200
    static let clipBody = 300

    /// The catalog's clip: the first `limit` scalars, then an ellipsis when
    /// anything was cut. Matches the library's own clip, so the text drawn
    /// is the text that was measured.
    static func clip(_ text: String, _ limit: Int) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > limit else { return text }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars.prefix(limit))
        return String(view) + "…"
    }

    static func lineHeight(_ style: OccipitalTextStyle, typography: RichTextTypography = .reply) -> CGFloat {
        RichTextStyleTable.lineHeight(for: style, typography: typography)
    }
}

/// The catalog's tones (`vocabulary.toneText`). The catalog names them and
/// leaves colour to each app; this is the phone's mapping onto its palette.
enum RichTone: String, CaseIterable, Sendable {
    case neutral, info, success, warning, danger
    /// Styled text only.
    case muted

    /// The colour of text, icons and rules in this tone.
    var ink: UIColor {
        let colors = AgentPagePalette.UIColors.self
        switch self {
        case .neutral: return colors.inkSoft
        case .info: return colors.info
        case .success: return colors.moss
        case .warning: return colors.warning
        case .danger: return colors.brick
        case .muted: return colors.inkFaint
        }
    }

    /// The pale ground behind a badge in this tone. Neutral uses the
    /// hairline colour itself; the others are their own ink, faint, so a
    /// badge keeps its hue in both appearances.
    var wash: UIColor {
        switch self {
        case .neutral, .muted: return AgentPagePalette.UIColors.hairline
        default: return RichPalette.faint(ink, alpha: 0.14)
        }
    }

    /// The symbol in a callout's icon column.
    var symbol: String {
        switch self {
        case .neutral, .muted: return "text.bubble.fill"
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
        }
    }
}

/// Colours for component chrome, all taken from `AgentPagePalette`.
enum RichPalette {
    static var paper: UIColor { AgentPagePalette.UIColors.paper }
    static var card: UIColor { AgentPagePalette.UIColors.card }
    static var bubble: UIColor { AgentPagePalette.UIColors.bubble }
    static var hairline: UIColor { AgentPagePalette.UIColors.hairline }
    static var ink: UIColor { AgentPagePalette.UIColors.ink }
    static var inkSoft: UIColor { AgentPagePalette.UIColors.inkSoft }
    static var inkFaint: UIColor { AgentPagePalette.UIColors.inkFaint }
    static var brick: UIColor { AgentPagePalette.UIColors.brick }

    /// A palette colour at reduced opacity that still follows the
    /// appearance: it is resolved against the traits it is drawn with each
    /// time, rather than once.
    static func faint(_ color: UIColor, alpha: CGFloat) -> UIColor {
        UIColor { traits in color.resolvedColor(with: traits).withAlphaComponent(alpha) }
    }
}
