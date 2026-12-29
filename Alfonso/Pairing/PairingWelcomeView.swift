import UIKit

final class PairingWelcomeController: PairingPaperPage {
    private static let helpURL = URL(string: "https://docs.cortexkit.io/getting-started/phone")!
    private let model: PairingFlowModel
    private let openDiagnostics: (() -> Void)?
    private let lookAround: (() -> Void)?

    init(model: PairingFlowModel, openDiagnostics: (() -> Void)? = nil, lookAround: (() -> Void)? = nil) {
        self.model = model
        self.openDiagnostics = openDiagnostics
        self.lookAround = lookAround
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
            step(String(localized: .Pairing.welcomeStepSignIn), String(localized: .Pairing.welcomeStepSignInText)),
            step(String(localized: .Pairing.welcomeStepPair), String(localized: .Pairing.welcomeScanPreview)),
        ])
        let alfonso = MenuBox.picture("AlfonsoFigure").combined("Alfonso", traits: .image)
        var boxes = menu.advance([alfonso, tagline, menu.section(String(localized: .Pairing.howItWorks)), steps], String(localized: .Pairing.getStarted)) { [weak model] in
            model?.continueFromWelcome()
        }
        if let lookAround {
            let font = menu.scaled(MenuFurnitureLayout.rounded(15, .semibold), .subheadline)
            boxes.append(menu.link(String(localized: .Pairing.lookAroundFirst), font: font, color: PaperPalette.ink, action: lookAround)
                .inset(top: 2, bottom: 14, width: width, centered: true))
        }
        let help = String(localized: .Pairing.welcomeHelp)
        let diagnostics = String(localized: .Diagnostics.setDiagnostics)
        let gap: CGFloat = 28
        let linkWidth = openDiagnostics != nil && !category.isAccessibilityCategory ? max(1, (width - gap) / 2 - 2 * PairingPaperMenu.inset) : menu.inner
        var links = [menu.link(help, width: linkWidth) { UIApplication.shared.open(Self.helpURL) }]
        if let openDiagnostics { links.append(menu.link(diagnostics, width: linkWidth, action: openDiagnostics)) }
        if category.isAccessibilityCategory {
            boxes += links.map { $0.inset(width: width, centered: true) }
        } else {
            boxes.append(MenuBox.line(links, gap: gap).inset(top: 6, width: width, centered: true))
        }
        return boxes
    }

}
