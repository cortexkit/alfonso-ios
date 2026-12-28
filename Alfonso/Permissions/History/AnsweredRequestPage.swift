import UIKit

/// One answer of the history: the request as it was, and what was decided. It
/// shows the entry it was handed and asks the computer nothing.
final class AnsweredRequestPage: MenuScrollPage {
    static let title = String(localized: .Permissions.answersRequestTitle)
    static let shortened = String(localized: .Permissions.answersRequestShortened)

    private let route: AnsweredRequestRoute
    private let creature: (String) -> UIImage?
    private let navigator: ScreenNavigator?
    private let faces: CatalogPluginFaces
    private let logos: CatalogLogoStore

    init(route: AnsweredRequestRoute, navigator: ScreenNavigator?, creature: @escaping (String) -> UIImage?,
         faces: CatalogPluginFaces = .shared, logos: CatalogLogoStore = .shared) {
        self.route = route
        self.navigator = navigator
        self.creature = creature
        self.faces = faces
        self.logos = logos
        super.init()
        close = navigator?.close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 20 }
    override var sides: CGFloat { 20 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(Self.title)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The logo comes from the public list of plugins, which the Sign-ins &
        // keys page uses, too. The computer isn't asked for it.
        if route.answer.entry.catalogPackageID != nil { faces.refresh() }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = AnswerHistoryLayout(width: width, category: category)
        let entry = route.answer.entry, names = route.names
        let text = AnswerHistoryText(route.answer, names: names)
        let logo = entry.catalogPackageID.flatMap { packageID in
            faces[packageID]?.logoHash.map { hash in
                MenuBox.catalogLogo(hash, symbol: ElicitationCardPresentation.targetIcon(kind: entry.target?.kind ?? "app"),
                                    size: 24, color: PaperPalette.ink, store: logos)
            }
        }
        var result = [layout.title(text.title, logo: logo)]
        let computer = names.computer(route.answer.computerID)
        let asked = text.asker(names: names).map { String(localized: .Permissions.answersAskedOn(asker: $0.text, computer: computer)) }
            ?? String(localized: .Permissions.approvalOn(computer: computer))
        result.append(layout.asked(asked, creature: entry.shownFonsoID.flatMap(creature)).inset(top: 6))
        if let prompt = text.prompt { result.append(layout.prompt(prompt).inset(top: 14)) }
        let requestFacts = text.requestFacts, details = text.details, refused = text.refused
        if !requestFacts.isEmpty { result.append(layout.facts(requestFacts).inset(top: 14)) }
        if !details.isEmpty {
            // Only a list of which a part was refused needs a word for the other part.
            if !refused.isEmpty { result.append(layout.heading(String(localized: .Permissions.answersAllowed)).inset(top: 22)) }
            result.append(layout.facts(details).inset(top: refused.isEmpty ? 14 : 10))
        }
        if !refused.isEmpty {
            result.append(layout.heading(String(localized: .Permissions.answersNotAllowed)).inset(top: 22))
            result.append(layout.facts(refused).inset(top: 10))
        }
        if entry.shortened { result.append(layout.note(Self.shortened).inset(top: 10)) }
        result.append(layout.heading(answerHeading).inset(top: 22))
        result.append(layout.facts(answerFacts(text.answer)).inset(top: 10))
        if entry.choice?.standing == true, let (id, name) = holder {
            result.append(MenuBox.capsule(String(localized: .Permissions.answersPermissionsOf(fonso: name)), font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                          width: width, fullWidth: true) { [navigator] in
                navigator?.open(.permissions(.holder(.agent(id))))
            }.inset(top: 18))
        }
        return result
    }

    /// Whose permissions the answer changed, when that's one Fonso.
    private var holder: (id: String, name: String?)? {
        let entry = route.answer.entry, names = route.names
        // A quick session has no Fonso's permissions, and a Fonso on another
        // computer's permissions are not the ones listed on this phone.
        guard entry.subject?.quickSession != true, entry.subject?.federated != true else { return nil }
        if let id = entry.subject?.fonsoID, let fonso = AnswerHistoryWords.fonso(entry, names: names) { return (id, fonso.name) }
        guard entry.about.count == 1, let id = entry.about.first, let name = names.agents[id] else { return nil }
        return (id, name)
    }

    private var answerHeading: String {
        AnswerHistoryWords.answeringFonso(route.answer.entry, names: route.names)?.heading ?? String(localized: .Permissions.askYourAnswer)
    }

    private func answerFacts(_ answer: PermissionText?) -> [AnswerHistoryText.Fact] {
        let entry = route.answer.entry
        var facts: [AnswerHistoryText.Fact] = []
        if let answer { facts.append(.init(label: PermissionText(String(localized: .Permissions.askAnswer)), value: answer)) }
        facts.append(.init(label: PermissionText(String(localized: .Permissions.answersWhen)), value: PermissionText(AnswerHistoryWords.fullTime(entry.answeredAt))))
        if let device = AnswerHistoryWords.device(route.answer, names: route.names) {
            facts.append(.init(label: PermissionText(String(localized: .Permissions.answersFrom)), value: PermissionText(device)))
        }
        // Nobody is asked to verify themselves for a Fonso's answer.
        if entry.answeredBy.kind != .fonso, let verified = entry.answeredBy.verified {
            let value = verified ? String(localized: .Permissions.answersVerified) : String(localized: .Permissions.answersNotVerified)
            facts.append(.init(label: PermissionText(VerificationWords.title), value: PermissionText(value)))
        }
        return facts
    }
}
