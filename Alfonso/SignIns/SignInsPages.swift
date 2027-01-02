import SignedKit
import UIKit

/// One computer's Sign-ins & keys: a plain row per sign-in or key, in
/// Desktop's groups, each opening its own page.
@MainActor
final class SignInsListPage: MenuScrollPage {
    let model: SignInsModel
    private let openRow: (SignInRow) -> Void
    private var loadTask: Task<Void, Never>?
    private var namesTask: Task<Void, Never>?
    private lazy var priceChecks = PriceCheckLifetime(check: { [weak self] in self?.recheckNames($0) })

    init(model: SignInsModel, openRow: @escaping (SignInRow) -> Void, close: @escaping () -> Void) {
        self.model = model
        self.openRow = openRow
        super.init()
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 0
        setBar(SignInsWords.title)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard loadTask == nil, model.sending == nil else { return }
        loadTask = Task { [weak self] in
            await self?.model.load()
            await self?.model.loadProviderNames()
            self?.loadTask = nil
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        priceChecks.start(in: view.window?.windowScene)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        priceChecks.stop()
        namesTask?.cancel()
        namesTask = nil
    }

    deinit { namesTask?.cancel() }

    private func recheckNames(_ cause: PriceCheckLifetime.Cause) {
        // A read left over from before the app was in the background may never answer.
        if cause == .foreground { namesTask?.cancel(); namesTask = nil }
        guard loadTask == nil, namesTask == nil else { return }
        namesTask = Task { [weak self, model] in
            await model.loadProviderNames()
            if !Task.isCancelled { self?.namesTask = nil }
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        var boxes: [MenuBox] = []
        guard model.isCurrent else {
            return [SignInsLayout.note(SignInsWords.noLongerAvailable, width: width, category: category)]
        }
        if model.isReadOnly {
            boxes.append(MenuBox.text(SignInsWords.readOnly(computer: model.computer.name), SignInsLayout.valueFont(category),
                                      PaperPalette.inkSoft, width: width - 8, bodyLeading: true).inset(x: 4, bottom: 18, width: width))
        }
        if let problem = model.problem {
            boxes.append(SignInsLayout.note(problem, width: width, category: category).inset(bottom: 18))
        }
        guard let list = model.list else {
            if model.problem == nil { boxes.append(MenuBox.spinner(category: category).inset(top: 24, width: width, centered: true)) }
            return boxes
        }
        if list.rows.isEmpty, model.problem == nil {
            boxes.append(SignInsLayout.note(SignInsWords.empty, width: width, category: category, mark: false))
        }
        for (index, group) in SignInsPresentation.groups(list.rows).enumerated() {
            boxes.append(SignInsLayout.section(SignInsWords.heading(group.group), width: width, category: category)
                .inset(top: index == 0 ? 0 : SignInsLayout.cardGap, bottom: 8))
            let rows = group.rows.enumerated().map { position, row in
                listRow(row, width: width, category: category, divider: position < group.rows.count - 1)
            }
            boxes.append(MenuBox.column(rows, gap: 0, width: width).card(SignInsLayout.card))
        }
        return boxes
    }

    private func listRow(_ row: SignInRow, width: CGFloat, category: UIContentSizeCategory, divider: Bool) -> MenuBox {
        let copy = SignInsPresentation.row(row, computer: model.computer.name,
                                           home: model.paired(memberID: row.homeComputer)?.name,
                                           providerName: model.providerName(for: row))
        let lines = [copy.identity.map { SignInsLayout.TileRow.Line(text: $0) },
                     copy.state.map { .init(text: $0, color: copy.stateIsProblem ? PaperPalette.warning : PaperPalette.inkSoft) },
                     copy.elsewhere.map { .init(text: $0) }].compactMap { $0 }
        let label = [copy.name, copy.identity, copy.state, copy.elsewhere].compactMap { $0 }.joined(separator: ", ")
        return SignInsLayout.tileRow(
            .init(tile: SignInsLayout.tile(row, side: 40), name: copy.name, lines: lines, lineFont: SignInsLayout.valueFont(category),
                  trailing: copy.trailing, spoken: (label, copy.trailing)) { [model, openRow] in
                guard model.stillShows(row) else { return }
                openRow(row)
            },
            width: width, category: category, divider: divider)
    }
}

/// Owns the vault reads for one visible source page. A refresh never repeats
/// the change that led here, even when its outcome could not be confirmed.
@MainActor
class SignInSourcePage: MenuScrollPage {
    let model: SignInsModel
    let rowID: String
    fileprivate private(set) var inView = false
    private var closing = false
    private var loadTask: Task<Void, Never>?

    init(model: SignInsModel, rowID: String, close: @escaping () -> Void) {
        self.model = model
        self.rowID = rowID
        super.init()
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 0
        setBar("")
    }

    override func viewWillAppear(_ animated: Bool) {
        inView = true
        super.viewWillAppear(animated)
        load()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        inView = true
        if model.needsInitialRead { load() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        inView = false
        loadTask?.cancel()
        loadTask = nil
    }

    deinit { loadTask?.cancel() }

    func loadDetails() async {}

    fileprivate func recheck(_ cause: PriceCheckLifetime.Cause) {
        // A read left over from before the app was in the background may never answer.
        if cause == .foreground, model.sending == nil { loadTask?.cancel(); loadTask = nil }
        load()
    }

    private func load(refresh: Bool = false) {
        guard inView, model.isCurrent, model.sending == nil else { return }
        if refresh { loadTask?.cancel() } else if loadTask != nil { return }
        loadTask = Task { [weak self, model] in
            if refresh || model.needsInitialRead { await model.load() }
            guard !Task.isCancelled else { return }
            await self?.loadDetails()
            if !Task.isCancelled { self?.loadTask = nil }
        }
    }

    func availability(width: CGFloat, category: UIContentSizeCategory, feedback: [MenuBox],
                      provesGone: @escaping () -> Bool) -> [MenuBox] {
        if model.isCurrent, let problem = model.problem {
            return [SignInsLayout.note(problem, width: width, category: category,
                link: (SignInsWords.refresh, { [weak self] in self?.load(refresh: true) }))] + feedback
        }
        if model.isCurrent, model.needsInitialRead || model.reading || model.sending != nil {
            return [.spinner(category: category).inset(top: 24, width: width, centered: true)] + feedback
        }
        if feedback.isEmpty, inView, !closing, provesGone() {
            closing = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                if inView, model.sending == nil, provesGone() { close?() } else { closing = false }
            }
        }
        return [SignInsLayout.note(SignInsWords.noLongerAvailable, width: width, category: category)] + feedback
    }

    func notes(at place: SignInNote.Place) -> [SignInNote] {
        [model.note, model.actionWarning].compactMap { $0 }.filter { $0.rowID == rowID && $0.place == place }
    }
}

/// A sign-in's facts, access and actions. A copy shows facts only.
@MainActor
final class SignInPage: SignInSourcePage {
    private let openAccess: (String) -> Void
    private let openComputer: (SignInsComputer) -> Void
    private let openURL: @MainActor (URL) -> Void
    private let canOpenWeb = AppStores.current.reachesOutside
    var reviewBotDeletion: ((SignInRow) async -> (BotLinksTokenDeletion.Preparation, () -> Bool))?
    private var preparingBotDeletion = false
    /// Set until the page has asked how the key is paid by itself, once.
    private var asksCost: Bool
    private lazy var priceChecks = PriceCheckLifetime(check: { [weak self] in self?.recheck($0) })

    init(model: SignInsModel, rowID: String, asksCost: Bool = false, openAccess: @escaping (String) -> Void,
         openComputer: @escaping (SignInsComputer) -> Void,
         openURL: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) }, close: @escaping () -> Void) {
        self.asksCost = asksCost
        self.openAccess = openAccess
        self.openComputer = openComputer
        self.openURL = openURL
        super.init(model: model, rowID: rowID, close: close)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        priceChecks.start(in: view.window?.windowScene)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        priceChecks.stop()
    }

    override func loadDetails() async {
        guard let row = model.row(rowID) else { return }
        await model.loadPlans(for: row)
        guard asksCost, !Task.isCancelled, inView else { return }
        asksCost = false
        presentCost()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard model.problem == nil, let row = model.row(rowID) else {
            let feedback = notes(.facts, width: width, category: category) + notes(.actions, width: width, category: category)
            return availability(width: width, category: category, feedback: feedback) { [model, rowID] in
                model.provesRowIsGone(rowID)
            }
        }
        let home = model.paired(memberID: row.homeComputer)?.name
        let offered = model.canManage ? model.offered : []
        let pricesWithdrawn = model.pricesWithdrawn(for: row)
        let copy = SignInsPresentation.page(row, computer: model.computer.name, home: home, offered: offered,
                                            planChoices: model.planChoices(for: row),
                                            providerName: model.providerName(for: row), pricesWithdrawn: pricesWithdrawn,
                                            isOldCopy: model.isOldCopy(row))
        var boxes = [header(row, copy: copy, width: width, category: category)]
        if model.binding != nil || row.thisComputerOnly == true {
            let source = row.thisComputerOnly == true ? SignInsWords.onlyOn(model.computer.name) : model.computer.name
            boxes.append(SignInsLayout.note(source, width: width, category: category, mark: false)
                .inset(bottom: 10))
        }
        if model.binding != nil, model.isReadOnly, !row.isCopy {
            boxes.append(SignInsLayout.note(SignInsWords.readOnly(computer: model.computer.name), width: width, category: category)
                .inset(bottom: 10))
        }
        boxes.append(SignInsLayout.factCard(facts(row, copy: copy), width: width, category: category))
        if pricesWithdrawn {
            boxes.append(SignInsLayout.note(SignInsWords.plansWithdrawn, width: width, category: category).inset(top: 10))
        }
        boxes += notes(.facts, width: width, category: category)
        if let closing = copy.closing {
            boxes.append(SignInsLayout.note(closing, width: width, category: category, mark: false).inset(top: 10))
        }
        if !copy.access.isEmpty {
            boxes.append(SignInsLayout.section(SignInsWords.accessYouGave, width: width, category: category)
                .inset(top: SignInsLayout.cardGap, bottom: 8))
            let offersRemoval = model.offers(.manageRevokeGrant)
            let rows = copy.access.map { access in
                SignInsLayout.Fact(label: access.label, trailing: offersRemoval ? .chevron : .none,
                                    open: offersRemoval ? { [model, openAccess] in
                                        guard model.stillShows(row) else { return }
                                        openAccess(access.grantID)
                                    } : nil)
            }
            boxes.append(SignInsLayout.factCard(rows, width: width, category: category))
        }
        if !copy.actions.isEmpty {
            let actions = copy.actions.map { action in
                SignInsLayout.Action(title: action.title, destructive: action.operation == .manageRemove,
                                     enabled: model.sending == nil && !preparingBotDeletion) { [weak self] in self?.perform(action, on: row) }
            }
            boxes.append(SignInsLayout.actionCard(actions, width: width, category: category).inset(top: SignInsLayout.actionGap))
            if preparingBotDeletion {
                boxes.append(.spinner(category: category).inset(top: 10, width: width, centered: true))
            }
        }
        boxes += notes(.actions, width: width, category: category)
        return boxes
    }

    private func header(_ row: SignInRow, copy: SignInPageCopy, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        var parts = [SignInsLayout.tile(row, side: 72)]
        parts.append(MenuBox.text(copy.name, PaperText.font(.title2, category: category, weight: .semibold), PaperPalette.ink,
                                  width: width, header: true, alignment: .center).inset(top: 12))
        if let subtitle = copy.subtitle {
            parts.append(MenuBox.text(subtitle, SignInsLayout.valueFont(category), PaperPalette.inkSoft, width: width,
                                      alignment: .center).inset(top: 4))
        }
        return MenuBox.column(parts, gap: 0, centered: true, width: width).inset(top: 12, bottom: 24)
    }

    private func facts(_ row: SignInRow, copy: SignInPageCopy) -> [SignInsLayout.Fact] {
        var facts: [SignInsLayout.Fact] = []
        if let versions = copy.versions {
            let offers = model.offers(.manageSyncResolve)
            facts.append(.init(label: versions, labelColor: PaperPalette.warning, symbol: "exclamationmark.circle",
                               trailing: offers ? .chevron : .none,
                               open: offers ? { [weak self] in self?.withCurrent(row) { $0.presentChooser() } } : nil))
        }
        if let state = copy.state {
            let detail = [state.note, state.elsewhere].compactMap { $0 }.joined(separator: "\n")
            facts.append(.init(label: state.line, labelColor: state.isProblem ? PaperPalette.warning : PaperPalette.ink,
                               detail: detail.isEmpty ? nil : detail))
            if canOpenWeb, let link = state.link, let url = state.linkURL {
                facts.append(.init(label: link, labelColor: PaperPalette.info, trailing: .outward,
                                    open: { [model, openURL] in if model.stillShows(row) { openURL(url) } }))
            }
        }
        for fact in copy.facts {
            let open: (() -> Void)? = switch fact.opens {
            case .cost?: { [weak self] in self?.withCurrent(row) { $0.presentCost() } }
            case .plan?: { [weak self] in self?.withCurrent(row) { $0.presentPlans() } }
            case .chooser?: { [weak self] in self?.withCurrent(row) { $0.presentChooser() } }
            case nil: nil
            }
            facts.append(.init(label: fact.label, value: fact.value, detail: fact.detail,
                               trailing: open == nil ? .none : .chevron, open: open))
        }
        return facts
    }

    private func withCurrent(_ row: SignInRow, open: (SignInPage) -> Void) {
        guard model.stillShows(row) else { return }
        open(self)
    }

    private func notes(_ place: SignInNote.Place, width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        notes(at: place).map { note in
            var link: (title: String, open: () -> Void)?
            if let row = model.row(rowID), model.stillShows(row) {
                if let computer = note.openOn {
                    link = (SignInsWords.openOn(computer.name), { [model, openComputer] in
                        if model.stillShows(row) { openComputer(computer) }
                    })
                } else if note.offersChooser, model.offers(.manageSyncResolve) {
                    link = (SignInsWords.chooseVersion, { [weak self] in self?.withCurrent(row) { $0.presentChooser() } })
                }
            }
            return SignInsLayout.note(note.words, width: width, category: category, link: link).inset(top: 10)
        }
    }

    private func perform(_ action: SignInPageCopy.Action, on row: SignInRow) {
        let change: SignInChange? = switch action {
        case .fixCondition: row.clearCondition
        case .turnBackOn: row.turnBackOn
        case .signOut: row.signOut
        case .delete: row.remove
        case .keepOnly, .shareWithAll: row.changeComputers
        }
        guard let change else { return }
        if case .delete = action, let reviewBotDeletion, let provider = row.providerID,
           BotLinksTokenDeletion.canBeBotToken(provider) {
            confirmBotDeletion(row, review: reviewBotDeletion)
            return
        }
        let model = model
        let rowID = rowID
        Task { await model.perform(change, rowID: rowID, place: .actions, reviewed: row) }
    }

    private func confirmBotDeletion(_ row: SignInRow,
                                    review: @escaping (SignInRow) async -> (BotLinksTokenDeletion.Preparation, () -> Bool)) {
        guard !preparingBotDeletion, model.sending == nil, model.stillShows(row), presentedViewController == nil else { return }
        preparingBotDeletion = true
        model.clearNote()
        refresh()
        Task { [weak self] in
            let (prepared, stillKnowsComputers) = await review(row)
            guard let self else { return }
            preparingBotDeletion = false
            refresh()
            guard inView, model.stillShows(row), presentedViewController == nil else { return }
            guard stillKnowsComputers() else { model.couldNotCheckBotDeletion(row); return }
            switch prepared {
            case .ordinary: await model.perform(row.remove, rowID: rowID, place: .actions, reviewed: row)
            case .unavailable: model.couldNotCheckBotDeletion(row)
            case .prompt(let deletion):
                let words = CauseText()
                let button = SignInsWords.delete(SignInChoiceSheet.displayName(row))
                let message = [deletion.words.goes, deletion.words.then].compactMap { $0 }.map(words.string).joined(separator: "\n\n")
                let prompt = PaperConfirmationContent.Prompt(title: button, message: message, confirmTitle: button)
                PaperConfirmationController(prompt) { [weak self] in
                    guard let self, viewIfLoaded?.window != nil else { return }
                    Task { [model, rowID] in
                        await model.perform(row.remove, rowID: rowID, place: .actions, reviewed: row,
                                            botDeletion: deletion, stillKnowsBotComputers: stillKnowsComputers)
                    }
                }.present(from: self)
            }
        }
    }

    func presentChooser() {
        guard presentedViewController == nil, let row = model.row(rowID), let conflict = row.conflict,
              model.offers(.manageSyncResolve) else { return }
        let choices = conflict.map { item in
            SignInChoiceSheet.Choice(
                id: item.itemID,
                title: model.versionComputer(owner: item.owner) ?? SignInsWords.anotherComputer,
                detail: item.createdAtMs.map { SignInsWords.created(SignInsDates.date(ms: $0)) },
                badge: item.inUse ? SignInsWords.inUseHere : nil)
        }
        let model = model
        let rowID = rowID
        let sheet = SignInChoiceSheet(
            title: SignInsWords.chooseTitle(SignInChoiceSheet.displayName(row)), intro: SignInsWords.chooseIntro,
            choices: choices, selected: nil,
            footer: [SignInsWords.chooseOutcome, SignInsWords.chooseOffline], confirm: SignInsWords.keepSelected
        ) { chosen in
            guard let change = row.keepVersion(chosen) else { return }
            Task { await model.perform(change, rowID: rowID, place: .facts, reviewed: row) }
        }
        present(sheet, animated: true)
    }

    /// The plan sheet: Model Catalog's plans for the row's provider, with the
    /// plan the vault found marked, and "Let the vault find it" when the
    /// person set the plan themselves.
    func presentPlans() {
        guard presentedViewController == nil, let row = model.row(rowID), model.offers(.manageSetPlan) else { return }
        guard let draft = model.planDraft(for: row) else { return }
        model.clearWarning()
        let plans = draft.plans
        let setByPerson = row.plan?.source == "operator"
        let current = row.plan?.tier
        let choices = plans.map { plan in
            SignInChoiceSheet.Choice(id: plan.tier, title: plan.displayName, detail: nil,
                                     badge: !setByPerson && plan.tier == current ? SignInsWords.foundByTheVault : nil,
                                     mark: .letter)
        }
        let found: String? = setByPerson ? nil : row.plan.flatMap { plan in
            plan.name ?? plans.first { $0.tier == plan.tier }?.displayName ?? plan.tier
        }
        let model = model
        let rowID = rowID
        let findIt: @MainActor () -> Void = {
            Task { await model.perform(row.setPlan(tier: nil), rowID: rowID, place: .facts, reviewed: row) }
        }
        let extra: (title: String, perform: @MainActor () -> Void)? = setByPerson
            ? (title: SignInsWords.letTheVaultFindIt, perform: findIt) : nil
        let sheet = SignInChoiceSheet(
            title: SignInsWords.planTitle(row.name), intro: found.map(SignInsWords.planFound), choices: choices,
            selected: plans.contains { $0.tier == current } ? current : nil, footer: [], confirm: SignInsWords.setThisPlan,
            extra: extra, isLive: { model.prices.holds(draft) }, onStale: { model.planSheetClosed(rowID: rowID) }
        ) { tier in
            Task { await model.perform(row.setPlan(tier: tier), rowID: rowID, place: .facts, reviewed: row, draft: draft) }
        }
        present(sheet, animated: true)
    }

    func presentCost() {
        guard presentedViewController == nil, let row = model.row(rowID), model.offers(.manageSetChargeBasis) else { return }
        let choices = SignInCostChoice.allCases.map {
            SignInChoiceSheet.Choice(id: $0.title, title: $0.title, detail: $0.detail, badge: nil)
        }
        let model = model
        let rowID = rowID
        let sheet = SignInChoiceSheet(
            title: SignInsWords.costTitle(SignInChoiceSheet.displayName(row)), intro: nil, choices: choices,
            selected: SignInCostChoice.current(row)?.title, footer: [], confirm: SignInsWords.save,
            warning: { chosen in
                SignInCostChoice.allCases.first { $0.title == chosen }?
                    .warning(on: row, pricesWithdrawn: model.pricesWithdrawn(for: row))
            },
            note: SignInsWords.costNote,
            // With no setting of the person's own to remove, the default can
            // only come from the withdrawn list.
            available: { chosen in
                chosen != SignInCostChoice.useTheDefault.title || row.chargeBasisIsChosen || !model.pricesWithdrawn(for: row)
            },
            unavailableLine: SignInsWords.costWithdrawn
        ) { chosen in
            guard let choice = SignInCostChoice.allCases.first(where: { $0.title == chosen }) else { return }
            Task { await model.perform(row.setChargeBasis(choice.basis), rowID: rowID, place: .facts, reviewed: row) }
        }
        present(sheet, animated: true)
    }
}

/// One access the person gave on a sign-in: its name, what it uses, and
/// Remove access.
@MainActor
final class SignInAccessPage: SignInSourcePage {
    let grantID: String

    init(model: SignInsModel, rowID: String, grantID: String, close: @escaping () -> Void) {
        self.grantID = grantID
        super.init(model: model, rowID: rowID, close: close)
    }

    required init?(coder: NSCoder) { nil }
    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let feedback = notes(at: .access(grantID)).map {
            SignInsLayout.note($0.words, width: width, category: category).inset(top: 10)
        }
        let access = model.row(rowID).flatMap { row -> (SignInRow, String)? in
            let matches = row.permissions.filter { $0.id.utf8.elementsEqual(grantID.utf8) }
            guard !row.isCopy, matches.count == 1, let label = matches.first?.label else { return nil }
            return (row, label)
        }
        guard model.problem == nil, let (row, label) = access else {
            return availability(width: width, category: category, feedback: feedback) { [model, rowID, grantID] in
                model.provesGrantIsGone(grantID, on: rowID)
            }
        }
        var boxes = [MenuBox.text(label, PaperText.font(.title2, category: category, weight: .semibold), PaperPalette.ink,
                                  width: width, header: true, alignment: .center).inset(top: 12, bottom: 24)]
        var facts: [SignInsLayout.Fact] = []
        if row.kindValue == .account, let account = row.label, !account.isEmpty {
            facts.append(.init(label: SignInsWords.signedInAs, value: account))
        }
        facts.append(.init(label: SignInsWords.signIn, value: row.name))
        boxes.append(SignInsLayout.factCard(facts, width: width, category: category))
        if model.offers(.manageRevokeGrant) {
            let model = model
            let rowID = rowID
            let grantID = grantID
            let remove = SignInsLayout.Action(title: SignInsWords.removeAccess, destructive: true, enabled: model.sending == nil) {
                Task { await model.perform(.removeAccess(grantID: grantID), rowID: rowID, place: .access(grantID), reviewed: row) }
            }
            boxes.append(SignInsLayout.actionCard([remove], width: width, category: category).inset(top: SignInsLayout.actionGap))
        }
        return boxes + feedback
    }
}
