import SignedKit
import UIKit

@MainActor
struct PermissionsLayout {
    typealias Rules = PermissionRules

    let width: CGFloat
    let category: UIContentSizeCategory
    let says: PermissionSays
    private var inside: CGFloat { max(1, width - 32) }
    private var stacked: Bool { category.isAccessibilityCategory }

    func note(_ text: String, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(text, PaperText.font(.caption1, category: category), color, width: width ?? self.width)
    }

    func heading(_ title: String) -> MenuBox {
        .section(title, width: width, category: category, scales: true, header: true)
    }

    /// What isn't known. `line` stands above it, for a list that has nothing in it.
    func notes(_ notes: [Rules.Heading], below line: SharedSentence? = nil) -> MenuBox {
        card((line.map { [note(says($0).text, width: inside).speaking($0.language)] } ?? []) + notes.map { note in
            let title = says(note.title), text = note.text.map { says($0) }
            return .column([self.note(title.text, width: inside, color: text == nil ? PaperPalette.inkSoft : PaperPalette.ink).speaking(title.language)]
                + (text.map { [self.note($0.text, width: inside).speaking($0.language)] } ?? []) + reasons(note.reasons, width: inside), gap: 2)
        })
    }

    /// Why computers say so, each below the words that it explains.
    private func reasons(_ reasons: [Rules.Reason], changes: Bool = false, naming: Bool? = nil, width: CGFloat) -> [MenuBox] {
        TroubleNote.of(reasons, changes: changes, naming: naming).map { reason in
            reason.box(.caption1, PaperPalette.inkSoft, width: width, category: category) { note($0, width: width) }
        }
    }

    /// What services have said after a revoke, or why it didn't work.
    func said(_ said: [Rules.Said]) -> MenuBox {
        card(said.map { one in
            let subject = says.whole(one.subject), message = says.whole(one.message), computer = says(one.computer)
            return .column([
                .text(subject.text, PaperText.font(.caption1, category: category, weight: .semibold), PaperPalette.ink, width: inside).speaking(subject.language),
                note(message.text, width: inside, color: PaperPalette.ink).speaking(message.language),
                note(computer.text, width: inside).speaking(computer.language),
            ] + reasons([one.reason].compactMap(\.self), changes: true, width: inside), gap: 2)
        })
    }

    private func card(_ rows: [MenuBox]) -> MenuBox {
        .column(rows, gap: 8).inset(x: 16, top: 16, bottom: 16, width: width).card(.paper)
    }

    /// A computer's permissions are from an older day. `dismiss` ends that on every device; it changes no permission.
    func restored(_ card: Rules.Restored, dismiss: @escaping () -> Void) -> MenuBox {
        let font = PaperText.font(.body, category: category)
        let icon = MenuBox.icon("exclamationmark.triangle", size: font.pointSize + 1, color: PaperPalette.amber)
        let textWidth = stacked ? inside : max(1, inside - icon.size.width - 12)
        let line = says(card.words)
        var pieces = [MenuBox.text(line.text, font, PaperPalette.ink, width: textWidth).speaking(line.language)]
        if let button = card.dismiss {
            pieces.append(.capsule(says(button).text, font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                   width: textWidth, perform: dismiss))
        }
        let words = MenuBox.column(pieces, gap: 12)
        let row: MenuBox = stacked ? .column([icon, words], gap: 8, width: inside)
            // The triangle stands beside the first line.
            : .positioned([(icon, CGPoint(x: 0, y: max(0, (font.lineHeight - icon.size.height) / 2))),
                           (words, CGPoint(x: icon.size.width + 12, y: 0))], width: inside, height: words.size.height)
        return row.inset(x: 16, top: 16, bottom: 16, width: width).card(.paper)
    }

    /// A holder in the list, or a heading of the results. `detailed` has the number in words below the name, as the Fonsos have it, and else
    /// it stands alone at the right. `counted` is off while no computer has been read: a zero would say that there are none.
    func link(_ holder: Rules.Holder, detailed: Bool, counted: Bool, creature: UIImage?, divider: Bool, perform: @escaping () -> Void) -> MenuBox {
        link(says(holder.title).text, detail: ((detailed ? [holder.countWords] : []) + [holder.identity, holder.note].compactMap(\.self)).map { says($0).text }
            .joined(separator: "\n").nilIfEmpty, count: detailed || !counted ? nil : "\(holder.count)", creature: creature, divider: divider, perform: perform)
    }

    func resultHeading(_ holder: Rules.Holder, creature: UIImage?, search: PermissionSearch, perform: @escaping () -> Void) -> MenuBox {
        resultHeading(says(holder.title).text, detail: holder.identity.map { says($0).text }, creature: creature, search: search, perform: perform)
    }

    func link(_ title: String, detail: String? = nil, count: String? = nil, creature: UIImage? = nil,
              divider: Bool = false, perform: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.right", size: 10, weight: .semibold)
        let number = count.map { note($0, width: inside / 3) }
        let tail = MenuBox.line([number, chevron].compactMap { $0 }, gap: 10)
        let headWidth = max(1, inside - (stacked ? 0 : tail.size.width + 10))
        let body = holder(title, detail: detail, creature: creature, search: nil, width: headWidth)
        let row: MenuBox
        if stacked {
            row = .column([body, trailing(tail, width: inside)], gap: 6, width: inside)
        } else {
            let height = max(body.size.height, tail.size.height)
            row = .positioned([(body, CGPoint(x: 0, y: (height - body.size.height) / 2)),
                               (tail, CGPoint(x: inside - tail.size.width, y: (height - tail.size.height) / 2))],
                              width: inside, height: height)
        }
        let padding: CGFloat = detail == nil ? 12 : 11.5
        let padded = ruled(row.inset(x: 16, top: padding, bottom: padding, width: width), divider: divider)
        return padded.action(title, value: detail ?? count, perform: perform)
    }

    func resultHeading(_ title: String, detail: String? = nil, creature: UIImage?, search: PermissionSearch,
                       perform: @escaping () -> Void) -> MenuBox {
        let heading = holder(title, detail: detail, creature: creature, search: search,
                             width: width - 4, imageSide: 32, imageGap: 8)
        let padding = creature == nil ? 0 : max(0, (36 - heading.size.height) / 2)
        return heading.inset(x: 3, top: padding, bottom: padding, width: width).action(title, value: detail, perform: perform)
    }

    private func holder(_ title: String, detail: String?, creature: UIImage?, search: PermissionSearch?,
                        width: CGFloat, imageSide: CGFloat = 36, imageGap: CGFloat = 10) -> MenuBox {
        let labelsWidth = max(1, width - (creature != nil && !stacked ? imageSide + imageGap : 0))
        var labels = [words(title, width: labelsWidth, search: search, weight: .semibold)]
        if let detail { labels.append(note(detail, width: labelsWidth)) }
        let text = MenuBox.column(labels, gap: 2)
        guard let creature else { return text }
        let image = MenuBox(size: CGSize(width: imageSide, height: imageSide)) {
            let view = UIImageView(image: creature)
            view.contentMode = .scaleAspectFit
            view.accessibilityElementsHidden = true
            return view
        }
        return stacked ? .column([image, text], gap: 6) : .line([image, text], gap: imageGap)
    }

    /// Text that does something, large enough for a finger.
    private func textButton(_ title: String, width: CGFloat, enabled: Bool = true, perform: @escaping () -> Void) -> MenuBox {
        let words = MenuBox.text(title, PaperText.font(.footnote, category: category, weight: .semibold), enabled ? PaperPalette.info : PaperPalette.inkFaint,
                                 width: width)
        let vertical = max(6, ceil((44 - words.size.height) / 2))
        return words.inset(x: 4, top: vertical, bottom: vertical).action(title, enabled: enabled, perform: perform)
    }

    /// Several rows of the page that wait on one computer: how many, and one press for all of them.
    func confirmAll(_ all: Rules.ConfirmAll, perform: @escaping () -> Void) -> MenuBox {
        let button = textButton(says(all.button).text, width: inside, perform: perform)
        let textWidth = stacked ? inside : max(1, inside - button.size.width - 10)
        let title = says(all.heading.title), more = all.heading.text.map { says($0) }
        let text = MenuBox.column([
            .text(title.text, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.amber, width: textWidth).speaking(title.language),
        ] + (more.map { [note($0.text, width: textWidth).speaking($0.language)] } ?? []), gap: 2)
        let row: MenuBox
        if stacked {
            row = .column([text, trailing(button, width: inside)], gap: 4, width: inside)
        } else {
            let height = max(text.size.height, button.size.height)
            row = .positioned([(text, CGPoint(x: 0, y: (height - text.size.height) / 2)),
                               (button, CGPoint(x: inside - button.size.width, y: (height - button.size.height) / 2))],
                              width: inside, height: height)
        }
        return row.inset(x: 16, top: 6, bottom: 6, width: width).card(.paper)
    }

    /// A card, and how far below its top each of its permissions begins.
    struct PermissionCard {
        let box: MenuBox
        let tops: [String: CGFloat]
    }

    /// One permission or refusal on its card. Those that end with it (`linked`) stand below it, each with its own buttons.
    /// `press` is behind the buttons, and `show` leads to the refusal that stops a row.
    func permission(_ row: Rules.Row, linked: [Rules.Row] = [], press: @escaping (Rules.Command, Rules.Row) -> Void,
                    show: @escaping (String) -> Void) -> PermissionCard {
        let mark = row.service == .gitHub && !stacked ? gitHubMark : nil
        let indent = mark.map { $0.size.width + 14 } ?? 0, inner = max(1, inside - indent)
        let first = beside(row, says: (row.title, row.lines), weight: .semibold, width: inner, press: { press($0, row) }, show: show)
        var pieces: [(box: MenuBox, gap: CGFloat, key: String?)] = [(first, 0, row.key)]
        if !linked.isEmpty {
            if let below = row.below {
                let words = says(below)
                pieces.append((.text(words.text, PaperText.font(.caption1, category: category, weight: .semibold), PaperPalette.inkSoft, width: inner)
                    .speaking(words.language), 12, nil))
            }
            for (index, child) in linked.enumerated() {
                if index > 0 { pieces.append((line(inner), 12, nil)) }
                let own = Self.own(child, below: row)
                pieces.append((beside(child, says: own, weight: .regular, width: inner, press: { press($0, child) }, show: show), 12, child.key))
            }
        }
        var y: CGFloat = 0, tops: [String: CGFloat] = [:], placed: [(MenuBox, CGPoint)] = mark.map { [($0, CGPoint(x: 0, y: 1))] } ?? []
        for piece in pieces {
            y += piece.gap
            // The card's top belongs to its first permission.
            if let key = piece.key { tops[key] = y == 0 ? 0 : y + 16 }
            placed.append((piece.box, CGPoint(x: indent, y: y)))
            y += piece.box.size.height
        }
        let content = MenuBox.positioned(placed, width: inside, height: y)
        return PermissionCard(box: content.inset(x: 16, top: 16, bottom: 16, width: width).card(.paper), tops: tops)
    }

    /// What `child` says beyond the permission above it on the same card. A service gives both the same title when they belong to one
    /// thing, and then what the child allows is its title.
    static func own(_ child: Rules.Row, below parent: Rules.Row) -> (title: Rules.Reading, lines: [Rules.Line]) {
        var lines = child.lines.filter { $0.role == .problem || !parent.lines.contains($0) }
        guard child.title == parent.title,
              let index = lines.firstIndex(where: { $0.role == .scope && $0.leadsTo == nil && $0.reasons.isEmpty }) else { return (child.title, lines) }
        return (lines.remove(at: index).says, lines)
    }

    private var gitHubMark: MenuBox? {
        guard let image = UIImage(named: "PhoneSignInGitHubBlack") else { return nil }
        let side = ceil(PaperText.font(.body, category: category).pointSize * 1.2)
        return MenuBox(size: CGSize(width: side, height: side)) {
            let view = UIImageView(image: image.withRenderingMode(.alwaysTemplate))
            view.contentMode = .scaleAspectFit
            view.tintColor = PaperPalette.ink
            view.accessibilityElementsHidden = true
            return view
        }
    }

    /// What a permission says, with its buttons at the right, or below it when the text is very large.
    private func beside(_ row: Rules.Row, says own: (title: Rules.Reading, lines: [Rules.Line]), weight: UIFont.Weight, width inside: CGFloat,
                        press: @escaping (Rules.Command) -> Void, show: @escaping (String) -> Void) -> MenuBox {
        let buttons = row.buttons.map { button -> MenuBox in
            let words = says(button.words).text
            guard button.command == .revoke else { return textButton(words, width: inside, enabled: !button.underWay) { press(button.command) } }
            return .capsule(words, font: PaperText.font(.footnote, category: category, weight: .semibold), width: inside, compact: true,
                            destructive: true, enabled: !button.underWay) { press(button.command) }
        }
        let button = buttons.dropFirst().reduce(buttons.first) { above, next in above.map { below($0, next) } }
        let sideBySide = button != nil && !stacked
        let labelsWidth = max(1, inside - (sideBySide ? (button?.size.width ?? 0) + 10 : 0))
        let body = facts(own, weight: weight, width: labelsWidth, search: nil, show: show)
        let content: MenuBox
        if let button, sideBySide {
            let height = max(body.size.height, button.size.height)
            content = .positioned([(body, CGPoint(x: 0, y: (height - body.size.height) / 2)),
                                   (button, CGPoint(x: inside - button.size.width, y: (height - button.size.height) / 2))],
                                  width: inside, height: height)
        } else if let button {
            content = .column([body, trailing(button, width: inside)], gap: 10, width: inside)
        } else {
            content = body
        }
        return withProblem(content, of: own.lines, width: inside)
    }

    /// The same in a list of results, where the whole row leads to the page of its holder.
    func result(_ row: Rules.Row, search: PermissionSearch, divider: Bool, open: @escaping () -> Void) -> MenuBox {
        let title = says.whole(row.title), value = row.lines.flatMap { says($0.says) }
        let box = withProblem(facts((row.title, row.lines), weight: .regular, width: inside, search: search, show: nil), of: row.lines, width: inside)
            .inset(x: 16, top: 12, bottom: 12, width: width)
        return ruled(box, divider: divider).action(title.text, value: value.map(\.text).joined(separator: ", "), perform: open)
            .speaking(label: [title], value: value)
    }

    /// The title and every line but the computer's own problem, in the order of the rules.
    /// Without `show` the row is one button, and then the reasons with their own buttons stand only on the page that it opens.
    private func facts(_ row: (title: Rules.Reading, lines: [Rules.Line]), weight: UIFont.Weight, width: CGFloat, search: PermissionSearch?,
                       show: ((String) -> Void)?) -> MenuBox {
        let title = says.whole(row.title), severalReasons = row.lines.flatMap(\.reasons).count > 1
        var facts = [words(title.text, width: width, search: search, weight: weight).speaking(title.language)]
        for line in row.lines where line.role != .problem {
            for part in says(line.says) {
                let color = line.role == .warning ? PaperPalette.amber : PaperPalette.inkSoft
                let box = words(part.text, width: width, search: search, weight: .regular, style: .caption1, color: color).speaking(part.language)
                if let show, let key = line.leadsTo { facts.append(box.action(part.text) { show(key) }.speaking(part.language)) } else { facts.append(box) }
            }
            if show != nil { facts += reasons(line.reasons, changes: true, naming: severalReasons, width: width) }
        }
        return .column(facts, gap: 4)
    }

    private func withProblem(_ content: MenuBox, of lines: [Rules.Line], width: CGFloat) -> MenuBox {
        let problems = lines.filter { $0.role == .problem }.flatMap { says($0.says) }
        return problems.isEmpty ? content : .column([content, line(width), problem(problems, width: width)], gap: 12, width: width)
    }

    private func words(_ text: String, width: CGFloat, search: PermissionSearch?, weight: UIFont.Weight,
                       style: UIFont.TextStyle = .body, color: UIColor = PaperPalette.ink) -> MenuBox {
        let font = PaperText.font(style, category: category, weight: weight)
        let ranges = search?.ranges(in: text) ?? []
        guard !ranges.isEmpty else { return .text(text, font, color, width: width) }
        let bold = PaperText.font(style, category: category, weight: .bold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let marked = NSMutableAttributedString(string: text,
            attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: color])
        for range in ranges { marked.addAttribute(.font, value: bold, range: range) }
        let size = marked.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return MenuBox(size: CGSize(width: min(width, PaperText.drawingWidth(size.width)), height: ceil(size.height))) {
            let label = UILabel()
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.attributedText = marked
            return label
        }
    }

    /// Two buttons of one row, both at its trailing edge.
    private func below(_ first: MenuBox, _ second: MenuBox) -> MenuBox {
        let width = max(first.size.width, second.size.width)
        return .column([trailing(first, width: width), trailing(second, width: width)], gap: 4, width: width)
    }

    private func trailing(_ box: MenuBox, width: CGFloat) -> MenuBox {
        .positioned([(box, CGPoint(x: max(0, width - box.size.width), y: 0))], width: width, height: box.size.height)
    }

    private func ruled(_ box: MenuBox, divider: Bool) -> MenuBox {
        divider ? .column([box, line(inside).inset(x: 16, width: width)], gap: 0, width: width) : box
    }

    private func line(_ width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
            view.accessibilityElementsHidden = true
            return view
        }
    }

    /// What the computer itself says is wrong, beside a warning triangle.
    private func problem(_ parts: [PermissionText], width inside: CGFloat) -> MenuBox {
        let font = PaperText.font(.footnote, category: category)
        let icon = MenuBox.icon("exclamationmark.triangle", size: font.pointSize + 2, color: PaperPalette.amber)
        let textWidth = max(1, inside - icon.size.width - 8)
        let text = MenuBox.column(parts.map { .text($0.text, font, PaperPalette.ink, width: textWidth).speaking($0.language) }, gap: 2)
        // The triangle stands beside the first line.
        let below = max(0, (font.lineHeight - icon.size.height) / 2)
        return .positioned([(icon, CGPoint(x: 0, y: below)), (text, CGPoint(x: icon.size.width + 8, y: 0))],
                           width: inside, height: max(text.size.height, below + icon.size.height))
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
