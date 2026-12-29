import UIKit

/// The pieces the history's list, an opened answer and the delete sheet are drawn from.
@MainActor
struct AnswerHistoryLayout {
    let width: CGFloat
    let category: UIContentSizeCategory

    private static let inset: CGFloat = 16
    private static let creatureSide: CGFloat = 28
    private var inside: CGFloat { max(1, width - 2 * Self.inset) }
    private var stacked: Bool { category.isAccessibilityCategory }

    private func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont {
        PaperText.font(style, category: category, weight: weight)
    }

    func heading(_ title: String) -> MenuBox {
        .section(title, width: width, category: category, scales: true, header: true)
    }

    func note(_ text: String) -> MenuBox {
        .text(text, font(.footnote), PaperPalette.inkSoft, width: width)
    }

    func note(_ note: TroubleNote) -> MenuBox {
        note.box(.footnote, PaperPalette.inkSoft, width: width, category: category) { self.note($0) }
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
        let time = MenuBox.text(row.time, font(.footnote), PaperPalette.inkFaint, width: stacked ? inside : inside / 3)
        let textWidth = stacked ? inside : max(1, inside - Self.creatureSide - 12)
        let titleWidth = stacked ? textWidth : max(1, textWidth - time.size.width - 10)
        // A permission can take several hundred characters to say. Its own page has all of them. The largest letters need more lines for the same words.
        let title = MenuBox.text(row.title, font(.subheadline, .semibold), PaperPalette.ink, width: titleWidth, lines: stacked ? 10 : 3)
        var lines: [MenuBox]
        if stacked {
            lines = [title, time]
        } else {
            lines = [.positioned([(title, .zero), (time, CGPoint(x: textWidth - time.size.width, y: 1))],
                                 width: textWidth, height: max(title.size.height, time.size.height + 1))]
        }
        if let asker = row.asker { lines.append(.text(asker, font(.footnote), PaperPalette.inkSoft, width: textWidth)) }
        if row.answer != nil || row.place != nil {
            var runs: [(text: String, font: UIFont, color: UIColor)] = []
            if let answer = row.answer {
                let color: UIColor = switch row.tone {
                case .grant: PaperPalette.ink
                case .refusal: PaperPalette.brick
                case .neutral: PaperPalette.inkSoft
                }
                runs.append((answer, font(.footnote, .semibold), color))
            }
            if let place = row.place {
                runs.append((runs.isEmpty ? place : " · \(place)", font(.footnote), PaperPalette.inkSoft))
            }
            lines.append(Self.runs(runs, width: textWidth))
        }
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
        let box = row.opens ? content.action(row.spoken, perform: open) : content.combined(row.spoken)
        return box.speaking(label: row.spokenParts)
    }

    private func ruled(_ box: MenuBox, divider: Bool) -> MenuBox {
        guard divider else { return box }
        return .column([box, SignInsLayout.rule(width: inside).inset(x: Self.inset, width: width)], gap: 0, width: width)
    }

    // MARK: An opened answer

    /// A value that doesn't fit beside its label goes below it, whole. Every
    /// value can be selected.
    func facts(_ facts: [AnswerHistoryText.Fact]) -> MenuBox {
        let rows = facts.enumerated().map { index, fact in
            ruled(self.fact(fact), divider: index < facts.count - 1)
        }
        return MenuBox.column(rows, gap: 0, width: width).card(.paper)
    }

    private func fact(_ fact: AnswerHistoryText.Fact) -> MenuBox {
        // Approval cards set commands in the monospaced system font at body (subheadline)
        // point size; here it scales with the page's text size like the plain values do.
        let labelFont = font(.subheadline)
        let valueFont = fact.code ? UIFont.monospacedSystemFont(ofSize: labelFont.pointSize, weight: .regular) : font(.subheadline, .medium)
        let gap: CGFloat = 16
        let label = MenuBox.text(fact.label.text, labelFont, PaperPalette.inkSoft, width: inside).speaking(fact.label.language)
        let natural = fact.value.text.contains(where: \.isNewline) ? CGFloat.greatestFiniteMagnitude : SignInsLayout.natural(fact.value.text, valueFont)
        func valueBox(width: CGFloat) -> MenuBox {
            let box = MenuBox.text(fact.value.text, valueFont, PaperPalette.ink, width: width, selectable: true)
            return fact.picked.isEmpty ? box.speaking(fact.value.language) : box.speaking(label: fact.picked, separator: "\n")
        }
        let content: MenuBox
        if fact.value.text.isEmpty {
            content = label
        } else if !stacked, SignInsLayout.natural(fact.label.text, labelFont) + gap + natural + 1 <= inside {
            let value = valueBox(width: natural + 1)
            let height = max(label.size.height, value.size.height)
            content = .positioned([(label, CGPoint(x: 0, y: (height - label.size.height) / 2)),
                                   (value, CGPoint(x: inside - value.size.width, y: (height - value.size.height) / 2))],
                                  width: inside, height: height)
        } else {
            content = .column([label, valueBox(width: inside)], gap: 3, width: inside)
        }
        return content.inset(x: Self.inset, top: 12, bottom: 12, width: width)
    }

    func title(_ text: PermissionText, logo: MenuBox? = nil) -> MenuBox {
        guard let logo else { return MenuBox.text(text.text, font(.title3, .bold), PaperPalette.ink, width: width, header: true).speaking(text.language) }
        let gap: CGFloat = 10
        let textWidth = max(1, width - logo.size.width - gap)
        let words = MenuBox.text(text.text, font(.title3, .bold), PaperPalette.ink, width: textWidth, header: true).speaking(text.language)
        let height = max(logo.size.height, words.size.height)
        return .positioned([(logo, CGPoint(x: 0, y: (height - logo.size.height) / 2)),
                            (words, CGPoint(x: logo.size.width + gap, y: 0))], width: width, height: height)
    }

    func asked(_ text: String, creature: UIImage?) -> MenuBox {
        let side: CGFloat = 22
        let words = MenuBox.text(text, font(.footnote), PaperPalette.inkSoft, width: creature == nil || stacked ? width : max(1, width - side - 8))
        guard let creature else { return words }
        let picture = Self.picture(creature, side: side)
        return stacked ? .column([picture, words], gap: 6, width: width) : .line([picture, words], gap: 8)
    }

    func prompt(_ text: PermissionText) -> MenuBox {
        MenuBox.text(text.text, font(.subheadline), PaperPalette.ink, width: width, selectable: true).speaking(text.language)
    }
}
