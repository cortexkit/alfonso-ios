import UIKit

/// Says where the person's words go, and asks before the phone connects to its
/// first computer. Apple wants that permission from every app that hands
/// personal data to an AI provider.
final class WhereWordsGoPage: PairingPaperPage {
    private let agree: () -> Void
    private let notNow: () -> Void
    private let openURL: @MainActor (URL) -> Void

    init(agree: @escaping () -> Void, notNow: @escaping () -> Void,
         openURL: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.agree = agree
        self.notNow = notNow
        self.openURL = openURL
        super.init(title: "")
    }

    required init?(coder: NSCoder) { nil }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "where-your-words-go"
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        let title = MenuBox.text(String(localized: .Consent.wordsGoTitle), menu.scaled(MenuFurnitureLayout.rounded(28, .bold), .title1),
                                 PaperPalette.ink, width: width, header: true)
        let places = menu.card([
            place("desktopcomputer", String(localized: .Consent.wordsGoComputers), String(localized: .Consent.wordsGoComputersText), menu),
            place("sparkle", String(localized: .Consent.wordsGoProvider), String(localized: .Consent.wordsGoProviderText), menu),
        ])
        let policy = String(localized: .Consent.wordsGoPolicy)
        let terms = LinkedParagraph.box(String(localized: .Consent.wordsGoTerms), link: .init(name: policy, sentence: policy, url: SettingsPage.privacyPolicy),
                                        color: PaperPalette.info, font: menu.metaFont, width: menu.inner, openURL: openURL)
        let above = [title.inset(bottom: 8), places, terms.inset(x: 4, top: 4, width: width)]
        let yes = menu.button(String(localized: .Consent.wordsGoAgree), .primary, action: agree)
        let no = menu.link(String(localized: .Consent.notNow), font: menu.scaled(MenuFurnitureLayout.rounded(15, .semibold), .subheadline),
                           color: PaperPalette.ink, action: notNow).inset(width: width, centered: true)
        // The two answers stand at the foot of the page, or below the words where those need the room.
        let used = topPadding + (above + [yes, no]).map(\.size.height).reduce(0, +) + CGFloat(above.count + 1) * PairingPaperMenu.gap + bottomPadding
        return above + [yes.inset(top: max(14, scroll.bounds.height - used)), no]
    }

    private func place(_ symbol: String, _ title: String, _ text: String, _ menu: PairingPaperMenu) -> MenuBox {
        let icon = MenuBox.icon(symbol, size: menu.scaled(.systemFont(ofSize: 18), .body).pointSize, color: PaperPalette.ink)
        let isStacked = menu.category.isAccessibilityCategory
        let column: CGFloat = 26, gap: CGFloat = 14
        let width = isStacked ? menu.inner : max(1, menu.inner - column - gap)
        let words = MenuBox.column([
            .text(title, menu.scaled(.systemFont(ofSize: 16, weight: .semibold), .callout), PaperPalette.ink, width: width),
            menu.meta(text, width: width),
        ], gap: PairingPaperMenu.detailGap)
        guard !isStacked else { return menu.row(.column([icon, words], gap: 8)) }
        return menu.row(.positioned([(icon, CGPoint(x: (column - icon.size.width) / 2, y: 0)), (words, CGPoint(x: column + gap, y: 0))],
                                    width: menu.inner, height: max(icon.size.height, words.size.height)))
    }
}
