import UIKit

/// Draws a Fonso's creature beside its name: inside a line of text, or to the left of a value or title.
/// Without a creature for the Fonso, only the text is drawn and nothing about it changes.
@MainActor
enum InlineCreature {
    /// The creature's side inside a line of text at the default text size. The gap to the name is a quarter of it.
    static let side: CGFloat = 16
    /// Keeps a line from breaking between the creature and the name. It has no width and isn't spoken.
    private static let joiner = "\u{2060}"

    /// `side` grown with the text beside it, in whole pixels so the picture stays sharp.
    static func scaled(_ side: CGFloat = InlineCreature.side, _ style: UIFont.TextStyle, _ category: UIContentSizeCategory) -> CGFloat {
        MenuFurnitureLayout.align(UIFontMetrics(forTextStyle: style)
            .scaledValue(for: side, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)))
    }

    /// `base` with a creature before each name the phone has one for, or nil when it has none.
    static func place(_ names: [AgentNameLine.Name], in base: NSAttributedString, side: CGFloat,
                      creature: (String) -> UIImage?) -> NSAttributedString? {
        let pictures = names.compactMap { name in creature(name.agentID).map { (name.location, $0) } }
        guard !pictures.isEmpty else { return nil }
        let text = NSMutableAttributedString(attributedString: base)
        // From the end, so that an earlier name's place stays right.
        for (location, image) in pictures.reversed() where location < base.length {
            var attributes = base.attributes(at: location, effectiveRange: nil)
            attributes[.kern] = nil
            let font = attributes[.font] as? UIFont ?? .systemFont(ofSize: UIFont.systemFontSize)
            let piece = NSMutableAttributedString(attachment: attachment(image, font: font, side: side))
            piece.append(NSAttributedString(string: joiner))
            piece.addAttributes(attributes, range: NSRange(location: 0, length: piece.length))
            text.insert(piece, at: location)
        }
        return text
    }

    /// Shows the line in a label whose font, color and line count are already set. Returns whether a creature
    /// is in it; otherwise the label has the plain text.
    @discardableResult
    static func show(_ line: AgentNameLine, in label: UILabel, side: CGFloat, tracking: CGFloat = 0,
                     creature: (String) -> UIImage?) -> Bool {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        paragraph.lineBreakMode = label.numberOfLines == 1 ? .byTruncatingTail : .byWordWrapping
        var attributes = PaperText.attributes(font: label.font, tracking: tracking)
        attributes[.foregroundColor] = label.textColor
        attributes[.paragraphStyle] = paragraph
        let base = NSAttributedString(string: line.text, attributes: attributes)
        guard let text = place(line.names, in: base, side: side, creature: creature) else {
            label.text = line.text
            label.accessibilityLabel = nil
            return false
        }
        show(text, spoken: line.text, in: label)
        return true
    }

    /// Shows a label that is only a Fonso's name.
    static func show(name: String, creature: UIImage?, in label: UILabel, side: CGFloat) {
        show(AgentNameLine(name: name, agentID: name), in: label, side: side) { _ in creature }
    }

    /// VoiceOver reads the words alone. It would otherwise announce the picture as an attachment.
    static func show(_ text: NSAttributedString, spoken: String, in label: UILabel) {
        label.attributedText = text
        label.accessibilityLabel = spoken
    }

    /// The label's own measurement. A creature can be taller than the line it stands in, so the font's line
    /// height isn't the height of the drawn line.
    static func size(of label: UILabel, width: CGFloat) -> CGSize {
        let width = max(1, width)
        let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: min(width, PaperText.drawingWidth(size.width)), height: PaperText.drawingWidth(size.height))
    }

    /// How far the creature reaches past the font's own line, above and below.
    static func overflow(font: UIFont, side: CGFloat) -> (above: CGFloat, below: CGFloat) {
        let bottom = (font.xHeight - side) / 2
        return (max(0, bottom + side - font.ascender), max(0, font.descender - bottom))
    }

    private static func attachment(_ image: UIImage, font: UIFont, side: CGFloat) -> NSTextAttachment {
        let size = CGSize(width: side + MenuFurnitureLayout.align(side / 4), height: side)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let attachment = NSTextAttachment()
        // The gap is part of the picture: spacing set on an attachment character isn't reliable in a label.
        attachment.image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let fit = min(side / max(1, image.size.width), side / max(1, image.size.height))
            let drawn = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }.withRenderingMode(.alwaysOriginal)
        // Attachments are placed from the baseline, so this centres the creature on the lowercase letters.
        attachment.bounds = CGRect(x: 0, y: (font.xHeight - side) / 2, width: size.width, height: side)
        return attachment
    }
}

@MainActor
extension MenuBox {
    /// Text with a creature before each Fonso's name in it. Without one it is the same box as plain text.
    static func text(_ line: AgentNameLine, _ font: UIFont, _ color: UIColor, width: CGFloat, side: CGFloat,
                     creature: (String) -> UIImage?) -> Self {
        guard line.names.contains(where: { creature($0.agentID) != nil }) else {
            return .text(line.text, font, color, width: width)
        }
        func label() -> UILabel {
            let label = PaperText.label("", color: color)
            label.font = font
            return label
        }
        let measured = label()
        InlineCreature.show(line, in: measured, side: side, creature: creature)
        return .text(measured.attributedText ?? NSAttributedString(string: line.text), spoken: line.text,
                     size: InlineCreature.size(of: measured, width: width), label: label)
    }

    /// Text that already has its creatures and attributes.
    static func text(_ text: NSAttributedString, spoken: String, width: CGFloat) -> Self {
        let measured = PaperText.label("")
        InlineCreature.show(text, spoken: spoken, in: measured)
        return .text(text, spoken: spoken, size: InlineCreature.size(of: measured, width: width)) { PaperText.label("") }
    }

    private static func text(_ text: NSAttributedString, spoken: String, size: CGSize, label: @escaping () -> UILabel) -> Self {
        Self(size: size) {
            let label = label()
            InlineCreature.show(text, spoken: spoken, in: label)
            return label
        }
    }

    /// A creature to the left of `text`, centred on its first line. The box is as tall as the text alone, so a
    /// creature that is taller than one line doesn't move the rows around it.
    static func creature(_ image: UIImage, side: CGFloat, gap: CGFloat, font: UIFont, width: CGFloat,
                         text: (CGFloat) -> MenuBox) -> Self {
        let words = text(max(1, width - side - gap))
        let picture = MenuBox(size: CGSize(width: side, height: side)) {
            let view = CreatureImageView(side: side, shape: .natural, image: image)
            view.accessibilityElementsHidden = true
            return view
        }
        return .positioned([(picture, CGPoint(x: 0, y: (font.lineHeight - side) / 2)), (words, CGPoint(x: side + gap, y: 0))],
                           width: side + gap + words.size.width, height: words.size.height)
    }
}
