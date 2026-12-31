import UIKit

@MainActor
struct FlowBrowserLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    let titleFont: UIFont
    let bodyFont: UIFont
    let metaFont: UIFont
    let badgeFont: UIFont
    /// In the rows of the lists.
    let rowFont: UIFont
    let sentenceFont: UIFont
    let linkFont: UIFont
    let smallFont: UIFont
    let trailingFont: UIFont
    private let factFont: UIFont
    private let valueFont: UIFont
    static let panel = PaperSurface.Style(radius: 18, fill: PaperPalette.card, border: .hairline, shadow: nil)

    init(width: CGFloat, category: UIContentSizeCategory) {
        self.width = width
        self.category = category
        titleFont = Self.font(17, .headline, weight: .semibold, rounded: true, category: category)
        bodyFont = Self.font(15, .body, category: category)
        metaFont = Self.font(12, .footnote, rounded: true, category: category)
        badgeFont = Self.font(12, .footnote, weight: .semibold, rounded: true, category: category)
        rowFont = Self.font(16, .callout, weight: .semibold, category: category)
        sentenceFont = Self.font(16, .callout, weight: .medium, category: category)
        linkFont = Self.font(16, .callout, category: category)
        smallFont = Self.font(13, .footnote, category: category)
        trailingFont = Self.font(15, .subheadline, category: category)
        factFont = Self.font(15, .subheadline, category: category)
        valueFont = Self.font(15, .subheadline, weight: .semibold, category: category)
    }

    func font(_ size: CGFloat, _ style: UIFont.TextStyle, weight: UIFont.Weight = .regular,
              rounded: Bool = false) -> UIFont {
        Self.font(size, style, weight: weight, rounded: rounded, category: category)
    }

    private static func font(_ size: CGFloat, _ style: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                             rounded: Bool = false, category: UIContentSizeCategory) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(
            for: PaperText.font(size, weight: weight, design: rounded ? .rounded : .default),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    func note(_ text: String, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(text, metaFont, color, width: width)
    }

    func heading(_ title: String) -> MenuBox {
        .text(title, font(14, .headline, weight: .semibold, rounded: true), PaperPalette.ink, width: width, header: true)
    }

    /// The heading of a card, in capitals. VoiceOver reads the word itself.
    func section(_ title: String) -> MenuBox {
        MenuBox.section(title.uppercased(with: .current), width: width - 8, category: category, scales: true)
            .combined(title, traits: .header).inset(x: 4, bottom: 8, width: width)
    }

    /// An id or a package's name, for somebody who has to give it to somebody else.
    func identifier(_ text: String) -> MenuBox {
        .text(text, .monospacedSystemFont(ofSize: metaFont.pointSize, weight: .regular), PaperPalette.inkSoft, width: width - 8, selectable: true)
            .inset(x: 4, width: width)
    }

    func hairline(width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let line = UIView()
            line.backgroundColor = PaperPalette.hairline
            return line
        }
    }

    private var metaCreature: CGFloat { InlineCreature.scaled(InlineCreature.side, .footnote, category) }

    /// One line of small text, with a creature before each Fonso's name in it.
    func meta(_ line: AgentNameLine, font: UIFont? = nil, width: CGFloat, creature: (String) -> UIImage?) -> MenuBox {
        .text(line, font ?? metaFont, PaperPalette.inkSoft, width: width, side: metaCreature, creature: creature)
    }

    /// A longer text that shows its first two lines until somebody asks for the rest. Large letters would leave two words of it, so then
    /// it stands there in full.
    func folded(_ text: String, isOpen: Bool, open: @escaping () -> Void) -> MenuBox {
        let inner = width - 8, whole = MenuBox.text(text, bodyFont, PaperPalette.inkSoft, width: inner).inset(x: 4, width: width)
        let room = 2 * bodyFont.lineHeight + 1
        guard !isOpen, !category.isAccessibilityCategory,
              PaperText.size(text, font: bodyFont, width: inner).height > room else { return whole }
        let more = String(localized: .Flows.flowMore)
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        func cut(_ count: Int) -> String {
            let start = words.prefix(count).joined(separator: " ")
            return start + (start.last.map(".!?。".contains) == true ? " " : "… ")
        }
        var (fits, tooLong) = (1, words.count)
        while tooLong - fits > 1 {
            let middle = (fits + tooLong) / 2
            if PaperText.size(cut(middle) + more, font: bodyFont, width: inner).height > room { tooLong = middle } else { fits = middle }
        }
        let shown = NSMutableAttributedString(string: cut(fits), attributes: [.font: bodyFont, .foregroundColor: PaperPalette.inkSoft])
        shown.append(NSAttributedString(string: more, attributes: [.font: bodyFont, .foregroundColor: PaperPalette.info]))
        let button = MenuBox.text(shown, spoken: text, width: inner).inset(x: 4, width: width).action(text, perform: open)
        return MenuBox(size: button.size) {
            let view = button.make()
            view.accessibilityHint = more
            return view
        }
    }

    /// Labelled values, one below the other in a card. A value that is only a Fonso's name has the creature to its left; a name inside a
    /// longer value has it inside the line.
    func facts(_ facts: [(String, [AgentNameLine])], currentVersion: Int? = nil,
               update: FlowPresentation.UpdateNotice? = nil, creature: (String) -> UIImage? = { _ in nil }) -> MenuBox {
        var rows = facts.map { fact($0.0, $0.1, creature: creature) }
        if let currentVersion {
            rows.append(fact(String(localized: .Flows.flowVersionNow), [AgentNameLine("\(currentVersion)")], update: update))
        } else if let update {
            rows.append(fact(String(localized: .Flows.flowUpdateLabel), [], update: update))
        }
        return card(rows)
    }

    func card(_ rows: [MenuBox]) -> MenuBox {
        let lined = rows.enumerated().map { index, row in
            index == 0 ? row : MenuBox.positioned([(row, .zero), (hairline(width: width), .zero)], width: width, height: row.size.height)
        }
        return MenuBox.column(lined, gap: 0, width: width).card(Self.panel)
    }

    /// The value stands at the right of its label where both have room in one line, and below it otherwise.
    func fact(_ title: String, _ values: [AgentNameLine], update: FlowPresentation.UpdateNotice? = nil,
              creature: (String) -> UIImage? = { _ in nil }) -> MenuBox {
        let inner = width - 32
        let label = MenuBox.text(title, factFont, PaperPalette.inkSoft, width: inner)
        let boxes = values.map { value($0, width: inner, creature: creature) }
        let spoken = ([title] + values.map(\.text) + (update.map { [$0.text] } ?? [])).joined(separator: ", ")
        let isShort = !category.isAccessibilityCategory && boxes.count == 1 && update == nil
        if isShort, let value = boxes.first, label.size.width + 14 + value.size.width <= inner, value.size.height < 2 * factFont.lineHeight {
            let height = max(46, label.size.height + 26)
            return MenuBox.positioned([(label, CGPoint(x: 16, y: (height - label.size.height) / 2)),
                                       (value, CGPoint(x: width - 16 - value.size.width, y: (height - value.size.height) / 2))],
                                      width: width, height: height).combined(spoken)
        }
        let lines = [label] + boxes + (update.map { [updateLine($0, width: inner)] } ?? [])
        return MenuBox.column(lines, gap: 4).inset(x: 16, top: 13, bottom: 13, width: width).combined(spoken)
    }

    /// A row of such a card that leads to a page.
    func link(_ title: String, open: @escaping () -> Void) -> MenuBox {
        let arrow = MenuBox.icon("chevron.right", size: 13, weight: .semibold, color: PaperPalette.inkFaint)
        let label = MenuBox.text(title, factFont, PaperPalette.ink, width: width - 32 - arrow.size.width - 10)
        let height = max(46, label.size.height + 26)
        return MenuBox.positioned([(label, CGPoint(x: 16, y: (height - label.size.height) / 2)),
                                   (arrow, CGPoint(x: width - 16 - arrow.size.width, y: (height - arrow.size.height) / 2))],
                                  width: width, height: height).action(title, perform: open)
    }

    private func value(_ line: AgentNameLine, width: CGFloat, creature: (String) -> UIImage?) -> MenuBox {
        if let name = line.names.first, name.location == 0, let image = creature(name.agentID) {
            let side = InlineCreature.scaled(20, .body, category)
            return .creature(image, side: side, gap: side * 0.3, font: valueFont, width: width) {
                .text(line.text, valueFont, PaperPalette.ink, width: $0)
            }
        }
        return .text(line, valueFont, PaperPalette.ink, width: width,
                     side: InlineCreature.scaled(InlineCreature.side, .body, category), creature: creature)
    }

    private func updateLine(_ update: FlowPresentation.UpdateNotice, width: CGFloat) -> MenuBox {
        .text(update.text, metaFont, update.tone == .warning ? PaperPalette.warning : PaperPalette.brick, width: width)
    }

    /// `lines` is how many of them it may take, or 0 for all.
    func text(_ text: String, _ font: UIFont, _ color: UIColor, width: CGFloat, lines: Int = 0,
              search: PermissionSearch) -> MenuBox {
        let ranges = search.ranges(in: text)
        let width = max(1, width)
        guard !ranges.isEmpty else { return .text(text, font, color, width: width, lines: lines) }
        let value = highlighted(text, font, ranges: ranges)
        var height = value.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        if lines > 0 { height = min(height, CGFloat(lines) * font.lineHeight) }
        return MenuBox(size: CGSize(width: width, height: ceil(height))) {
            let label = PaperText.label(text, color: color)
            label.font = font
            label.attributedText = value
            label.numberOfLines = lines
            label.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
            return label
        }
    }

    private func highlighted(_ text: String, _ font: UIFont, ranges: [NSRange]) -> NSMutableAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let value = NSMutableAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph])
        let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold))
        let emphasis = bold.map { UIFont(descriptor: $0, size: font.pointSize) }
            ?? .systemFont(ofSize: font.pointSize, weight: .bold)
        for range in ranges { value.addAttribute(.font, value: emphasis, range: range) }
        return value
    }
}
