import SignedKit
import UIKit

/// The paired-computer list shares Home's title row and opens typed routes.
final class ComputersController: ComputerVersionPage {
    private struct Card: Equatable {
        let status: ComputerStatus
        let detail: String
        let brief: AllComputers.Line?
    }

    private struct Drawing: Equatable {
        let cards: [Card]
        let updates: AllComputers.UpdatesRow?
    }

    private let model: ComputersModel
    private let attention: AttentionModel
    private let open: (ComputerRoute) -> Void
    private let openUpdates: () -> Void
    /// Nil where no computer can be paired.
    private let addComputer: (() -> Void)?

    init(model: ComputersModel, attention: AttentionModel, open: @escaping (ComputerRoute) -> Void = { _ in },
         addComputer: (() -> Void)? = {}, versions: ComputerVersions? = nil, openUpdates: @escaping () -> Void = {},
         clock: MenuPageClock = MenuPageClock()) {
        self.model = model
        self.attention = attention
        self.open = open
        self.openUpdates = openUpdates
        self.addComputer = addComputer
        super.init(versions: versions, clock: clock)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 12 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 10
    }

    private var drawing: Drawing {
        let muted = attention.muted
        let pages = versions?.pages
        return .init(cards: model.computers.map {
            Card(status: $0, detail: $0.line(alertsOff: muted.contains($0.key), now: now), brief: pages?.computers[$0.key]?.brief)
        }, updates: pages?.row)
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(drawing) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let drawing = drawing, layout = ComputerVersionLayout(width: width, category: category, words: .init(now: now))
        let heading = MenuBox.section(String(localized: .Computers.pairedHeading(count: drawing.cards.count)), width: width)
        let updates = drawing.updates.map {
            layout.disclosure(layout.words.string($0.title), below: $0.below, language: $0.title.language, open: openUpdates)
        }
        let list = (updates.map { [$0] } ?? []) + [heading] + drawing.cards.map { card in
            layout.computerCard(card.status, detail: card.detail, brief: card.brief, reserveBrief: versions != nil) { [weak self] in
                self?.open(.computer(computerKey: card.status.key))
            }
        }
        guard let addComputer else { return list }
        let label = String(localized: .Computers.addComputer)
        let icon = MenuBox.icon("plus", size: 16, weight: .semibold, color: PaperPalette.ink)
        let text = MenuBox.text(label, PaperText.font(16, weight: .semibold, design: .rounded), PaperPalette.ink,
                                width: width - 32 - icon.size.width - 6)
        let add = MenuBox.line([icon, text], gap: 6).inset(x: 16, top: 16, bottom: 16, width: width)
            .card(.warm(radius: 18)).action(label, perform: addComputer).inset(top: 8)
        return list + [add]
    }

}
