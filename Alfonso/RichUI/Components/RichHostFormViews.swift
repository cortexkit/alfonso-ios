import UIKit

/// The host forms a reply can contain (catalog `host`): drawn by the app,
/// never written as tags, with geometry pinned by the catalog.
///
/// - ErrorCell, a component whose height-deciding prop is an error or
///   missing: `2·8 + L(footnote) + L(caption1)`. The catalog puts
///   "Couldn't show {Component}" over the code; the phone deliberately
///   shows "Couldn't show this {component in words}" and, under it, only an
///   explanation a person can understand, never the code (see
///   `RichStateWording`). Without an explanation the one line is centred.
/// - ReplyShortened, the marker after the first 256 KiB of a reply:
///   `L(footnote) + 2·4`.
///
/// Neither has an input that can be late, held or refused, so every state
/// but `text` draws the one form.
final class RichHostFormView: RichComponentView {
    override func build(in bounds: CGRect) {
        if state == .text {
            addText(RichTextSpec(text: component.textForm(), style: .footnote, tone: RichPalette.inkSoft), frame: bounds)
            return
        }
        switch component {
        case .errorCell(let name, let code):
            addCard(bounds)
            let footnote = RichLayout.lineHeight(.footnote)
            let caption = RichLayout.lineHeight(.caption1)
            let x = RichLayout.cardPad
            let width = max(bounds.width - 2 * x, 0)
            let side = footnote
            let explanation = RichStateWording.explanation(code: code)
            let y = explanation == nil ? (bounds.height - footnote) / 2 : RichLayout.gapM
            addSymbol("exclamationmark.circle", tone: RichPalette.brick, pointSize: 12, frame: CGRect(x: x, y: y, width: side, height: footnote))
            addText(RichTextSpec(text: RichStateWording.couldNotShow(name), style: .footnote, maxLines: 1, tone: RichPalette.inkSoft),
                    frame: CGRect(x: x + side + 6, y: y, width: max(width - side - 6, 0), height: footnote))
            if let explanation {
                addText(RichTextSpec(text: explanation, style: .caption1, maxLines: 1, tone: RichPalette.inkFaint),
                        frame: CGRect(x: x + side + 6, y: y + footnote, width: max(width - side - 6, 0), height: caption))
            }
        case .replyShortened:
            let footnote = RichLayout.lineHeight(.footnote)
            let side = footnote
            addSymbol("scissors", tone: RichPalette.inkFaint, pointSize: 11, frame: CGRect(x: 0, y: RichLayout.gapS, width: side, height: footnote))
            addText(RichTextSpec(text: RichStateWording.replyShortened, style: .footnote, maxLines: 1, tone: RichPalette.inkFaint),
                    frame: CGRect(x: side + 4, y: RichLayout.gapS, width: max(bounds.width - side - 4, 0), height: footnote))
        default:
            break
        }
    }
}

/// Builds the view for one component at the size the library measured.
enum RichComponentViews {
    /// `prose` and `proseText` are a callout's Markdown children, already
    /// laid out by the prose path at `RichCalloutView.contentWidth`.
    @MainActor
    static func make(
        _ component: RichComponent, box: CGSize, state: RichComponentState,
        network: RichNetwork = .unknown, prose: UIView? = nil, proseText: String? = nil,
        typography: RichTextTypography = .reply
    ) -> RichComponentView {
        switch component {
        case .badge, .referenceChip, .citation:
            return RichChipView(component: component, measuredSize: box, state: state, typography: typography)
        case .styled:
            return RichStyledView(component: component, measuredSize: box, state: state, typography: typography)
        case .callout:
            return RichCalloutView(component: component, measuredSize: box, state: state,
                                   prose: prose, proseText: proseText, typography: typography)
        case .linkCard:
            return RichLinkCardView(component: component, measuredSize: box, state: state, network: network, typography: typography)
        case .image, .imageGroup, .map, .chart:
            return RichMediaFrameView(component: component, measuredSize: box, state: state, typography: typography)
        case .errorCell, .replyShortened:
            return RichHostFormView(component: component, measuredSize: box, state: state, typography: typography)
        }
    }
}
