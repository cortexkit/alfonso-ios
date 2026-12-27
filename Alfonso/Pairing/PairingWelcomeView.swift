import UIKit

final class PairingWelcomeController: PairingPaperPage {
    private let model: PairingFlowModel

    init(model: PairingFlowModel) {
        self.model = model
        super.init(title: String(localized: .Pairing.pairYourPhone))
    }

    required init?(coder: NSCoder) { nil }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(true) }

    override func readingGroup(for element: UIView) -> Int {
        firstPairingLabel(in: element) == String(localized: .Pairing.howItWorks) ? 1 : 0
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        let tagline = MenuBox.text(PairingFlowModel.welcomeTagline,
            menu.scaled(MenuFurnitureLayout.rounded(22, .semibold), .title2), PaperPalette.ink, width: width)
        func step(_ title: String, _ detail: String) -> MenuBox {
            let font = menu.scaled(.systemFont(ofSize: 15, weight: .semibold), .subheadline)
            return menu.row(.column([.text(title, font, PaperPalette.ink, width: menu.inner), menu.meta(detail)],
                                    gap: PairingPaperMenu.detailGap))
        }
        let steps = menu.card([
            menu.row(menu.body(PairingFlowModel.welcomeSteps, color: PaperPalette.inkSoft)),
            step(String(localized: .Pairing.welcomeStepAdd), String(localized: .Pairing.welcomeStepAddText)),
            step(String(localized: .Pairing.welcomeStepPair), String(localized: .Pairing.welcomeStepPairText)),
        ])
        let alfonso = MenuBox.picture("AlfonsoFigure").combined("Alfonso", traits: .image)
        return menu.advance([alfonso, tagline, menu.section(String(localized: .Pairing.howItWorks)), steps], String(localized: .Pairing.getStarted)) { [weak model] in
            model?.continueFromWelcome()
        }
    }
}
