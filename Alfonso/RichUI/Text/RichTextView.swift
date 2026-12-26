import UIKit

/// Draws one `RichTextSpec` with its own `RichTextStack`, the same type the
/// measurer uses, laid out at this view's width. Because measuring and drawing
/// run the same layout code at the same width, a view at least as tall as the
/// measured height draws exactly the measured lines. Component text is not
/// selectable.
final class RichTextView: UIView {
    var spec: RichTextSpec {
        didSet {
            guard spec != oldValue else { return }
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    /// The layout from the most recent `layoutSubviews`, at the current bounds.
    private(set) var measurement = RichTextMeasurement.empty

    private let stack = RichTextStack()

    init(spec: RichTextSpec) {
        self.spec = spec
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        // The tone may be a dynamic colour, which resolves while drawing, so
        // a change between light and dark needs a fresh drawing.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RichTextView, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The container is the bounds themselves: a box shorter than the
        // measured height lays out fewer lines instead of drawing past it.
        measurement = stack.layOut(spec, in: bounds.size)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard measurement.laidOutGlyphCount > 0 else { return }
        let glyphs = NSRange(location: 0, length: measurement.laidOutGlyphCount)
        stack.layoutManager.drawBackground(forGlyphRange: glyphs, at: .zero)
        stack.layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }
}
