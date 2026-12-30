import UIKit

@MainActor
struct ConnectionPageLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    var inside: CGFloat { max(1, width - 32) }
    var stacked: Bool { category.isAccessibilityCategory }

    func body(_ text: String, width: CGFloat? = nil, color: UIColor = PaperPalette.ink,
              weight: UIFont.Weight = .regular) -> MenuBox {
        .text(text, PaperText.font(.body, category: category, weight: weight), color, width: width ?? self.width)
    }

    func note(_ text: String, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(text, PaperText.font(.footnote, category: category), color, width: width ?? self.width)
    }

    /// The page's own sentence, or the reason that the computer gives in its place.
    func note(_ note: TroubleNote, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        note.box(.footnote, color, width: width, category: category) { self.note($0, color: color) }
    }

    func heading(_ title: String, top: CGFloat = 24) -> MenuBox {
        .section(title, width: width, category: category, scales: true, header: true).inset(top: top, bottom: 10)
    }

    func spinner() -> MenuBox {
        MenuBox.spinner(category: category).inset(width: width, centered: true)
    }

    func group(_ rows: [MenuBox]) -> MenuBox { .scrollGroup(rows, width: width, top: 0, style: .paper) }

    func row(_ title: String, lines: [String] = [], icon: MenuBox? = nil, lastLineColor: UIColor = PaperPalette.inkSoft,
             coloredLines: Int = 1, accessibilityStatus: String? = nil,
             divider: Bool = false, id: String, open: @escaping () -> Void) -> MenuBox {
        row(title, lines: lines.map { AgentNameLine($0) }, creature: { _ in nil }, icon: icon, lastLineColor: lastLineColor,
            coloredLines: coloredLines, accessibilityStatus: accessibilityStatus, divider: divider, id: id, open: open)
    }

    /// A row whose lines can name a Fonso, with its creature before the name.
    func row(_ title: String, lines: [AgentNameLine], creature: (String) -> UIImage?, icon: MenuBox?, lastLineColor: UIColor,
             coloredLines: Int = 1, accessibilityStatus: String?, divider: Bool, id: String, open: @escaping () -> Void) -> MenuBox {
        let arrow = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        let content = pair(trailing: arrow) { available in
            leading(icon, width: available) { textWidth in
                .column([body(title, width: textWidth, weight: .semibold)] + lines.enumerated().map { index, line in
                    MenuBox.text(line, PaperText.font(.footnote, category: category),
                                 index >= lines.count - coloredLines ? lastLineColor : PaperPalette.inkSoft, width: textWidth,
                                 side: InlineCreature.scaled(InlineCreature.side, .footnote, category), creature: creature)
                }, gap: 3)
            }
        }
        let facts = lines.map(\.text) + (accessibilityStatus.map { [$0] } ?? [])
        return identify(padded(content, divider: divider).action(title, value: facts.isEmpty ? nil : facts.joined(separator: ", "),
                                                                  perform: open), id)
    }

    func link(_ title: String, symbol: String? = nil, id: String, enabled: Bool = true,
              perform: @escaping () -> Void) -> MenuBox {
        let icon = symbol.map { MenuBox.icon($0, size: 17, color: PaperPalette.info) }
        let text = leading(icon, width: inside) { body(title, width: $0, color: PaperPalette.info, weight: .semibold) }
        return identify(padded(text).card(.paper).action(title, enabled: enabled, perform: perform), id)
    }

    func leading(_ icon: MenuBox?, width: CGFloat, text: (CGFloat) -> MenuBox) -> MenuBox {
        guard let icon else { return text(width) }
        if stacked { return .column([icon, text(width)], gap: 6) }
        return .line([icon, text(max(1, width - icon.size.width - 10))], gap: 10)
    }

    func pair(trailing: MenuBox, leading: (CGFloat) -> MenuBox) -> MenuBox {
        if stacked {
            let tail = MenuBox.positioned([(trailing, CGPoint(x: max(0, inside - trailing.size.width), y: 0))],
                                          width: inside, height: trailing.size.height)
            return .column([leading(inside), tail], gap: 6, width: inside)
        }
        let head = leading(max(1, inside - trailing.size.width - 10))
        let height = max(head.size.height, trailing.size.height)
        return .positioned([(head, CGPoint(x: 0, y: (height - head.size.height) / 2)),
                            (trailing, CGPoint(x: inside - trailing.size.width, y: (height - trailing.size.height) / 2))],
                           width: inside, height: height)
    }

    func padded(_ box: MenuBox, divider: Bool = false) -> MenuBox {
        let row = box.inset(x: 16, top: 11, bottom: 11, width: width)
        guard divider else { return row }
        let line = MenuBox(size: CGSize(width: inside, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
            view.isUserInteractionEnabled = false
            return view
        }
        return .column([row, line.inset(x: 16, width: width)], gap: 0, width: width)
    }

    func identify(_ box: MenuBox, _ id: String) -> MenuBox {
        .init(size: box.size) {
            let view = box.make()
            view.accessibilityIdentifier = id
            return view
        }
    }

    func connector(_ appKey: String) -> MenuBox {
        let glyph: String = switch appKey {
        case "mail", "gmail", "gmail_rest", "ck__gmail": "mail"
        case "brave_rest", "exa_rest": "search"
        case "browserbase", "browserbase_rest": "app-window"
        case "ck__linear": "square-check-big"
        default: "link"
        }
        return MenuBox(size: CGSize(width: 26, height: 26)) {
            let view = UIImageView(image: FlowIcons.image(glyph) ?? UIImage(systemName: "link"))
            view.tintColor = PaperPalette.inkSoft
            view.contentMode = .center
            view.accessibilityElementsHidden = true
            return view
        }
    }
}
