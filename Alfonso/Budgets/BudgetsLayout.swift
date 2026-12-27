import UIKit

@MainActor
struct BudgetsLayout {
    typealias Period = BudgetsPresentation.Period
    let width: CGFloat
    let category: UIContentSizeCategory
    private let inset: CGFloat = 14
    private var inside: CGFloat { width - 2 * inset }

    private func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: MenuFurnitureLayout.rounded(size, weight),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    func section(_ title: String) -> MenuBox {
        MenuBox.section(title.uppercased(), width: width - 4, category: category, scales: true, header: true)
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

    func row(_ row: BudgetsPresentation.Row, asksFirst: Bool = false,
             share: Bool = false, notes: [String] = []) -> MenuBox {
        let artwork = icon(row.artwork)
        let titleWidth = inside - (artwork.map { $0.size.width + 10 } ?? 0)
        let name = MenuBox.text(row.name, font(16, .semibold, .body), PaperPalette.ink, width: titleWidth)
        let headline: MenuBox
        if row.today.reached || row.month.reached {
            let mark = limitMark(asksFirst: asksFirst, width: titleWidth)
            headline = name.size.width + 8 + mark.size.width <= titleWidth
                ? .line([name, mark], gap: 8)
                : .column([name, mark], gap: 4, width: titleWidth)
        } else {
            headline = name
        }
        let subtitle = row.detail.map { MenuBox.text($0, font(13, .regular, .footnote), PaperPalette.inkSoft, width: titleWidth) }
        let words = MenuBox.column([headline] + [subtitle].compactMap { $0 }, gap: 2, width: titleWidth)
        let title = MenuBox.line([artwork, words].compactMap { $0 }, gap: 10)

        let stacked = category.isAccessibilityCategory
        let columnGap: CGFloat = 24
        let columnWidth = stacked ? inside : (inside - columnGap) / 2
        let day = period(String(localized: .Budgets.budgetToday), row.today, share: share, width: columnWidth)
        let month = period(String(localized: .Budgets.budgetThisMonth), row.month, share: share, width: columnWidth)
        let periods = stacked ? MenuBox.column([day, month], gap: 12, width: inside)
            : .line([day, month], gap: columnGap, centered: false)
        let figures = MenuBox.column([title, periods], gap: 12, width: inside)
        let details = notes.map { MenuBox.text($0, font(13, .regular, .footnote), PaperPalette.inkSoft, width: inside, bodyLeading: true) }
        return MenuBox.column([figures] + details, gap: 8, width: inside)
            .inset(x: inset, top: 16, bottom: 16, width: width)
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

    private func period(_ title: String, _ reading: Period, share: Bool, width: CGFloat) -> MenuBox {
        let caption = MenuBox.text(title, font(13, .medium, .caption1), PaperPalette.inkSoft, width: width)
        let amount = reading.amount.map(Period.money)
        let valueFont = font(17, .semibold, .subheadline)
        let metaFont = font(15, .regular, .footnote)
        if share {
            let value = MenuBox.text(amount ?? "—", amount == nil ? metaFont : valueFont,
                amount == nil ? PaperPalette.inkSoft : PaperPalette.ink, width: width)
            return .column([caption, value], gap: 3, width: width).combined("\(title), \(amount ?? "—")")
        }
        let limitText = reading.limit.map { Period.money(Decimal($0)) } ?? String(localized: .Budgets.budgetNoLimit)
        let suffix = reading.limit == nil ? limitText : String(localized: .Budgets.budgetOf(limit: limitText))
        let value: MenuBox
        if let amount {
            let spent = MenuBox.text(amount, valueFont, reading.reached ? PaperPalette.brick : PaperPalette.ink, width: width)
            let maximum = MenuBox.text(suffix, metaFont, PaperPalette.inkSoft, width: width)
            if spent.size.width + 4 + maximum.size.width <= width {
                let y = max(0, MenuFurnitureLayout.align(valueFont.ascender - metaFont.ascender))
                value = .positioned([(spent, .zero), (maximum, CGPoint(x: spent.size.width + 4, y: y))],
                    width: width, height: max(spent.size.height, maximum.size.height + y))
            } else {
                value = .column([spent, maximum], gap: 2, width: width)
            }
        } else if reading.limit != nil {
            value = .text(limitText, valueFont, PaperPalette.ink, width: width)
        } else {
            value = .text(limitText, metaFont, PaperPalette.inkSoft, width: width)
        }
        let figures = MenuBox.column([caption, value], gap: 3, width: width)
            .combined([title, amount, amount == nil ? limitText : suffix].compactMap { $0 }.joined(separator: ", "))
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

    private func limitMark(asksFirst: Bool, width: CGFloat) -> MenuBox {
        let ink = asksFirst ? PaperPalette.warning : PaperPalette.brick
        let title = MenuBox.text(asksFirst ? String(localized: .Budgets.budgetMarkAsks) : String(localized: .Budgets.budgetMarkRefuses), font(11, .semibold, .caption2), ink,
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

    func atLimit(asksFirst: Bool) -> MenuBox {
        let title = asksFirst ? String(localized: .Budgets.budgetPolicyAsks) : String(localized: .Budgets.budgetPolicyRefuses)
        let description = asksFirst
            ? String(localized: .Budgets.budgetAsksHow)
            : String(localized: .Budgets.budgetRefusesText)
        let extra = asksFirst ? String(localized: .Budgets.budgetAsksExtra) : nil
        return policy(title, description, extra)
    }

    func whenUnreachable(computer: String, stopPaidWork: Bool, sharedMedia: Bool) -> MenuBox {
        let title = stopPaidWork ? String(localized: .Budgets.budgetStops(computer: computer)) : String(localized: .Budgets.budgetGoesOn(computer: computer))
        let description = stopPaidWork ? String(localized: .Budgets.budgetStopsText(computer: computer, again: computer))
            : String(localized: .Budgets.budgetGoesOnText)
        return policy(title, description, stopPaidWork && sharedMedia ? String(localized: .Budgets.budgetStopsMedia) : nil)
    }

    private func policy(_ title: String, _ description: String, _ extra: String?) -> MenuBox {
        let headline = MenuBox.text(title, font(16, .semibold, .body), PaperPalette.ink, width: inside, header: true)
        let body = [description, extra].compactMap { $0 }.map {
            MenuBox.text($0, font(14, .regular, .subheadline), PaperPalette.inkSoft, width: inside)
        }
        return card([MenuBox.column([headline] + body, gap: 7, width: inside).inset(x: inset, top: 16, bottom: 16, width: width)])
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
