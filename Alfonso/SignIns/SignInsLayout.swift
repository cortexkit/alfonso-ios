import UIKit

/// The pieces the Sign-ins & keys pages are drawn from, in the paper look of
/// the Settings and Secrets pages: cards of label and value rows, a card of
/// full-width actions, and a plain sentence under a card.
@MainActor
enum SignInsLayout {
    static let card = PaperSurface.Style.warm(radius: 18)
    static let inset: CGFloat = 16
    /// The action card stands further below the card above it than other cards.
    static let actionGap: CGFloat = 36
    static let cardGap: CGFloat = 24

    static func labelFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
    }

    static func valueFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.subheadline, category: category)
    }

    static func detailFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category)
    }

    // MARK: Fact rows

    enum Trailing: Equatable { case none, chevron, outward }

    /// One label and value row. A row that opens something ends in a chevron,
    /// or an outward arrow when it leaves the app.
    struct Fact {
        let label: String
        var labelColor: UIColor = PaperPalette.ink
        var symbol: String? = nil
        var value: String? = nil
        var detail: String? = nil
        var trailing: Trailing = .none
        var open: (() -> Void)? = nil
    }

    static func factCard(_ facts: [Fact], width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let rows = facts.enumerated().map { index, fact in
            factRow(fact, width: width, category: category, divider: index < facts.count - 1)
        }
        return MenuBox.column(rows, gap: 0, width: width).card(card)
    }

    static func factRow(_ fact: Fact, width: CGFloat, category: UIContentSizeCategory, divider: Bool) -> MenuBox {
        let inner = max(1, width - 2 * inset)
        let trailing: MenuBox? = switch fact.trailing {
        case .none: nil
        case .chevron: MenuBox.icon("chevron.forward", size: 11, weight: .semibold)
        case .outward: MenuBox.icon("arrow.up.right", size: 12, weight: .semibold, color: PaperPalette.info)
        }
        let textWidth = max(1, inner - (trailing.map { $0.size.width + 12 } ?? 0))
        let labelFont = labelFont(category)
        let valueFont = valueFont(category)
        var labelLine = MenuBox.text(fact.label, labelFont, fact.labelColor, width: textWidth, bodyLeading: true)
        if let symbol = fact.symbol {
            let icon = MenuBox.icon(symbol, size: labelFont.pointSize * 0.95, weight: .semibold, color: fact.labelColor)
            let words = MenuBox.text(fact.label, labelFont, fact.labelColor, width: max(1, textWidth - icon.size.width - 6))
            labelLine = MenuBox.line([icon, words], gap: 6)
        }
        let labelWidth = fact.symbol == nil ? natural(fact.label, labelFont) : labelLine.size.width
        let valueWidth = fact.value.map { natural($0, valueFont) } ?? 0
        let sideBySide = fact.value != nil && !category.isAccessibilityCategory && labelWidth + 16 + valueWidth <= textWidth
        var column: [MenuBox] = []
        var pieces: [(MenuBox, CGPoint)] = []
        if sideBySide, let value = fact.value {
            let valueBox = MenuBox.text(value, valueFont, PaperPalette.inkSoft, width: valueWidth + 1, lines: 1)
            let height = max(labelLine.size.height, valueBox.size.height)
            column.append(.positioned([(labelLine, CGPoint(x: 0, y: (height - labelLine.size.height) / 2)),
                                       (valueBox, CGPoint(x: textWidth - valueBox.size.width, y: (height - valueBox.size.height) / 2))],
                                      width: textWidth, height: height))
        } else {
            column.append(labelLine)
            if let value = fact.value {
                column.append(MenuBox.text(value, valueFont, PaperPalette.inkSoft, width: textWidth, bodyLeading: true))
            }
        }
        if let detail = fact.detail {
            column.append(MenuBox.text(detail, detailFont(category), PaperPalette.inkSoft, width: textWidth, bodyLeading: true))
        }
        let words = MenuBox.column(column, gap: 3, width: textWidth)
        let vertical: CGFloat = 16
        let height = words.size.height + 2 * vertical
        pieces.append((words, CGPoint(x: inset, y: vertical)))
        if let trailing {
            pieces.append((trailing, CGPoint(x: inset + inner - trailing.size.width, y: (height - trailing.size.height) / 2)))
        }
        if divider { pieces.append((rule(width: inner), CGPoint(x: inset, y: height - 0.5))) }
        let box = MenuBox.positioned(pieces, width: width, height: height)
        let spoken = [fact.label, fact.value, fact.detail].compactMap { $0 }.joined(separator: ", ")
        if let open = fact.open { return box.action(fact.label, value: [fact.value, fact.detail].compactMap { $0 }.joined(separator: ", "), perform: open) }
        return box.combined(spoken)
    }

    // MARK: Actions

    struct Action {
        let title: String
        var destructive = false
        var enabled = true
        let perform: () -> Void
    }

    /// Every risky action as a full-width row in one card.
    static func actionCard(_ actions: [Action], width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let inner = max(1, width - 2 * inset)
        let rows = actions.enumerated().map { index, action in
            let title = MenuBox.text(action.title, labelFont(category), action.destructive ? PaperPalette.brick : PaperPalette.ink,
                                     width: inner, bodyLeading: true)
            let vertical: CGFloat = 16
            let height = title.size.height + 2 * vertical
            var pieces = [(title, CGPoint(x: inset, y: vertical))]
            if index < actions.count - 1 { pieces.append((rule(width: inner), CGPoint(x: inset, y: height - 0.5))) }
            return MenuBox.positioned(pieces, width: width, height: height)
                .action(action.title, enabled: action.enabled, perform: action.perform)
        }
        return MenuBox.column(rows, gap: 0, width: width).card(card)
    }

    // MARK: Sentences under a card

    /// A plain sentence in soft ink with an information mark, and an optional
    /// link under it.
    static func note(_ text: String, width: CGFloat, category: UIContentSizeCategory, mark: Bool = true,
                     link: (title: String, open: () -> Void)? = nil) -> MenuBox {
        let font = detailFont(category)
        var rows: [MenuBox] = []
        if mark {
            let icon = MenuBox.icon("info.circle", size: font.pointSize, color: PaperPalette.inkSoft)
            let words = MenuBox.text(text, font, PaperPalette.inkSoft, width: max(1, width - 8 - icon.size.width - 6), bodyLeading: true)
            rows.append(MenuBox.positioned([(icon, CGPoint(x: 0, y: max(0, (font.lineHeight - icon.size.height) / 2))),
                                            (words, CGPoint(x: icon.size.width + 6, y: 0))],
                                           width: width - 8, height: max(icon.size.height, words.size.height)).combined(text))
        } else {
            rows.append(MenuBox.text(text, font, PaperPalette.inkSoft, width: width - 8, bodyLeading: true))
        }
        if let link {
            rows.append(MenuBox.text(link.title, labelFont(category), PaperPalette.info, width: width - 8)
                .action(link.title, perform: link.open))
        }
        return MenuBox.column(rows, gap: 8, width: width - 8).inset(x: 4, width: width)
    }

    /// The same with the computer's reason in the place of the sentence, if there is one.
    static func note(_ note: TroubleNote, width: CGFloat, category: UIContentSizeCategory,
                     link: (title: String, open: () -> Void)? = nil) -> MenuBox {
        guard note.trouble() != nil else { return self.note(note.text, width: width, category: category, link: link) }
        let font = detailFont(category)
        let icon = MenuBox.icon("info.circle", size: font.pointSize, color: PaperPalette.inkSoft)
        let inner = max(1, width - 8 - icon.size.width - 6)
        let words = note.box(.footnote, PaperPalette.inkSoft, width: inner, category: category) {
            .text($0, font, PaperPalette.inkSoft, width: inner, bodyLeading: true)
        }
        var rows = [MenuBox.positioned([(icon, CGPoint(x: 0, y: max(0, (font.lineHeight - icon.size.height) / 2))),
                                        (words, CGPoint(x: icon.size.width + 6, y: 0))],
                                       width: width - 8, height: max(icon.size.height, words.size.height))]
        if let link {
            rows.append(MenuBox.text(link.title, labelFont(category), PaperPalette.info, width: width - 8)
                .action(link.title, perform: link.open))
        }
        return MenuBox.column(rows, gap: 8, width: width - 8).inset(x: 4, width: width)
    }

    static func section(_ title: String, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        MenuBox.section(title, width: width - 8, category: category, scales: true, header: true).inset(x: 4, width: width)
    }

    // MARK: Tiles

    /// The pictures a tile can show, the first there is: the AI provider's
    /// bundled mark, the Catalog's logo, the website's own icon. Without one,
    /// the tile shows the first letter of the name beside it.
    @MainActor struct Mark {
        var providerID: String? = nil
        var logo: CatalogLogoHash? = nil
        var site: String? = nil
        var logos: CatalogLogoStore = .shared
        var sites: SiteIconStore = .shared
    }

    /// A row's picture on a tile with its status dot at the corner.
    static func tile(_ row: SignInRow, name: String? = nil, logo: CatalogLogoHash? = nil, side: CGFloat) -> MenuBox {
        tile(Mark(providerID: row.providerID, logo: logo), name: name ?? row.name, dot: dotColor(row), side: side)
    }

    /// Without a dot the tile keeps the same size, so the names in one list line up.
    static func tile(_ mark: Mark, name: String, dot color: UIColor?, side: CGFloat) -> MenuBox {
        let dot = (side * 0.3).rounded()
        let extent = side + dot / 3
        let provider = mark.providerID.map { ProviderLogo.lookup($0) }
        let letter = ProviderLogo.letter(for: name)
        return MenuBox(size: CGSize(width: extent, height: extent)) {
            let container = UIView()
            container.isAccessibilityElement = false
            container.accessibilityElementsHidden = true
            let tile = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
            tile.backgroundColor = PaperPalette.bubble
            tile.layer.cornerRadius = side * 0.25
            tile.layer.cornerCurve = .continuous
            container.addSubview(tile)
            let picture: UIImageView
            if case let .logo(image)? = provider {
                picture = UIImageView(image: image)
                picture.tintColor = PaperPalette.ink
            } else {
                // The letter is an image, so a logo that arrives later simply takes its place.
                let image = letterImage(letter, side: side * 0.52)
                if let logo = mark.logo {
                    picture = CatalogLogoView(hash: logo, fallback: image, color: PaperPalette.inkSoft, store: mark.logos)
                } else {
                    let symbol = SiteIconSymbol(image: image, glyphSize: side * 0.52)
                    symbol.tintColor = PaperPalette.inkSoft
                    if let site = mark.site { symbol.show(site: site, from: mark.sites) }
                    picture = symbol
                }
            }
            picture.contentMode = .scaleAspectFit
            picture.frame = tile.bounds.insetBy(dx: side * 0.24, dy: side * 0.24)
            tile.addSubview(picture)
            if let color {
                let mark = MenuBox.dot(dot, color: color, ring: 2).make()
                mark.frame = CGRect(x: extent - dot, y: extent - dot, width: dot, height: dot)
                container.addSubview(mark)
            }
            return container
        }
    }

    private static func letterImage(_ letter: String, side: CGFloat) -> UIImage {
        let font = PaperText.font(side * 0.8, weight: .semibold, design: .rounded)
        let words = NSAttributedString(string: letter, attributes: [.font: font])
        let size = words.size()
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            words.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        }.withRenderingMode(.alwaysTemplate)
    }

    /// One sign-in, key or service in a list: its tile, its name, the lines under it, and a short value at the end.
    struct TileRow {
        struct Line {
            let text: String
            var color: UIColor = PaperPalette.inkSoft
        }

        let tile: MenuBox
        let name: String
        let lines: [Line]
        let lineFont: UIFont
        var trailing: String? = nil
        /// What VoiceOver reads as the row's name and value.
        let spoken: (label: String, value: String?)
        /// Nil for a row that opens nothing; it has no chevron.
        let open: (() -> Void)?
    }

    static func tileRow(_ row: TileRow, width: CGFloat, category: UIContentSizeCategory, divider: Bool) -> MenuBox {
        let inner = max(1, width - 2 * inset)
        let valueFont = valueFont(category)
        let trailing = row.trailing.map {
            MenuBox.text($0, valueFont, PaperPalette.inkSoft, width: natural($0, valueFont) + 1, lines: 1)
        }
        let chevron = row.open.map { _ in MenuBox.icon("chevron.forward", size: 11, weight: .semibold) }
        let side = MenuBox.line([trailing, chevron].compactMap { $0 }, gap: 10)
        let textWidth = max(1, inner - row.tile.size.width - 12 - (side.size.width > 0 ? side.size.width + 12 : 0))
        let words = MenuBox.column(
            [MenuBox.text(row.name, PaperText.font(.body, category: category, weight: .semibold), PaperPalette.ink, width: textWidth)]
                + row.lines.map { MenuBox.text($0.text, row.lineFont, $0.color, width: textWidth, bodyLeading: true) },
            gap: 2, width: textWidth)
        let vertical: CGFloat = 14
        let height = max(words.size.height, row.tile.size.height) + 2 * vertical
        var pieces: [(MenuBox, CGPoint)] = [
            (row.tile, CGPoint(x: inset, y: vertical)),
            (words, CGPoint(x: inset + row.tile.size.width + 12, y: vertical)),
            (side, CGPoint(x: inset + inner - side.size.width, y: (height - side.size.height) / 2)),
        ]
        if divider { pieces.append((rule(width: inner), CGPoint(x: inset, y: height - 0.5))) }
        let box = MenuBox.positioned(pieces, width: width, height: height)
        if let open = row.open { return box.action(row.spoken.label, value: row.spoken.value, perform: open) }
        return box.combined([row.spoken.label, row.spoken.value].compactMap { $0 }.joined(separator: ", "))
    }

    /// Whether the person has something to do about this sign-in or key.
    static func needsAttention(_ row: SignInRow) -> Bool {
        switch row.stateValue {
        case .signedOut: false
        case .ok: row.condition != nil
        default: true
        }
    }

    static func dotColor(_ row: SignInRow) -> UIColor {
        switch row.stateValue {
        case .signedOut: PaperPalette.inkFaint
        case .ok: row.condition == nil ? PaperPalette.moss : PaperPalette.amber
        default: PaperPalette.amber
        }
    }

    // MARK: Helpers

    static func rule(width: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: 0.5)) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.65)
            view.isAccessibilityElement = false
            return view
        }
    }

    static func natural(_ text: String, _ font: UIFont) -> CGFloat {
        PaperText.drawingWidth(PaperText.size(text, font: font, width: .greatestFiniteMagnitude, wraps: false).width)
    }
}
