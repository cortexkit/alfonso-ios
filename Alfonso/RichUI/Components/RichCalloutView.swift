import UIKit

/// Callout: a card with a leading rule, a 28 pt icon column, an optional
/// headline title of at most three lines and a body. The rule takes the
/// tone when the callout is ready and the hairline colour in every other
/// state.
///
/// Height `2·12 + has(title)·(T(title, headline, CW, 3) + 4) + T(body, body, CW, ∞)`
/// with `CW = W − 2·12 − 28`. The body is the description, or Markdown
/// children drawn by the prose builder; the library defers those to the
/// prose measurer, so the owner passes the prose view and its height.
final class RichCalloutView: RichComponentView {
    /// The Markdown children's view, laid out at `CW` by the prose path.
    private let prose: UIView?
    /// The children as plain text, for the text form.
    private let proseText: String?

    init(component: RichComponent, measuredSize: CGSize, state: RichComponentState, prose: UIView? = nil,
         proseText: String? = nil, typography: RichTextTypography = .reply) {
        self.prose = prose
        self.proseText = proseText
        super.init(component: component, measuredSize: measuredSize, state: state, typography: typography)
    }

    static func contentWidth(_ width: CGFloat) -> CGFloat {
        width - 2 * RichLayout.calloutPad - RichLayout.calloutIcon
    }

    /// A callout with Markdown children: the library measures the callout
    /// with its children left out (the pads and the title), and the prose
    /// height measured at `contentWidth` is added, rounded up as the catalog
    /// rounds every block. Line heights are whole points, so the library's
    /// rounded part is exact and the sum equals the catalog formula.
    static func measuredHeight(withoutChildren: CGFloat, proseHeight: CGFloat) -> CGFloat {
        withoutChildren + ceil(proseHeight)
    }

    override func build(in bounds: CGRect) {
        guard case .callout(let tone, let title, let description) = component else { return }
        if state == .text {
            addTextForm(in: bounds, body: proseText)
            return
        }
        let pad = RichLayout.calloutPad
        let card = addCard(bounds, radius: 12)
        addBox(CGRect(x: 0, y: 0, width: 3, height: bounds.height), fill: state == .ready ? tone.ink : RichPalette.hairline, in: card)
        let inner = bounds.insetBy(dx: pad, dy: pad)
        guard state == .ready else {
            if state == .loading {
                addPlaceholderBars(in: inner, pitch: RichLayout.lineHeight(.body, typography: typography))
            } else if let face = face(for: state) {
                addFace(face, in: inner)
            }
            return
        }
        let width = Self.contentWidth(bounds.width)
        let x = pad + RichLayout.calloutIcon
        let headline = RichLayout.lineHeight(.headline, typography: typography)
        addSymbol(tone.symbol, tone: tone.ink, pointSize: 15, frame: CGRect(x: pad, y: pad, width: 20, height: headline))
        var y = pad
        if let title {
            let spec = RichTextSpec(text: title, style: .headline, maxLines: 3, tone: RichPalette.ink, typography: typography)
            let height = Self.measurer.measure(spec, width: width).height
            addText(spec, frame: CGRect(x: x, y: y, width: width, height: height))
            y += height + RichLayout.gapS
        }
        // The body takes what is left above the bottom pad, which is exactly
        // its measured height when the box came from the same measurer.
        let body = CGRect(x: x, y: y, width: width, height: max(bounds.height - pad - y, 0))
        if let prose {
            prose.frame = body
            addPart(prose)
        } else if let description {
            addText(RichTextSpec(text: description, style: .body, tone: RichPalette.ink), frame: body)
        }
    }
}
