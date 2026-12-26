import UIKit

@MainActor
enum PhoneOperationsListLayout {
    static let card = PaperSurface.Style.warm(radius: 18)
    static let inset: CGFloat = 16

    struct Entry {
        let row: PhoneOperationsCopy.Row
        var open: (() -> Void)? = nil
    }

    static func group(_ entries: [Entry], width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let rows = entries.enumerated().map { index, entry in
            row(entry, width: width, category: category, grouped: true, divider: index < entries.count - 1)
        }
        return .scrollGroup(rows, width: width, top: 0, style: card)
    }

    static func row(_ entry: Entry, width: CGFloat, category: UIContentSizeCategory, grouped: Bool = false,
                    divider: Bool = false) -> MenuBox {
        let row = entry.row
        let inner = max(1, width - 2 * inset)
        let titleFont = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        let detailFont = PaperText.font(.footnote, category: category)
        let status = row.status.map { text(.init($0), font: detailFont, color: PaperPalette.inkSoft, width: inner) }
        let chevron = entry.open.map { _ in MenuBox.icon("chevron.forward", size: 11, weight: .semibold) }
        let badge = [status, chevron].compactMap { $0 }
        let side = badge.isEmpty ? nil : MenuBox.line(badge, gap: 10)
        let sideBySide = max(1, inner - (side.map { $0.size.width + 12 } ?? 0))
        let stacks = status != nil && (category.isAccessibilityCategory
            || widestWord(row.title.value, font: titleFont) > sideBySide)
        let textWidth = stacks ? max(1, inner - (chevron.map { $0.size.width + 12 } ?? 0)) : sideBySide
        let title = text(row.title, font: titleFont, color: PaperPalette.ink, width: textWidth)
        let description = row.detail.map { text($0, font: detailFont, color: PaperPalette.inkSoft, width: textWidth) }
        let words = MenuBox.column([title, description].compactMap { $0 }, gap: 3, width: textWidth)
        let content: MenuBox
        if stacks, let status {
            var top = [(words, CGPoint.zero)]
            if let chevron {
                top.append((chevron, CGPoint(x: inner - chevron.size.width, y: (words.size.height - chevron.size.height) / 2)))
            }
            let topLine = MenuBox.positioned(top, width: inner, height: words.size.height)
            let y = topLine.size.height + 5
            content = .positioned([(topLine, .zero), (status, CGPoint(x: inner - status.size.width, y: y))],
                                  width: inner, height: y + status.size.height)
        } else if let side {
            let height = max(words.size.height, side.size.height)
            content = .positioned([(words, CGPoint(x: 0, y: (height - words.size.height) / 2)),
                                   (side, CGPoint(x: inner - side.size.width, y: (height - side.size.height) / 2))],
                                  width: inner, height: height)
        } else {
            content = words
        }
        let vertical: CGFloat = if row.detail != nil { 16 + 2.0 / 3 }
            else if grouped && !category.isAccessibilityCategory { 16 + 1.0 / 6 }
            else { 16 }
        let height = content.size.height + 2 * vertical
        var pieces = [(content, CGPoint(x: inset, y: vertical))]
        if divider {
            let rule = MenuBox(size: CGSize(width: inner, height: 0.5)) {
                let view = UIView()
                view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.65)
                view.isAccessibilityElement = false
                return view
            }
            pieces.append((rule, CGPoint(x: inset, y: height - rule.size.height)))
        }
        let box = MenuBox.positioned(pieces, width: width, height: height)
        let label = [row.title.value, row.detail?.value].compactMap { $0 }.joined(separator: ", ")
        if let open = entry.open { return box.action(label, value: row.status, perform: open) }
        return box.combined([label, row.status].compactMap { $0 }.joined(separator: ", "))
    }

    static func text(_ text: PhoneOperationsCopy.Text, font: UIFont, color: UIColor, width: CGFloat,
                     header: Bool = false) -> MenuBox {
        let joiners = wordJoiners(in: text.value)
        if text.code == nil, widestWord(text.value, font: font) <= width {
            let protected = NSMutableString(string: text.value)
            for index in joiners { protected.insert("\u{2060}", at: index) }
            let box = MenuBox.text(protected as String, font, color, width: width, header: header, bodyLeading: true)
            guard !joiners.isEmpty else { return box }
            return MenuBox(size: box.size) {
                let label = box.make()
                label.accessibilityLabel = text.value
                return label
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let words = NSMutableAttributedString(string: text.value, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        if let code = text.code {
            words.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular),
                               range: NSRange(location: text.codeStart, length: code.utf16.count))
        }
        // A server-supplied identifier can be wider than the whole row. Fit
        // just that word, rather than breaking it or shrinking nearby copy.
        for token in text.value.split(whereSeparator: \.isWhitespace) {
            let range = NSRange(token.startIndex..<token.endIndex, in: text.value)
            guard let drawnFont = words.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont else { continue }
            let natural = wordWidth(String(token), font: drawnFont)
            if natural > width {
                words.addAttribute(.font, value: drawnFont.withSize(drawnFont.pointSize * width / (natural + 1)), range: range)
            }
        }
        for index in joiners { words.mutableString.insert("\u{2060}", at: index) }
        let extent = words.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return MenuBox(size: CGSize(width: min(width, ceil(extent.width) + 1), height: max(ceil(font.lineHeight), ceil(extent.height)))) {
            let label = PaperText.label(text.value, color: color, header: header)
            label.font = font
            label.attributedText = words
            label.accessibilityLabel = text.value
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            return label
        }
    }

    /// Word wrapping alone can split names at punctuation, such as a computer
    /// name's hyphen. Protect internal punctuation without changing the text
    /// VoiceOver reads. Offsets run backwards so inserting doesn't move them.
    private static func wordJoiners(in text: String) -> [Int] {
        var offsets: Set<Int> = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            for index in word.indices.dropFirst().dropLast() where
                text[index].unicodeScalars.contains(where: CharacterSet.punctuationCharacters.contains) {
                offsets.insert(index.utf16Offset(in: text))
                offsets.insert(text.index(after: index).utf16Offset(in: text))
            }
        }
        return offsets.sorted(by: >)
    }

    private static func widestWord(_ text: String, font: UIFont) -> CGFloat {
        text.split(whereSeparator: \.isWhitespace).map { wordWidth(String($0), font: font) }.max() ?? 0
    }

    private static func wordWidth(_ word: String, font: UIFont) -> CGFloat {
        (word as NSString).size(withAttributes: [.font: font]).width
    }
}
