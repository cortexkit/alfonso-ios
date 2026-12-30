import UIKit

@MainActor
struct BudgetsLayout {
    typealias Period = BudgetsPresentation.Period
    typealias Row = BudgetsPresentation.Row
    let width: CGFloat
    let category: UIContentSizeCategory
    private let inset: CGFloat = 14
    private var inside: CGFloat { width - 2 * inset }

    private func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: MenuFurnitureLayout.rounded(size, weight),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    func section(_ title: String) -> MenuBox {
        MenuBox.section(title.inCapitals, width: width - 4, category: category, scales: true, header: true)
            .inset(x: 2, bottom: 10, width: width)
    }

    func paragraph(_ words: String) -> MenuBox {
        .text(words, font(15, .regular, .body), PaperPalette.inkSoft, width: width - 4)
    }

    func note(_ words: String, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(words, font(13, .regular, .footnote), color, width: width - 4, bodyLeading: true)
    }

    func card(_ rows: [MenuBox]) -> MenuBox {
        let rule = MenuFurnitureLayout.rule(inside).inset(x: inset, width: width)
        let divided = rows.enumerated().flatMap { index, row in index == 0 ? [row] : [rule, row] }
        return .scrollGroup(divided, width: width, top: 0, style: .warm(radius: 22))
    }

    // MARK: Amounts

    /// The card at the top: what all paid work has cost today and this month.
    func overview(_ row: Row, asksFirst: Bool = false, note: String? = nil) -> MenuBox {
        let isStacked = category.isAccessibilityCategory, gap: CGFloat = 24
        let column = isStacked ? inside : (inside - gap) / 2
        let periods = [(String(localized: .Budgets.budgetToday), row.today), (String(localized: .Budgets.budgetThisMonth), row.month)].map { title, period in
            figures(title, period, valueFont: font(22, .semibold, .title2), saysNoLimit: true, width: column)
        }
        let mark = row.today.reached || row.month.reached ? limitMark(asksFirst: asksFirst, width: inside) : nil
        let words = note.map { MenuBox.text($0, font(13, .regular, .footnote), PaperPalette.inkSoft, width: inside, bodyLeading: true) }
        let amounts = isStacked ? MenuBox.column(periods, gap: 14, width: inside) : .line(periods, gap: gap, centered: false)
        return MenuBox.column([mark, amounts, words].compactMap(\.self), gap: 12, width: inside).inset(x: inset, top: 16, bottom: 16, width: width)
    }

    /// Where today's and this month's amounts stand in all rows of a card.
    struct Columns: Equatable {
        let day: CGFloat
        let month: CGFloat
        static let gap: CGFloat = 12
    }

    /// Nil where the amounts leave the names too little room. Then each row has its amounts below its name.
    func columns(for rows: [Row]) -> Columns? {
        guard !category.isAccessibilityCategory else { return nil }
        func widest(_ title: String, _ periods: [Period]) -> CGFloat {
            ([heading(title, width: inside)] + periods.flatMap { amountLines($0, width: inside) }).map(\.size.width).max() ?? 0
        }
        let columns = Columns(day: widest(String(localized: .Budgets.budgetToday), rows.map(\.today)),
                              month: widest(String(localized: .Budgets.budgetThisMonth), rows.map(\.month)))
        return inside - 42 - columns.day - columns.month - 2 * Columns.gap >= 96 ? columns : nil
    }

    private func heading(_ words: String, width: CGFloat) -> MenuBox {
        .text(words, font(13, .medium, .caption1), PaperPalette.inkSoft, width: width)
    }

    /// A section's title. The rows below say which amount is which to VoiceOver, so the two headings are only to look at.
    func section(_ title: String, columns: Columns?) -> MenuBox {
        guard let columns else { return section(title) }
        let day = heading(String(localized: .Budgets.budgetToday), width: columns.day)
        let month = heading(String(localized: .Budgets.budgetThisMonth), width: columns.month)
        let end = width - inset, monthStart = end - columns.month - Columns.gap
        let name = MenuBox.section(title.inCapitals, width: monthStart - columns.day - Columns.gap - 2, category: category, scales: true, header: true)
        let height = max(name.size.height, day.size.height)
        func hidden(_ box: MenuBox) -> MenuBox {
            MenuBox(size: box.size) {
                let view = box.make()
                view.isAccessibilityElement = false
                view.accessibilityElementsHidden = true
                return view
            }
        }
        return MenuBox.positioned([(name, CGPoint(x: 2, y: height - name.size.height)),
                                   (hidden(day), CGPoint(x: monthStart - day.size.width, y: height - day.size.height)),
                                   (hidden(month), CGPoint(x: end - month.size.width, y: height - month.size.height))], width: width, height: height)
            .inset(bottom: 10, width: width)
    }

    func row(_ row: Row, columns: Columns?, asksFirst: Bool = false) -> MenuBox {
        let artwork = icon(row.artwork)
        let amounts = columns.map { $0.day + $0.month + 2 * Columns.gap } ?? 0
        let nameWidth = inside - (artwork.map { $0.size.width + 10 } ?? 0) - amounts
        let mark = row.today.reached || row.month.reached ? limitMark(asksFirst: asksFirst, width: nameWidth) : nil
        let small = font(13, .regular, .footnote)
        let words = MenuBox.column([MenuBox.text(row.name, font(16, .semibold, .body), PaperPalette.ink, width: nameWidth), mark].compactMap(\.self)
            + row.warnings.map { .text($0, small, PaperPalette.warning, width: nameWidth) }
            + [row.detail].compactMap(\.self).map { .text($0, small, PaperPalette.inkSoft, width: nameWidth) }, gap: 2, width: nameWidth)
        let title = MenuBox.line([artwork, words].compactMap(\.self), gap: 10)
        guard let columns else {
            let periods = [(String(localized: .Budgets.budgetToday), row.today), (String(localized: .Budgets.budgetThisMonth), row.month)].map { title, period in
                figures(title, period, valueFont: font(17, .semibold, .subheadline), saysNoLimit: false, width: inside)
            }
            return MenuBox.column([title] + periods, gap: 12, width: inside).inset(x: inset, top: 16, bottom: 16, width: width)
        }
        func cell(_ period: Period, width: CGFloat) -> MenuBox {
            let lines = amountLines(period, width: width)
            var y: CGFloat = 0
            let pieces = lines.map { line in
                defer { y += line.size.height + 1 }
                return (line, CGPoint(x: width - line.size.width, y: y))
            }
            return .positioned(pieces, width: width, height: max(0, y - 1))
        }
        let day = cell(row.today, width: columns.day), month = cell(row.month, width: columns.month)
        let height = max(title.size.height, day.size.height, month.size.height)
        func middle(_ box: MenuBox) -> CGFloat { (height - box.size.height) / 2 }
        let monthStart = inside - columns.month, dayStart = monthStart - Columns.gap - columns.day
        let spoken = [row.name] + (mark == nil ? [] : [markText(asksFirst: asksFirst)]) + row.warnings + [row.detail].compactMap(\.self)
            + [spoken(String(localized: .Budgets.budgetToday), row.today), spoken(String(localized: .Budgets.budgetThisMonth), row.month)]
        return MenuBox.positioned([(title, CGPoint(x: 0, y: middle(title))), (day, CGPoint(x: dayStart, y: middle(day))),
                                   (month, CGPoint(x: monthStart, y: middle(month)))], width: inside, height: height)
            .inset(x: inset, top: 12, bottom: 12, width: width)
            .combined(spoken.joined(separator: ", "))
    }

    private func spoken(_ title: String, _ period: Period) -> String {
        [title, period.amount.map(Period.money) ?? "—", period.limitText.map { String(localized: .Budgets.budgetOf(limit: $0)) }]
            .compactMap(\.self).joined(separator: ", ")
    }

    /// An amount, with its limit below it.
    private func amountLines(_ period: Period, width: CGFloat) -> [MenuBox] {
        let limit = period.limitText.map {
            MenuBox.text(String(localized: .Budgets.budgetOf(limit: $0)), font(12.5, .regular, .caption1), PaperPalette.inkSoft, width: width, lines: 1)
        }
        guard let amount = period.amount.map(Period.money) else {
            return [.text("—", font(16, .regular, .body), PaperPalette.inkSoft, width: width, lines: 1), limit].compactMap(\.self)
        }
        let ink = switch period.tone {
        case .red: PaperPalette.brick
        case .amber: PaperPalette.warning
        case .green, nil: amount == Period.money(0) ? PaperPalette.inkSoft : PaperPalette.ink
        }
        return [.text(amount, font(16, .semibold, .body), ink, width: width, lines: 1), limit].compactMap(\.self)
    }

    /// What a row says at its right end, such as what happens at a limit.
    func fact(_ name: String, _ values: [String]) -> MenuBox {
        let valueFont = font(15, .semibold, .body), nameFont = font(15, .regular, .body)
        let natural = values.map { MenuBox.text($0, valueFont, PaperPalette.ink, width: inside).size.width }.max() ?? 0
        let isStacked = category.isAccessibilityCategory
        let valueWidth = isStacked ? inside : min(natural, inside * 0.55)
        let words = MenuBox.text(name, nameFont, PaperPalette.ink, width: isStacked ? inside : inside - valueWidth - 14)
        let answers = values.map { MenuBox.text($0, valueFont, PaperPalette.ink, width: valueWidth, alignment: isStacked ? .natural : .right) }
        let content: MenuBox
        if isStacked {
            content = .column([words] + answers, gap: 4, width: inside)
        } else {
            let height = answers.reduce(0) { $0 + $1.size.height }, all = max(height, words.size.height)
            var y = (all - height) / 2
            let pieces = answers.map { answer in
                defer { y += answer.size.height }
                return (answer, CGPoint(x: inside - answer.size.width, y: y))
            }
            content = .positioned([(words, CGPoint(x: 0, y: (all - words.size.height) / 2))] + pieces, width: inside, height: all)
        }
        return content.inset(x: inset, top: 14, bottom: 14, width: width).combined(([name] + values).joined(separator: ", "))
    }

    /// A row that leads to another page.
    func linkRow(_ words: String, open: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.right", size: 12, weight: .semibold, color: PaperPalette.inkFaint)
        let text = MenuBox.text(words, font(15, .regular, .body), PaperPalette.info, width: inside - chevron.size.width - 10)
        let height = max(text.size.height, chevron.size.height)
        return MenuBox.positioned([(text, CGPoint(x: 0, y: (height - text.size.height) / 2)),
                                   (chevron, CGPoint(x: inside - chevron.size.width, y: (height - chevron.size.height) / 2))], width: inside, height: height)
            .inset(x: inset, top: 14, bottom: 14, width: width).action(words, perform: open)
    }

    /// A row without amounts: a name over one or more lines of detail, for
    /// media rules and the media check.
    func plain(_ name: String, lines: [String], artwork: BudgetsPresentation.Artwork = .none,
               trailing: MenuBox? = nil) -> MenuBox {
        plain(name, lines: lines.map { AgentNameLine($0) }, creature: { _ in nil }, artwork: artwork, trailing: trailing)
    }

    /// The same row with a creature before each Fonso its lines name.
    func plain(_ name: String, lines: [AgentNameLine], creature: (String) -> UIImage?,
               artwork: BudgetsPresentation.Artwork, trailing: MenuBox? = nil) -> MenuBox {
        let leading = icon(artwork)
        let wordsWidth = inside - (leading.map { $0.size.width + 10 } ?? 0) - (trailing.map { $0.size.width + 10 } ?? 0)
        let title = MenuBox.text(name, font(16, .semibold, .body), PaperPalette.ink, width: wordsWidth)
        let details = lines.map {
            MenuBox.text($0, font(13, .regular, .footnote), PaperPalette.inkSoft, width: wordsWidth,
                         side: InlineCreature.scaled(InlineCreature.side, .footnote, category), creature: creature)
        }
        let words = MenuBox.column([title] + details, gap: 2, width: wordsWidth)
        return MenuBox.line([leading, words, trailing].compactMap { $0 }, gap: 10)
            .inset(x: inset, top: 16, bottom: 16, width: width)
            .combined(([name] + lines.map(\.text)).joined(separator: ", "))
    }

    /// One period with its name above it and its limit beside the amount, or below it where there is no room.
    private func figures(_ title: String, _ reading: Period, valueFont: UIFont, saysNoLimit: Bool, width: CGFloat) -> MenuBox {
        let small = font(15, .regular, .footnote)
        let amount = MenuBox.text(reading.amount.map(Period.money) ?? "—", valueFont, reading.reached ? PaperPalette.brick : PaperPalette.ink, width: width)
        let limit = reading.limitText.map { String(localized: .Budgets.budgetOf(limit: $0)) }
        let words = [heading(title, width: width), amount]
        var lines = words
        if let limit {
            let maximum = MenuBox.text(limit, small, PaperPalette.inkSoft, width: width)
            if amount.size.width + 4 + maximum.size.width <= width {
                let y = max(0, MenuFurnitureLayout.align(valueFont.ascender - small.ascender))
                lines[1] = .positioned([(amount, .zero), (maximum, CGPoint(x: amount.size.width + 4, y: y))], width: width,
                                       height: max(amount.size.height, maximum.size.height + y))
            } else {
                lines.append(maximum)
            }
        } else if saysNoLimit {
            lines.append(.text(String(localized: .Budgets.budgetNoLimitLine), font(13, .regular, .footnote), PaperPalette.inkSoft, width: width))
        }
        let spokenLimit = limit ?? (saysNoLimit ? String(localized: .Budgets.budgetNoLimitLine) : nil)
        let figures = MenuBox.column(lines, gap: 3, width: width)
            .combined([title, reading.amount.map(Period.money) ?? "—", spokenLimit].compactMap(\.self).joined(separator: ", "))
        guard let tone = reading.tone else { return figures }
        let color = switch tone {
        case .green: PaperPalette.moss
        case .amber: PaperPalette.warning
        case .red: PaperPalette.brick
        }
        return .column([figures, bar(width: width, fraction: reading.fraction, color: color)], gap: 8, width: width)
    }

    private func bar(width: CGFloat, fraction: CGFloat, color: UIColor) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 4)) {
            let track = UIView()
            track.backgroundColor = PaperPalette.hairline
            track.layer.cornerRadius = 2
            if fraction > 0 {
                let fill = UIView(frame: CGRect(x: 0, y: 0, width: width * fraction, height: 4))
                fill.backgroundColor = color
                fill.layer.cornerRadius = 2
                track.addSubview(fill)
            }
            return track
        }
    }

    private func markText(asksFirst: Bool) -> String {
        asksFirst ? String(localized: .Budgets.budgetMarkAsks) : String(localized: .Budgets.budgetMarkRefuses)
    }

    private func limitMark(asksFirst: Bool, width: CGFloat) -> MenuBox {
        let ink = asksFirst ? PaperPalette.warning : PaperPalette.brick
        let title = MenuBox.text(markText(asksFirst: asksFirst), font(11, .semibold, .caption2), ink,
            width: width - 14)
        let badge = title.inset(x: 7, top: 3, bottom: 3)
        return badge.card(MenuFurnitureLayout.edge(1, radius: badge.size.height / 2,
            fill: asksFirst ? PaperPalette.amberWash : ink.withAlphaComponent(0.08),
            border: asksFirst ? PaperPalette.amberLine : ink.withAlphaComponent(0.35), shadow: false))
    }

    private func icon(_ artwork: BudgetsPresentation.Artwork) -> MenuBox? {
        let side: CGFloat = 32
        switch artwork {
        case .creature(let image):
            return MenuFurnitureLayout.face(image, size: side)
        case .provider(let provider):
            let mark = MenuBox(size: CGSize(width: 16, height: 16)) {
                let view = ProviderLogoView(side: 16)
                view.tintColor = PaperPalette.inkSoft
                view.show(provider: provider)
                view.accessibilityElementsHidden = true
                return view
            }
            return tile(mark, side: side)
        case .symbol(let name):
            return tile(.icon(name, size: 15, color: PaperPalette.inkSoft), side: side)
        case .none:
            return nil
        }
    }

    private func tile(_ icon: MenuBox, side: CGFloat) -> MenuBox {
        icon.inset(top: (side - icon.size.height) / 2, bottom: (side - icon.size.height) / 2, width: side, centered: true)
            .card(MenuFurnitureLayout.edge(0, radius: 8, fill: PaperPalette.bubble, shadow: false))
    }

    func fold(_ title: String, unfolded: Bool, toggle: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon(unfolded ? "chevron.up" : "chevron.down", size: 12, weight: .semibold, color: PaperPalette.inkSoft)
        let name = MenuBox.text(title, font(15, .semibold, .subheadline), PaperPalette.ink, width: inside - 22)
        let height = max(name.size.height, chevron.size.height)
        return MenuBox.positioned([(name, .zero), (chevron, CGPoint(x: inside - chevron.size.width, y: (height - chevron.size.height) / 2))],
            width: inside, height: height).inset(x: inset, top: 16, bottom: 16, width: width)
            .action(title, value: unfolded ? String(localized: .Budgets.budgetFoldOpen) : String(localized: .Budgets.budgetFoldClosed), perform: toggle)
    }

    func inactive(_ name: String) -> MenuBox {
        MenuBox.text(name, font(14, .regular, .body), PaperPalette.ink, width: inside)
            .inset(x: inset, top: 16, bottom: 16, width: width)
    }

    func link(_ words: String, topPadding: CGFloat = 0, open: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.right", size: 10, weight: .semibold, color: PaperPalette.info)
        let text = MenuBox.text(words, font(13, .regular, .footnote), PaperPalette.info, width: width - 24, bodyLeading: true)
        return MenuBox.line([text, chevron], gap: 6).inset(x: 2, top: topPadding, bottom: 5, width: width)
            .action(words, perform: open)
    }

    /// The keys that no limit counts, each with the way to say how it is paid.
    func uncounted(_ keys: [BudgetsPresentation.UncountedKey], open: @escaping (String) -> Void) -> MenuBox {
        func say(_ key: BudgetsPresentation.UncountedKey, width: CGFloat) -> MenuBox {
            let words = String(localized: .Budgets.budgetSayHow)
            return MenuBox.capsule(words, font: font(13, .semibold, .footnote), width: width, compact: true) { open(key.credentialID) }
                .combined(keys.count == 1 ? words : "\(words), \(key.name)")
        }
        if let key = keys.first, keys.count == 1 {
            let line = String(localized: .Budgets.budgetUncounted(name: key.knownName, calls: key.count))
            return card([MenuBox.column([
                .text(line, font(15, .regular, .body), PaperPalette.ink, width: inside), say(key, width: inside),
            ], gap: 10, width: inside).inset(x: inset, top: 16, bottom: 16, width: width)])
        }
        let title = MenuBox.text(String(localized: .Budgets.budgetUncountedMany), font(15, .regular, .body),
                                 PaperPalette.ink, width: inside)
        return card([title.inset(x: inset, top: 16, bottom: 14, width: width)] + keys.map { key in
            let artwork = icon(key.artwork)
            let words = inside - (artwork.map { $0.size.width + 10 } ?? 0)
            let column = MenuBox.column([
                .text(key.name, font(16, .semibold, .body), PaperPalette.ink, width: words),
                .text(key.calls, font(13, .regular, .footnote), PaperPalette.inkSoft, width: words),
                say(key, width: words).inset(top: 6),
            ], gap: 2, width: words)
            return MenuBox.line([artwork, column].compactMap { $0 }, gap: 10, centered: false)
                .inset(x: inset, top: 14, bottom: 14, width: width)
        })
    }

    func event(_ event: BudgetsPresentation.EventRow, openCard: (() -> Void)?) -> MenuBox {
        let pending = openCard != nil
        let symbol = MenuBox.icon("pause.circle", size: 16, color: pending ? PaperPalette.warning : PaperPalette.inkSoft)
        let textWidth = inside - symbol.size.width - 9
        var lines: [MenuBox] = [
            .text(event.title, font(15, .medium, .body), PaperPalette.ink, width: textWidth),
            .text(event.detail, font(13, .regular, .footnote), pending ? PaperPalette.warning : PaperPalette.inkSoft, width: textWidth),
        ]
        if let openCard {
            lines.append(.capsule(String(localized: .Budgets.openCard), font: font(13, .semibold, .footnote), width: textWidth,
                compact: true, perform: openCard))
        }
        return MenuBox.line([symbol, .column(lines, gap: 5, width: textWidth)], gap: 9, centered: false)
            .inset(x: inset, top: 16, bottom: 16, width: width)
    }
}
