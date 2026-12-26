import UIKit

/// LinkCard. With network yes or unknown: a card with a headline title of
/// at most two lines, an optional subheadline description of at most two
/// lines and the address's host on a caption1 line; height
/// `2·12 + T(title, headline, CW, 2) + has(description)·(2 + T(description, subheadline, CW, 2)) + 2 + L(caption1)`
/// with `CW = W − 2·12`. With network no every link is text, so the card is
/// its text form as a body paragraph, `T("{title} ({href})", body, W, ∞)`.
/// This view only draws: it handles no taps, and nothing here opens or
/// fetches the address.
final class RichLinkCardView: RichComponentView {
    let network: RichNetwork

    init(component: RichComponent, measuredSize: CGSize, state: RichComponentState, network: RichNetwork,
         typography: RichTextTypography = .reply) {
        self.network = network
        super.init(component: component, measuredSize: measuredSize, state: state, typography: typography)
    }

    /// The host shown on the card's last line. The library hands over the
    /// canonical address, whose host is already in punycode.
    static func host(of href: String) -> String {
        URLComponents(string: href)?.host ?? href
    }

    override func build(in bounds: CGRect) {
        guard case .linkCard(let href, let title, let description) = component else { return }
        if state == .text || network == .no {
            let tone = state == .text ? RichPalette.inkSoft : RichPalette.ink
            addText(RichTextSpec(text: component.textForm(), style: .body, tone: tone), frame: bounds)
            return
        }
        let pad = RichLayout.cardPad
        addCard(bounds, radius: 12)
        let inner = bounds.insetBy(dx: pad, dy: pad)
        guard state == .ready else {
            if state == .loading {
                addPlaceholderBars(in: inner, pitch: RichLayout.lineHeight(.subheadline))
            } else if let face = face(for: state, unavailableSymbol: "link") {
                addFace(face, in: inner)
            }
            return
        }
        let width = bounds.width - 2 * pad
        var y = pad
        let titleSpec = RichTextSpec(text: title, style: .headline, maxLines: 2, tone: RichPalette.ink, typography: typography)
        let titleHeight = Self.measurer.measure(titleSpec, width: width).height
        addText(titleSpec, frame: CGRect(x: pad, y: y, width: width, height: titleHeight))
        y += titleHeight
        let caption = RichLayout.lineHeight(.caption1)
        // The host line sits on the bottom pad; the description takes the
        // space between, which is its measured height when nothing drifted.
        let hostY = bounds.height - pad - caption
        if let description {
            y += RichLayout.gapXS
            addText(RichTextSpec(text: description, style: .subheadline, maxLines: 2, tone: RichPalette.inkSoft),
                    frame: CGRect(x: pad, y: y, width: width, height: max(hostY - RichLayout.gapXS - y, 0)))
        }
        let symbolSide = caption
        addSymbol("link", tone: RichPalette.inkFaint, pointSize: 10, frame: CGRect(x: pad, y: hostY, width: symbolSide, height: caption))
        addText(RichTextSpec(text: Self.host(of: href), style: .caption1, maxLines: 1, tone: RichPalette.inkFaint),
                frame: CGRect(x: pad + symbolSide + 2, y: hostY, width: max(width - symbolSide - 2, 0), height: caption))
    }
}
