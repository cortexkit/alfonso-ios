import UIKit

/// Someone a draft can mention: an agent, with its creature and a quiet line
/// saying where it lives; a person, who has no creature; or everyone in a
/// room.
package struct MentionTarget: Equatable {
    package enum Kind: Equatable {
        case agent
        case person
        case everyone
    }

    package let kind: Kind
    /// The name the mention writes after the "@" when the draft is sent: an
    /// agent's registry name exactly as the fleet lists it, a person's
    /// one-word name, or "all".
    package let name: String
    /// The quiet line under the name in the suggestion list.
    package let detail: String
    package let creature: UIImage?
    package let tint: CreatureTint

    package static func agent(_ name: String, detail: String, creature: UIImage?, tint: CreatureTint = .neutral) -> MentionTarget {
        MentionTarget(kind: .agent, name: name, detail: detail, creature: creature, tint: tint)
    }

    package static func person(_ name: String, detail: String) -> MentionTarget {
        MentionTarget(kind: .person, name: name, detail: detail, creature: nil, tint: .neutral)
    }

    /// Everyone in a room, written "@all".
    package static func everyone(detail: String = MentionWording.everyone) -> MentionTarget {
        MentionTarget(kind: .everyone, name: MentionWording.everyoneName, detail: detail, creature: nil, tint: .neutral)
    }

    /// The same target with another quiet line, as a room relabels the fleet's
    /// agents by whether a post wakes them.
    package func with(detail: String) -> MentionTarget {
        MentionTarget(kind: kind, name: name, detail: detail, creature: creature, tint: tint)
    }

    package static func == (lhs: MentionTarget, rhs: MentionTarget) -> Bool {
        lhs.kind == rhs.kind && lhs.name == rhs.name && lhs.detail == rhs.detail
            && lhs.creature === rhs.creature && lhs.tint == rhs.tint
    }

    package init(kind: Kind, name: String, detail: String, creature: UIImage?, tint: CreatureTint) {
        self.kind = kind
        self.name = name
        self.detail = detail
        self.creature = creature
        self.tint = tint
    }
}

/// The words the mention list and its chips use.
package enum MentionWording {
    /// The name that reaches every member of a room.
    package static let everyoneName = "all"
    package static let everyone = String(localized: .Mentions.writingEverybody)
    package static let member = String(localized: .Mentions.mentionMember)
    package static let outsidersHeading = String(localized: .Mentions.mentionOutsidersTitle)
    package static let outsider = String(localized: .Mentions.mentionOutsider)
}

/// The colours of a chip. An agent's chip takes its creature's hue, the same
/// hue `CreatureTint` gives its page, so the chip and the agent's page read as
/// one. A person's chip, everyone's, and an agent whose creature has no
/// colour stay in the page's warm greys.
package struct MentionChipColors {
    package let fill: UIColor
    package let ink: UIColor

    package init(target: MentionTarget) {
        if target.kind == .agent, let hue = target.tint.hue, let darkHue = target.tint.darkHue {
            let saturation = target.tint.accentSaturation
            ink = UIColor(
                light: UIColor(hue: hue, saturation: saturation, brightness: 0.52, alpha: 1),
                dark: UIColor(hue: darkHue, saturation: saturation * 0.7, brightness: 0.90, alpha: 1))
            fill = UIColor(
                light: UIColor(hue: hue, saturation: saturation, brightness: 0.70, alpha: 0.15),
                dark: UIColor(hue: darkHue, saturation: saturation, brightness: 0.85, alpha: 0.22))
        } else {
            ink = AgentPagePalette.UIColors.ink
            fill = UIColor(
                light: UIColor(red: 0.42, green: 0.40, blue: 0.375, alpha: 0.13),
                dark: UIColor(red: 0.925, green: 0.910, blue: 0.882, alpha: 0.14))
        }
    }
}

/// A mention drawn as one picture that stands in the text like a word: a
/// capsule exactly one line tall, from the font's descender to its ascender,
/// so a line holding a chip is as tall as a line without one. The name inside
/// is set in the text's own size, so its baseline is the line's baseline.
package enum MentionChip {
    /// Inside the capsule, between its edge and the creature.
    package static let creatureInset: CGFloat = 1.5
    package static let creatureGap: CGFloat = 4
    package static let sidePadding: CGFloat = 7

    /// The line the chip fills for `font`.
    package static func lineHeight(_ font: UIFont) -> CGFloat {
        font.ascender - font.descender
    }

    /// The name's type: the text's own size, a step heavier.
    package static func nameFont(for font: UIFont) -> UIFont {
        font.proseWeight(.semibold)
    }

    /// The chip's size for `target` in text set in `font`.
    package static func size(_ target: MentionTarget, font: UIFont) -> CGSize {
        let height = lineHeight(font)
        let name = (label(target) as NSString).size(withAttributes: [.font: nameFont(for: font)]).width
        let lead = target.creature == nil ? sidePadding : creatureInset + (height - creatureInset * 2) + creatureGap
        return CGSize(width: ceil(lead + name + sidePadding), height: height)
    }

    /// What the chip says: the name, or "@all" for everyone, which has no
    /// name of its own.
    package static func label(_ target: MentionTarget) -> String {
        target.kind == .everyone ? "@" + target.name : target.name
    }

    /// The chip drawn for one appearance. A picture holds one set of colours,
    /// so each appearance gets its own.
    package static func image(_ target: MentionTarget, font: UIFont, style: UIUserInterfaceStyle) -> UIImage {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let size = size(target, font: font)
        let colors = MentionChipColors(target: target)
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            colors.fill.resolvedColor(with: traits).setFill()
            UIBezierPath(roundedRect: bounds, cornerRadius: size.height / 2).fill()
            var x = sidePadding
            if let creature = target.creature {
                let side = size.height - creatureInset * 2
                let frame = CGRect(x: creatureInset, y: creatureInset, width: side, height: side)
                // A creature fills its square with its own background, so it is
                // cut to a circle that follows the capsule's round end.
                UIGraphicsGetCurrentContext()?.saveGState()
                UIBezierPath(ovalIn: frame).addClip()
                creature.draw(in: frame)
                UIGraphicsGetCurrentContext()?.restoreGState()
                x = frame.maxX + creatureGap
            }
            // Drawn from the top of the line, the name's baseline falls at the
            // ascender, where the surrounding text's baseline is.
            (label(target) as NSString).draw(at: CGPoint(x: x, y: 0), withAttributes: [
                .font: nameFont(for: font),
                .foregroundColor: colors.ink.resolvedColor(with: traits),
            ])
        }
    }

    /// The chip as text: one attachment character sitting on the baseline,
    /// carrying `attributes` (the field's font and colour) so the text typed
    /// after it keeps them.
    package static func attributed(
        _ target: MentionTarget, font: UIFont, attributes: [NSAttributedString.Key: Any] = [:]
    ) -> NSAttributedString {
        let text = NSMutableAttributedString(attachment: MentionChipAttachment(target: target, font: font))
        var kept = attributes
        kept[.attachment] = nil
        text.addAttributes(kept, range: NSRange(location: 0, length: text.length))
        return text
    }
}

/// A chip in a text view: one attachment character, so the text system
/// treats it as a single unit. One Backspace removes it whole and the caret
/// can stand before or after it, never inside. It remembers whom it names,
/// so the draft can be read back as plain "@name" text (`MentionDraft`).
package final class MentionChipAttachment: NSTextAttachment {
    package let target: MentionTarget
    /// The chip in both appearances. The asset hands an image view the
    /// right one when the appearance changes, and the drawing path below
    /// picks one by the appearance it draws in.
    private let asset: UIImageAsset?

    package init(target: MentionTarget, font: UIFont) {
        self.target = target
        let asset = UIImageAsset()
        self.asset = asset
        super.init(data: nil, ofType: nil)
        let light = MentionChip.image(target, font: font, style: .light)
        let dark = MentionChip.image(target, font: font, style: .dark)
        asset.register(light, with: UITraitCollection(userInterfaceStyle: .light))
        asset.register(dark, with: UITraitCollection(userInterfaceStyle: .dark))
        image = asset.image(with: UITraitCollection(userInterfaceStyle: .light))
        // From the descender up, so the capsule spans exactly one line and
        // the name inside shares the line's baseline.
        // Raster dimensions round up to whole pixels. Layout uses the font's
        // exact metrics so that rounding cannot make a chip's line taller.
        bounds = CGRect(x: 0, y: font.descender, width: light.size.width, height: MentionChip.lineHeight(font))
    }

    /// The room screen's transcript cells draw each chip once for the cell's
    /// current appearance (`DeferredMentionChip`) and pass that raster here, so
    /// the attachment keeps the mention's identity without drawing it again.
    package init(target: MentionTarget, raster: UIImage, bounds: CGRect) {
        self.target = target
        asset = nil
        super.init(data: nil, ofType: nil)
        image = raster
        self.bounds = bounds
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("in-memory draft only") }

    private func current() -> UIImage? {
        asset?.image(with: UITraitCollection.current)
    }

    package override func image(
        for imageBounds: CGRect, attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation, textContainer: NSTextContainer?
    ) -> UIImage? {
        current() ?? super.image(for: imageBounds, attributes: attributes, location: location, textContainer: textContainer)
    }

    package override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        current() ?? super.image(forBounds: imageBounds, textContainer: textContainer, characterIndex: charIndex)
    }
}
