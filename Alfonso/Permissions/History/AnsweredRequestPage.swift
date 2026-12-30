import SignedKit
import UIKit

/// The request as filed and what became of it. Reading the open answer from the rules makes no call to the computer.
final class AnsweredRequestPage: MenuScrollPage {
    private let route: AnsweredRequestRoute
    private let driver: HistoryDriver
    private let creature: (String) -> UIImage?
    private let navigator: ScreenNavigator?
    private let faces: CatalogPluginFaces
    private let logos: CatalogLogoStore
    private var answer: HistoryRules.Answer?
    private var logoHash: CatalogLogoHash?
    private var closing = false

    init(route: AnsweredRequestRoute, driver: HistoryDriver, navigator: ScreenNavigator?, creature: @escaping (String) -> UIImage?,
         faces: CatalogPluginFaces = .shared, logos: CatalogLogoStore = .shared) {
        (self.route, self.driver, self.navigator, self.creature, self.faces, self.logos) = (route, driver, navigator, creature, faces, logos)
        super.init()
        close = navigator?.close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 20 }
    override var sides: CGFloat { 20 }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if driver.answer()?.plugin != nil { faces.refresh() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        closeIfGone()
    }

    override func refresh() {
        super.refresh()
        closeIfGone()
    }

    private func closeIfGone() {
        // A refresh can discover that the answer was deleted on another device. Don't keep displaying that filed text.
        guard answer == nil, !closing, viewIfLoaded?.window != nil,
              navigationController == nil || navigationController?.topViewController === self else { return }
        closing = true
        close?()
    }

    override func renderToken() -> MenuRenderToken {
        struct Drawn: Equatable { let answer: HistoryRules.Answer?; let logo: CatalogLogoHash? }
        let current = driver.answer()
        answer = current?.key == route.key ? current : nil
        logoHash = answer?.plugin.flatMap { faces[$0]?.logoHash }
        return MenuRenderToken(Drawn(answer: answer, logo: logoHash))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let answer else { return [] }
        let says = PermissionSays(now: now)
        setBar(says(answer.page).text)
        let layout = AnswerHistoryLayout(width: width, category: category, says: says)
        let logo = logoHash.map {
            MenuBox.catalogLogo($0, symbol: ElicitationCardPresentation.targetIcon(kind: "app"), size: 24, color: PaperPalette.ink, store: logos)
        }
        var result = [layout.title(says.history(answer.title), logo: logo)]
        result.append(layout.asked(answer.head.flatMap(says.history), creature: answer.fonso.flatMap(creature)).inset(top: 6))
        if let whom = answer.forWhom { result.append(layout.note(says(whom)).inset(top: 3)) }
        if let worker = answer.workerTitle { result += says.history(worker).map { layout.note($0).inset(top: 3) } }
        if !answer.prompt.isEmpty || answer.promptReading != nil {
            result.append(layout.prompt(answer.prompt, instead: answer.promptReading).inset(top: 14))
        }
        if let target = answer.target { result += says.history(target).map { layout.note($0).inset(top: 10) } }
        if !answer.facts.isEmpty { result.append(layout.facts(answer.facts.map(layout.fact)).inset(top: 14)) }
        if !answer.details.isEmpty {
            if let heading = answer.allowedHeading { result.append(layout.heading(says(heading)).inset(top: 22)) }
            result.append(layout.facts(answer.details.map(layout.fact)).inset(top: answer.allowedHeading == nil ? 14 : 10))
        }
        if !answer.refused.isEmpty {
            if let heading = answer.refusedHeading { result.append(layout.heading(says(heading)).inset(top: 22)) }
            result.append(layout.facts(answer.refused.map(layout.fact)).inset(top: 10))
        }
        result += answer.notes.map { layout.note(says($0)).inset(top: 10) }
        result.append(layout.heading(says(answer.heading)).inset(top: 22))
        result.append(layout.facts(answerFacts(answer, layout: layout)).inset(top: 10))
        for link in answer.permissions {
            let words = says(link.words)
            result.append(MenuBox.capsule(words.text, font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                          width: width, fullWidth: true) { [navigator] in
                navigator?.open(.permissions(.holder(.fonso(id: link.fonso))))
            }.speaking(words.language).inset(top: 18))
        }
        return result
    }

    private func answerFacts(_ answer: HistoryRules.Answer, layout: AnswerHistoryLayout) -> [AnswerHistoryLayout.Fact] {
        let label = PermissionText(String(localized: .Permissions.askAnswer))
        let fact = layout.fact(label, layout.says.history(answer.answer))
        let value = NSMutableAttributedString(attributedString: fact.value)
        if !answer.picked.isEmpty {
            value.append(NSAttributedString(string: "\n"))
            value.append(layout.picked(answer.picked))
        }
        let when = layout.fact(layout.says(answer.when.label), [HistoryTime.answer(answer.at, language: answer.when.words.language)])
        return [.init(label: fact.label, value: value), when, layout.fact(answer.from)]
            + (answer.verified.map { [layout.fact($0)] } ?? [])
    }
}
