import UIKit

/// What one layout produced. The measurer and `RichTextView` return the same
/// value for the same spec and size, which is what the tests compare.
struct RichTextMeasurement: Equatable, Sendable {
    /// The union of the used line fragments, as `NSLayoutManager.usedRect(for:)`
    /// reports it. Its height is the text's height.
    var usedRect: CGRect
    /// The widest used line fragment. With natural alignment a right-to-left
    /// line sits at the far edge of the container, so the union's width would
    /// include that offset; the widest fragment is the text's own width.
    var width: CGFloat
    var lineCount: Int
    /// Glyphs laid out inside the container. Fewer than `totalGlyphCount`
    /// means a container too short dropped lines. A text cut by `maxLines`
    /// keeps its remaining glyphs in its last line, hidden behind the
    /// ellipsis, and reports `isTruncated` instead.
    var laidOutGlyphCount: Int
    var totalGlyphCount: Int
    var isTruncated: Bool

    var height: CGFloat { usedRect.height }

    static let empty = RichTextMeasurement(
        usedRect: .zero, width: 0, lineCount: 0, laidOutGlyphCount: 0, totalGlyphCount: 0, isTruncated: false
    )
}

/// One TextKit 1 stack: storage, layout manager and a single text container
/// with no line fragment padding. Measuring and drawing both run `layOut`
/// on their own instance of this type, so a line break can only differ if
/// the spec or the width differs.
///
/// An instance is never shared between threads. TextKit 1 objects are safe to
/// use off the main thread as long as each stack stays on one thread and is
/// never attached to a view that UIKit lays out itself.
final class RichTextStack {
    let layoutManager = NSLayoutManager()
    private let storage = NSTextStorage()
    private let container = NSTextContainer(size: .zero)
    private var loaded: RichTextSpec?

    init() {
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
    }

    func layOut(_ spec: RichTextSpec, in size: CGSize) -> RichTextMeasurement {
        // TextKit reads a maximum of 0 lines as "no limit", so a zero cap has
        // to be answered here; an empty text has no lines at all.
        if spec.text.isEmpty || (spec.maxLines ?? 1) <= 0 {
            if loaded != nil {
                storage.setAttributedString(NSAttributedString())
                loaded = nil
            }
            return .empty
        }
        if loaded != spec {
            storage.setAttributedString(NSAttributedString(string: spec.text, attributes: RichTextStyleTable.attributes(for: spec)))
            loaded = spec
        }
        container.maximumNumberOfLines = spec.maxLines ?? 0
        container.lineBreakMode = spec.lineBreakMode
        container.size = size
        layoutManager.ensureLayout(for: container)
        let glyphs = layoutManager.glyphRange(for: container)
        var lineCount = 0
        var width: CGFloat = 0
        var lastLine = NSRange(location: NSNotFound, length: 0)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, lineGlyphs, _ in
            lineCount += 1
            width = max(width, used.width)
            lastLine = lineGlyphs
        }
        let isTruncated = lastLine.location != NSNotFound
            && layoutManager.truncatedGlyphRange(inLineFragmentForGlyphAt: lastLine.location).location != NSNotFound
        return RichTextMeasurement(
            usedRect: layoutManager.usedRect(for: container),
            width: width,
            lineCount: lineCount,
            laidOutGlyphCount: glyphs.length,
            totalGlyphCount: layoutManager.numberOfGlyphs,
            isTruncated: isTruncated
        )
    }
}

/// Measures component text for the language library: `l`, `t` and `tw` in
/// the catalog's formulas. Each engine worker owns one, created on that
/// worker, and it is never attached to a view.
final class RichTextMeasurer {
    /// Wide enough that no text the library measures wraps. It is finite
    /// because a right-to-left line is pushed to the container's far edge:
    /// at an infinite width that position, and the width TextKit derives
    /// from it, would lose all floating-point precision.
    static let unlimitedWidth: CGFloat = 10_000_000

    private let stack = RichTextStack()
    private let typography: RichTextTypography

    init(typography: RichTextTypography = .reply) { self.typography = typography }

    func l(_ style: OccipitalTextStyle) -> CGFloat {
        RichTextStyleTable.lineHeight(for: style, typography: typography)
    }

    /// How far below its top a line's letters stand. Room that a line has
    /// beyond its font is above the letters.
    func baseline(_ style: OccipitalTextStyle) -> CGFloat {
        l(style) + RichTextStyleTable.font(for: style, typography: typography).descender
    }

    /// The used height of `text` wrapped at `width`, cut after `maxLines`.
    func t(_ text: String, style: OccipitalTextStyle, width: CGFloat, maxLines: Int?) -> CGFloat {
        measure(RichTextSpec(text: text, style: style, maxLines: maxLines, typography: typography), width: width).height
    }

    /// The width of `text` laid out once at unlimited width.
    func tw(_ text: String, style: OccipitalTextStyle) -> CGFloat {
        measure(RichTextSpec(text: text, style: style, typography: typography), width: Self.unlimitedWidth).width
    }

    func measure(_ spec: RichTextSpec, width: CGFloat) -> RichTextMeasurement {
        stack.layOut(spec, in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

/// The language library's text metrics on the phone. The engine's factory
/// builds one per worker, on that worker, so each owns its measurer alone.
/// The callbacks only measure; they never call back into the library.
final class RichTextMetricsProvider: OccipitalMetricsProvider {
    private let measurer: RichTextMeasurer

    init(typography: RichTextTypography = .reply) { measurer = RichTextMeasurer(typography: typography) }

    func lineHeight(style: OccipitalTextStyle) -> Double {
        Double(measurer.l(style))
    }

    func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double {
        // The library turns NaN into a measuring error, which is the honest
        // answer to a width TextKit can't lay out.
        guard width.isFinite, width >= 0 else { return .nan }
        return Double(measurer.t(text, style: style, width: CGFloat(width), maxLines: maxLines))
    }

    func width(text: String, style: OccipitalTextStyle) -> Double {
        Double(measurer.tw(text, style: style))
    }
}
