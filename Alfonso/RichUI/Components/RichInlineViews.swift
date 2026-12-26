import UIKit

/// Badge, ReferenceChip and Citation: a capsule around one caption1 line,
/// placed in prose as a fixed-size box. Height `L(caption1) + 2·2`; the
/// width is the library's `TW(label) + 2·pad`, cut to the line.
final class RichChipView: RichComponentView {
    private var horizontalPad: CGFloat {
        if case .badge = component { return RichLayout.badgePadH }
        return RichLayout.chipPadH
    }

    private var label: String {
        switch component {
        case .badge(_, let label), .referenceChip(let label): label
        case .citation(let index): String(index)
        default: ""
        }
    }

    private var tone: RichTone {
        if case .badge(let tone, _) = component { return tone }
        return .neutral
    }

    override func build(in bounds: CGRect) {
        let textFrame = CGRect(
            x: horizontalPad, y: RichLayout.badgePadV,
            width: max(bounds.width - 2 * horizontalPad, 0),
            height: min(RichLayout.lineHeight(.caption1), bounds.height)
        )
        let radius = bounds.height / 2
        switch state {
        case .ready:
            addBox(bounds, fill: tone.wash, radius: radius)
            addText(RichTextSpec(text: label, style: .caption1, maxLines: 1, tone: tone.ink), frame: textFrame)
        case .loading, .held:
            // The pending tint: the chip's own shape and label, quieter. The
            // label is known before the data is, as a citation's number is.
            addBox(bounds, fill: RichPalette.faint(RichPalette.hairline, alpha: 0.5), border: RichPalette.hairline, radius: radius)
            addText(RichTextSpec(text: label, style: .caption1, maxLines: 1, tone: RichPalette.inkFaint), frame: textFrame)
        case .unavailable:
            // The same chip, dimmed.
            let chip = addBox(bounds, fill: RichPalette.hairline, radius: radius)
            chip.alpha = 0.5
            addText(RichTextSpec(text: label, style: .caption1, maxLines: 1, tone: RichPalette.inkFaint), frame: textFrame)
        case .error:
            // The chip keeps its label, marked in the danger tone; the code
            // is for the agent and never drawn.
            addBox(bounds, fill: RichTone.danger.wash, radius: radius)
            addText(RichTextSpec(text: label, style: .caption1, maxLines: 1, tone: RichPalette.brick), frame: textFrame)
        case .over:
            addBox(bounds, fill: RichPalette.hairline, radius: radius)
            addText(RichTextSpec(text: RichStateWording.over, style: .caption1, maxLines: 1, tone: RichPalette.inkFaint), frame: textFrame)
        case .text:
            addText(RichTextSpec(text: component.textForm(), style: .caption1, maxLines: 1, tone: RichPalette.inkSoft),
                    frame: CGRect(x: 0, y: RichLayout.badgePadV, width: bounds.width, height: textFrame.height))
        }
    }
}

/// Styled: coloured text inside a paragraph. The tone changes colour only,
/// never metrics (catalog `Styled.geo`), so the library leaves its height to
/// the prose measurer. Drawn on its own it is a body paragraph whose box is
/// `T(text, body, W, ∞)`, which `measuredSize(text:width:)` gives.
final class RichStyledView: RichComponentView {
    static func measuredSize(text: String, width: CGFloat) -> CGSize {
        CGSize(width: width, height: ceil(measurer.t(text, style: .body, width: width, maxLines: nil)))
    }

    /// The attributes a prose builder adds to a Styled run.
    static func foregroundColor(for tone: RichTone) -> UIColor { tone.ink }

    override func build(in bounds: CGRect) {
        guard case .styled(let tone, let text) = component else { return }
        switch state {
        case .ready:
            addText(RichTextSpec(text: text, style: .body, tone: tone.ink), frame: bounds)
        case .loading:
            addPlaceholderBars(in: bounds, pitch: RichLayout.lineHeight(.body, typography: typography))
        case .text:
            addTextForm(in: bounds)
        default:
            if let face = face(for: state) { addFace(face, in: bounds) }
        }
    }
}
