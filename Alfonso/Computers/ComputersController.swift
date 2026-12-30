import UIKit

/// The paired-computer list shares Home's title row and opens typed routes.
final class ComputersController: MenuScrollPage {
    private struct Card: Equatable {
        let status: ComputerStatus
        let detail: String
    }

    private let model: ComputersModel
    private let attention: AttentionModel
    private let open: (ComputerRoute) -> Void
    /// Nil where no computer can be paired.
    private let addComputer: (() -> Void)?

    init(model: ComputersModel, attention: AttentionModel, open: @escaping (ComputerRoute) -> Void = { _ in },
         addComputer: (() -> Void)? = {}, clock: MenuPageClock = MenuPageClock()) {
        self.model = model
        self.attention = attention
        self.open = open
        self.addComputer = addComputer
        super.init(clock: clock, cadence: .periodic(60))
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 12 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 10
    }

    private var cards: [Card] {
        let muted = attention.muted
        return model.computers.map { Card(status: $0, detail: $0.line(alertsOff: muted.contains($0.key), now: now)) }
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(cards) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let cards = cards
        let heading = MenuBox.section(String(localized: .Computers.pairedHeading(count: cards.count)), width: width)
        let list = [heading] + cards.map { box($0, width: width) }
        guard let addComputer else { return list }
        let label = String(localized: .Computers.addComputer)
        let icon = MenuBox.icon("plus", size: 16, weight: .semibold, color: PaperPalette.ink)
        let text = MenuBox.text(label, PaperText.font(16, weight: .semibold, design: .rounded), PaperPalette.ink,
                                width: width - 32 - icon.size.width - 6)
        let add = MenuBox.line([icon, text], gap: 6).inset(x: 16, top: 16, bottom: 16, width: width)
            .card(.warm(radius: 18)).action(label, perform: addComputer).inset(top: 8)
        return list + [add]
    }

    private func box(_ card: Card, width: CGFloat) -> MenuBox {
        let status = card.status
        let dot: MenuBox = switch status.state {
        case .checking: .dot(9, color: PaperPalette.inkFaint, ring: 1.5)
        case .answering, .comingBack: .dot(9, color: PaperPalette.inkFaint)
        case .notAnswering, .unconfirmed, .unpaired: .dot(9, color: PaperPalette.amber)
        }
        let arrow = MenuBox.icon("chevron.right", size: 13, weight: .semibold)
        let textWidth = width - 32 - 9 - 36 - arrow.size.width
        let title = MenuBox.text(status.title, PaperText.font(16, weight: .semibold, design: .rounded), PaperPalette.ink, width: textWidth)
        let detail = MenuBox.text(card.detail, PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true),
                                  PaperPalette.inkSoft, width: textWidth)
        let copy = MenuBox.column([title, detail], gap: 4)
        let body = MenuBox.positioned([(dot, CGPoint(x: 16, y: 22)), (copy, CGPoint(x: 37, y: 16)),
                                      (arrow, CGPoint(x: width - 16 - arrow.size.width, y: 20))],
                                      width: width, height: copy.size.height + 32)
        return body.card(.warm(radius: 18)).action("\(status.title), \(card.detail)") { [weak self] in
            self?.open(.computer(computerKey: status.key))
        }
    }
}
