import SignedKit
import UIKit

/// The pieces the history's list, an opened answer and the delete sheet are drawn from.
@MainActor
struct AnswerHistoryLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    let says: PermissionSays

    private static let inset: CGFloat = 16
    private static let creatureSide: CGFloat = 28
    private var inside: CGFloat { max(1, width - 2 * Self.inset) }
    private var stacked: Bool { category.isAccessibilityCategory }

    private func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont {
        PaperText.font(style, category: category, weight: weight)
    }

    func heading(_ title: PermissionText) -> MenuBox {
        MenuBox.section(title.text, width: width, category: category, scales: true, header: true).speaking(title.language)
    }

    func note(_ text: PermissionText) -> MenuBox {
        MenuBox.text(text.text, font(.footnote), PaperPalette.inkSoft, width: width).speaking(text.language)
    }

    /// One text of differently drawn parts, wrapped as a whole.
    static func runs(_ runs: [(text: String, font: UIFont, color: UIColor)], width: CGFloat) -> MenuBox {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString()
        for run in runs {
            text.append(NSAttributedString(string: run.text, attributes: [
                .font: run.font, .foregroundColor: run.color, .paragraphStyle: paragraph,
            ]))
        }
        let size = text.boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return MenuBox(size: CGSize(width: min(width, PaperText.drawingWidth(size.width)), height: ceil(size.height))) {
            let label = UILabel()
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.attributedText = text
            return label
        }
    }

    private static func picture(_ creature: UIImage?, side: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: side, height: side)) {
            let view = UIImageView(image: creature)
            view.contentMode = .scaleAspectFit
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
            return view
        }
    }

    // MARK: A row of the list

    /// The time stands beside the title, and below it at the accessibility
    /// sizes, where a column for it would leave the title no room.
    func row(_ row: AnswerHistoryList.Row, divider: Bool, open: @escaping () -> Void) -> MenuBox {
        let time = MenuBox.text(row.time.text, font(.footnote), PaperPalette.inkFaint, width: stacked ? inside : inside / 3)
        let textWidth = stacked ? inside : max(1, inside - Self.creatureSide - 12)
        let titleWidth = stacked ? textWidth : max(1, textWidth - time.size.width - 10)
        // The details have the whole title. At the largest sizes the time moves below it, leaving the full width for the title.
        let title = MenuBox.text(row.title.map(\.text).joined(separator: "\n"), font(.subheadline, .semibold),
                                 PaperPalette.ink, width: titleWidth, lines: stacked ? 0 : 3)
        var lines: [MenuBox]
        if stacked {
            lines = [title, time]
        } else {
            lines = [.positioned([(title, .zero), (time, CGPoint(x: textWidth - time.size.width, y: 1))],
                                 width: textWidth, height: max(title.size.height, time.size.height + 1))]
        }
        if !row.asker.isEmpty {
            lines.append(.text(row.asker.map(\.text).joined(separator: " · "), font(.footnote), PaperPalette.inkSoft, width: textWidth))
        }
        let answer = row.answer.map(\.text).joined(separator: "\n")
        let runs = [(answer, font(.footnote, .semibold), row.refusal ? PaperPalette.brick : PaperPalette.ink),
                    (answer.isEmpty ? row.by.text : " · \(row.by.text)", font(.footnote), PaperPalette.inkSoft)]
        lines.append(Self.runs(runs, width: textWidth))
        let text = MenuBox.column(lines, gap: 2, width: textWidth)
        let body: MenuBox
        if stacked {
            body = .column([row.creature.map { Self.picture($0, side: Self.creatureSide) }, text].compactMap { $0 }, gap: 6, width: inside)
        } else {
            // A row without a creature keeps its place, so that all titles start on one line.
            body = .positioned([(Self.picture(row.creature, side: Self.creatureSide), CGPoint(x: 0, y: 1)),
                                (text, CGPoint(x: Self.creatureSide + 12, y: 0))],
                               width: inside, height: max(text.size.height, Self.creatureSide + 1))
        }
        let content = ruled(body.inset(x: Self.inset, top: 12, bottom: 12, width: width), divider: divider)
        return content.action(row.spoken.map(\.text).joined(separator: ", "), perform: open).speaking(label: row.spoken)
    }

    private func ruled(_ box: MenuBox, divider: Bool) -> MenuBox {
        guard divider else { return box }
        return .column([box, SignInsLayout.rule(width: inside).inset(x: Self.inset, width: width)], gap: 0, width: width)
    }

    // MARK: An opened answer

    struct Fact {
        let label: [PermissionText]
        let value: NSAttributedString
    }

    func fact(_ detail: HistoryRules.Detail) -> Fact {
        let label = detail.label.map(says.history) ?? []
        let value = detail.reading.map { reading(says.history($0), font: font(.subheadline, .medium)) }
            ?? filed(detail.filed, command: detail.isCommand)
        return Fact(label: label, value: value)
    }

    func fact(_ label: PermissionText, _ text: [PermissionText]) -> Fact {
        Fact(label: [label], value: reading(text, font: font(.subheadline, .medium)))
    }

    func fact(_ labeled: HistoryRules.Labeled) -> Fact { fact(says(labeled.label), [says(labeled.words)]) }

    /// A value that doesn't fit beside its label goes below it, whole. Every value can be selected.
    func facts(_ facts: [Fact]) -> MenuBox {
        let rows = facts.enumerated().map { index, fact in
            ruled(self.fact(fact), divider: index < facts.count - 1)
        }
        return MenuBox.column(rows, gap: 0, width: width).card(.paper)
    }

    private func fact(_ fact: Fact) -> MenuBox {
        let labelFont = font(.subheadline)
        let gap: CGFloat = 16
        let words = fact.label.map(\.text).joined(separator: "\n")
        let label = MenuBox.text(words, labelFont, PaperPalette.inkSoft, width: inside).speaking(label: fact.label, separator: "\n")
        let natural = fact.value.string.contains(where: \.isNewline) ? CGFloat.greatestFiniteMagnitude : ceil(fact.value.size().width)
        let content: MenuBox
        if words.isEmpty {
            content = selectable(fact.value, width: inside)
        } else if fact.value.length == 0 {
            content = label
        } else if !stacked, SignInsLayout.natural(words, labelFont) + gap + natural + 1 <= inside {
            let value = selectable(fact.value, width: natural + 1)
            let height = max(label.size.height, value.size.height)
            content = .positioned([(label, CGPoint(x: 0, y: (height - label.size.height) / 2)),
                                   (value, CGPoint(x: inside - value.size.width, y: (height - value.size.height) / 2))],
                                  width: inside, height: height)
        } else {
            content = .column([label, selectable(fact.value, width: inside)], gap: 3, width: inside)
        }
        return content.inset(x: Self.inset, top: 12, bottom: 12, width: width)
    }

    func title(_ parts: [PermissionText], logo: MenuBox? = nil) -> MenuBox {
        let text = parts.map(\.text).joined(separator: "\n")
        guard let logo else {
            return MenuBox.text(text, font(.title3, .bold), PaperPalette.ink, width: width, header: true).speaking(label: parts, separator: "\n")
        }
        let gap: CGFloat = 10
        let textWidth = max(1, width - logo.size.width - gap)
        let words = MenuBox.text(text, font(.title3, .bold), PaperPalette.ink, width: textWidth, header: true).speaking(label: parts, separator: "\n")
        let height = max(logo.size.height, words.size.height)
        return .positioned([(logo, CGPoint(x: 0, y: (height - logo.size.height) / 2)),
                            (words, CGPoint(x: logo.size.width + gap, y: 0))], width: width, height: height)
    }

    func asked(_ text: [PermissionText], creature: UIImage?) -> MenuBox {
        let side: CGFloat = 22
        let words = MenuBox.text(text.map(\.text).joined(separator: " "), font(.footnote), PaperPalette.inkSoft,
                                 width: creature == nil || stacked ? width : max(1, width - side - 8)).speaking(label: text, separator: " ")
        guard let creature else { return words }
        let picture = Self.picture(creature, side: side)
        return stacked ? .column([picture, words], gap: 6, width: width) : .line([picture, words], gap: 8)
    }

    func prompt(_ paragraphs: [HistoryRules.Paragraph], instead text: HistoryRules.Reading?) -> MenuBox {
        let value = text.map { reading(says.history($0), font: font(.subheadline)) } ?? filed(paragraphs, command: false)
        return selectable(value, width: width)
    }

    func picked(_ items: [HistoryRules.Reading]) -> NSAttributedString {
        reading(items.flatMap(says.history), font: font(.subheadline))
    }

    private func reading(_ pieces: [PermissionText], font: UIFont) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: PermissionText.spoken(pieces, separator: "\n"))
        text.addAttributes([.font: font, .foregroundColor: PaperPalette.ink], range: NSRange(location: 0, length: text.length))
        return text
    }

    private func filed(_ paragraphs: [HistoryRules.Paragraph], command: Bool) -> NSAttributedString {
        let plain = font(.subheadline)
        let mono = UIFont.monospacedSystemFont(ofSize: plain.pointSize, weight: .regular)
        let text = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: command ? mono : plain, .foregroundColor: PaperPalette.ink, .accessibilitySpeechLanguage: "en"]
        for (index, paragraph) in paragraphs.enumerated() {
            if index != 0 { text.append(NSAttributedString(string: "\n", attributes: body)) }
            for part in paragraph.parts {
                var attributes = body
                let words: String
                switch part {
                case let .words(value): words = value
                case let .code(value):
                    words = value
                    attributes[.font] = mono
                case let .lookalike(value):
                    // The approval page also underlines letters that could be mistaken for others.
                    words = value
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                case .other: continue
                }
                text.append(NSAttributedString(string: words, attributes: attributes))
            }
        }
        return text
    }

    private func selectable(_ text: NSAttributedString, width: CGFloat) -> MenuBox {
        let text = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let size = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return MenuBox(size: CGSize(width: width, height: ceil(size.height))) {
            let view = UITextView()
            view.isEditable = false
            view.isScrollEnabled = false
            view.backgroundColor = .clear
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.textContainer.lineBreakMode = .byCharWrapping
            view.attributedText = text
            view.accessibilityAttributedLabel = text
            view.accessibilityTraits = .staticText
            return view
        }
    }
}
