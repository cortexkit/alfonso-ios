import UIKit

/// Rich replies share the chat's text size; tool trees keep their own scale.
enum RichTextTypography: Equatable, Sendable {
    case reply, tool

    var bodyPointSize: CGFloat { self == .reply ? ComposerMetrics.pointSize : 16 }
}

/// Everything needed to measure or draw one run of component text. The
/// measurer and `RichTextView` both build their text from this value, so a
/// measured height and a drawn height can't come from different settings.
struct RichTextSpec: Equatable, Sendable {
    /// Already sanitized by the language library; nothing here rewrites it.
    var text: String
    var style: OccipitalTextStyle
    /// `nil` means no limit. A capped text ends with an ellipsis on its last
    /// line, which is the catalog's `T(x, style, width, maxLines)`.
    var maxLines: Int?
    /// Colour only; it never changes metrics.
    var tone: UIColor
    var alignment: NSTextAlignment
    var typography: RichTextTypography

    init(text: String, style: OccipitalTextStyle, maxLines: Int? = nil, tone: UIColor = .label,
         alignment: NSTextAlignment = .natural, typography: RichTextTypography = .reply) {
        self.text = text
        self.style = style
        self.maxLines = maxLines
        self.tone = tone
        self.alignment = alignment
        self.typography = typography
    }

    /// Derived from `maxLines` rather than stored, so a capped spec always
    /// truncates its tail: a text longer than the cap ends in an ellipsis.
    var lineBreakMode: NSLineBreakMode {
        maxLines == nil ? .byWordWrapping : .byTruncatingTail
    }
}

/// The fixed style table for layout version 1. The chat has no Dynamic Type,
/// so the sizes are fixed points matching the chat's existing prose sizes and
/// the content size category the library is told about is always "large".
enum RichTextStyleTable {
    static let layoutVersion = 1
    static let contentSizeCategory = "large"
    private static let serif = serifFont(size: 16, weight: .medium)
    private static let serifTitle3 = serifFont(size: 19, weight: .regular)

    static func font(for style: OccipitalTextStyle, typography: RichTextTypography = .reply) -> UIFont {
        switch style {
        case .body: .systemFont(ofSize: typography.bodyPointSize)
        case .subheadline: .systemFont(ofSize: 14, weight: .regular)
        case .footnote: .systemFont(ofSize: 13, weight: .regular)
        case .caption1: .systemFont(ofSize: 12, weight: .medium)
        case .headline: .systemFont(ofSize: typography.bodyPointSize, weight: .semibold)
        case .title2: .systemFont(ofSize: 22, weight: .semibold)
        case .title3: .systemFont(ofSize: 19, weight: .semibold)
        case .mono: .monospacedSystemFont(ofSize: 15, weight: .regular)
        case .monoFootnote: .monospacedSystemFont(ofSize: 13, weight: .regular)
        case .serif: serif
        case .serifTitle3: serifTitle3
        }
    }

    private static func serifFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    /// `L(style)`. Rounding up to whole points and pinning every line to it
    /// makes line height a constant per style, so an n-line text is exactly
    /// n·L, which the library's formulas for tables and code blocks rely on.
    static func lineHeight(for style: OccipitalTextStyle, typography: RichTextTypography = .reply) -> CGFloat {
        ceil(font(for: style, typography: typography).lineHeight)
    }

    static func attributes(for spec: RichTextSpec) -> [NSAttributedString.Key: Any] {
        let lineHeight = lineHeight(for: spec.style, typography: spec.typography)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        // Lines wrap at word boundaries; only the text container's last line
        // truncates, which is how a capped text keeps its earlier lines whole.
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = spec.alignment
        paragraph.baseWritingDirection = .natural
        return [
            .font: font(for: spec.style, typography: spec.typography),
            .paragraphStyle: paragraph,
            .foregroundColor: spec.tone,
        ]
    }
}
