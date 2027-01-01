import SignedKit
import UIKit

@MainActor
struct MailLayout {
    enum ButtonStyle: Equatable { case primary, secondary, link, destructive, destructiveLink }
    /// Where the words of a button stand in it.
    enum Side { case leading, middle, trailing }

    /// What a button says and does instead while something above it still has to be read.
    struct Scroll {
        enum Place { case inSight, below, above }
        /// For what lies below. What lies above leaves the button its own words.
        let words: SharedSentence?
        let place: Place
        let perform: () -> Void
    }

    let width: CGFloat
    let category: UIContentSizeCategory
    let words: CauseText

    var inside: CGFloat { max(1, width - 32) }
    var large: Bool { category.isAccessibilityCategory }

    func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont {
        PaperText.font(style, category: category, weight: weight)
    }

    func text(_ sentence: SharedSentence, at limit: CGFloat? = nil, style: UIFont.TextStyle = .subheadline,
              weight: UIFont.Weight = .regular, color: UIColor = PaperPalette.ink, address: Bool = false,
              heading: Bool = false) -> MenuBox {
        let value = words.string(sentence)
        let font = font(style, weight)
        let box = MenuBox.text(value, font, color, width: limit ?? width, lines: address ? 2 : 0,
                               header: heading, alignment: address ? .left : .natural, middle: address)
        return .init(size: box.size) {
            let view = box.make()
            view.accessibilityLanguage = sentence.language
            view.accessibilityLabel = value
            if address, let label = view as? UILabel {
                let direction = NSMutableParagraphStyle()
                direction.baseWritingDirection = .leftToRight
                direction.alignment = .left
                direction.lineBreakMode = .byTruncatingMiddle
                label.semanticContentAttribute = .forceLeftToRight
                label.attributedText = NSAttributedString(string: value, attributes: [.font: font, .paragraphStyle: direction])
            }
            return view
        }
    }

    func note(_ sentence: SharedSentence, at limit: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        text(sentence, at: limit, style: .footnote, color: color)
    }

    func line(_ value: MailPage.Line, at limit: CGFloat? = nil) -> MenuBox {
        let color: UIColor = switch value.tone {
        case .warning: PaperPalette.warning
        case .stopped: PaperPalette.brick
        default: PaperPalette.inkSoft
        }
        return note(value.text, at: limit, color: color)
    }

    func heading(_ value: ApprovalWords.Heading) -> MenuBox {
        warning([text(value.title, at: inside, weight: .semibold, heading: true)] + (value.line.map { [note($0, at: inside)] } ?? []))
    }

    func warning(_ rows: [MenuBox]) -> MenuBox {
        MenuBox.column(rows, gap: 7).inset(x: 16, top: 12, bottom: 12, width: width).card(
            .init(radius: 16, fill: PaperPalette.amberWash, border: .init(width: 1, color: PaperPalette.amberLine)))
    }

    func badge(_ source: MailPage.Source, available: Bool = true) -> MenuBox {
        let name: String? = switch source {
        case .gmail: "mail-gmail"
        case .appleMail: "mail-apple"
        case .other: nil
        }
        return .init(size: CGSize(width: 34, height: 34)) {
            let image = name.flatMap { UIImage(named: $0) } ?? UIImage(systemName: "envelope")
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFit
            view.accessibilityElementsHidden = true
            view.alpha = available ? 1 : 0.45
            return view
        }
    }

    func address(_ sentence: SharedSentence, source: MailPage.Source, lines: [MailPage.Line] = [],
                 arrow: Bool = false, available: Bool = true, header: Bool = false) -> MenuBox {
        let overlay = arrow ? 24.0 : 0
        let mark = badge(source, available: available)
        let measure = max(1, inside - mark.size.width - 12 - overlay)
        let labels = MenuBox.column([text(sentence, at: measure, style: header ? .title3 : .subheadline, weight: .semibold,
                                          color: available ? PaperPalette.ink : PaperPalette.inkFaint, address: true, heading: header)]
                                   + lines.map { line($0, at: measure) }, gap: 2, width: measure)
        let leading = MenuBox.line([mark, labels], gap: 12)
        guard arrow else { return leading }
        return .line([leading, .icon("chevron.forward", size: 12, weight: .semibold)], gap: 10)
    }

    func row(_ box: MenuBox, divider: Bool) -> MenuBox {
        ConnectionPageLayout(width: width, category: category).padded(box, divider: divider)
    }

    func card(_ rows: [MenuBox]) -> MenuBox {
        .scrollGroup(rows, width: width, top: 0, style: .paper)
    }

    func control(_ button: MailPage.Button, style: ButtonStyle = .secondary, at limit: CGFloat? = nil,
                 side: Side = .middle, scroll: Scroll? = nil, perform: @escaping (MailPage.Event) -> Void) -> MenuBox? {
        guard let label = button.label else { return nil }
        let title = words.string(label)
        let other = scroll?.words.map(words.string)
        let scrolls = other != nil && scroll?.place != .inSight
        let isOther = scrolls && scroll?.place == .below
        let displayed = isOther ? other ?? title : title
        let spoken = isOther ? displayed : button.spoken.map(words.string) ?? title
        let ink = style == .primary ? PaperPalette.paper : style == .link ? PaperPalette.info
            : style == .destructive || style == .destructiveLink ? PaperPalette.brick : PaperPalette.ink
        let font = font(.subheadline, .semibold)
        let limit = limit ?? width
        let checked = button.checks && !scrolls
        let symbol = DeviceOwnerCheck.current().symbol
        let room = limit - (style == .link ? 0 : 32)
        let mark: MenuBox? = checked ? MenuBox.icon(symbol, size: font.pointSize, color: ink) : nil
        let hasSideMark = mark != nil && !large
        let text = MenuBox.text(displayed, font, ink, width: max(1, room - (hasSideMark ? 28 : 0)), alignment: .center)
        let drawn: MenuBox = if let mark {
            large ? .column([mark, text], gap: 4, centered: true) : .line([mark, text], gap: 7)
        } else { text }
        // The button keeps its height when it changes between the two.
        let height: CGFloat = if let other {
            max(drawn.size.height, PaperText.size(other, font: font, width: max(1, room)).height,
                PaperText.size(title, font: font, width: max(1, room - (large ? 0 : 28))).height + (large ? font.pointSize + 4 : 0))
        } else { drawn.size.height }
        let minHeight = style == .link ? 44.0 : 50.0
        let framedHeight = max(minHeight, height + 20)
        let free = max(0, limit - drawn.size.width)
        let x: CGFloat = switch side {
        case .leading: 0
        case .middle: free / 2
        case .trailing: free
        }
        let framed = MenuBox.positioned([(drawn, CGPoint(x: x, y: (framedHeight - drawn.size.height) / 2))],
                                        width: limit, height: framedHeight)
        let surface = if style == .link || style == .destructiveLink { framed } else {
            framed.card(.init(radius: large ? 24 : min(26, framedHeight / 2), fill: style == .primary ? PaperPalette.ink : PaperPalette.card,
                              border: .init(width: 1, color: style == .destructive ? PaperPalette.brick.withAlphaComponent(0.45)
                                           : style == .primary ? .clear : PaperPalette.hairline)))
        }
        let action = surface.action(spoken, enabled: scrolls || button.works && !button.waits) {
            if scrolls { scroll?.perform() } else { perform(.pressed(button: button.number)) }
        }
        return .init(size: action.size) {
            let view = action.make()
            view.accessibilityLanguage = isOther ? scroll?.words?.language : button.spoken?.language ?? label.language
            return view
        }
    }
}
