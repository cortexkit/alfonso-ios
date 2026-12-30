import Observation
import SignedKit
import UIKit

/// The sheet of an installation, an update or an approval. A program, a comparison and the form for a key open inside it, over the review.
final class CatalogReviewSheet: UINavigationController, UINavigationControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private let driver: CatalogDriver
    private let reviewPage: CatalogReviewPage
    private let reviewDetents: [UISheetPresentationController.Detent]
    private var isOver = false

    init(driver: CatalogDriver, logoStore: CatalogLogoStore = .shared, creature: @escaping (String) -> UIImage? = { _ in nil },
         directory: AgentCreatureDirectory = .shared, ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
         keys: KeySave.Dependencies = .init()) {
        self.driver = driver
        let page = CatalogReviewPage(driver: driver, logoStore: logoStore, creature: creature, directory: directory, ownerCheck: ownerCheck, keys: keys)
        reviewPage = page
        reviewDetents = page.sheetPresentationController?.detents ?? [.large()]
        super.init(nibName: nil, bundle: nil)
        delegate = self
        setNavigationBarHidden(true, animated: false)
        setViewControllers([page], animated: false)
        PaperSheetStyle.apply(to: self, detents: reviewDetents)
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        presentationController?.delegate = self
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { end() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { end() }

    func close() {
        end()
        dismiss(animated: true)
    }

    /// A request that is under way goes on.
    private func end() {
        guard !isOver else { return }
        isOver = true
        driver.closeReview()
    }

    func show(_ page: UIViewController) {
        guard topViewController === reviewPage, transitionCoordinator == nil else { return }
        sheetPresentationController?.detents = [.large()]
        pushViewController(page, animated: true)
    }

    /// Goes back to the review, also while a page is still coming in.
    func back(animated: Bool = true) {
        guard topViewController !== reviewPage else { return }
        if let transitionCoordinator, transitionCoordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
            Task { @MainActor in self?.back(animated: false) }
        }) { return }
        popToViewController(reviewPage, animated: animated)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if viewController === reviewPage {
            sheetPresentationController?.detents = reviewDetents
            driver.closeText()
        }
        if animated { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    func measureAgain() { sheetPresentationController?.invalidateDetents() }
}

final class CatalogReviewPage: HiringSheet, UIScrollViewDelegate {
    typealias Rules = CatalogRules

    private let driver: CatalogDriver
    private let signIns: CatalogReviewSignIns
    private let logoStore: CatalogLogoStore
    private let creature: (String) -> UIImage?
    /// The Fonsos that this phone knows. Any other name in what the ticks allow has its id beside it.
    private let directory: AgentCreatureDirectory
    private let ownerCheck: () -> DeviceOwnerCheck
    private let keys: KeySave.Dependencies
    private var isObserving = false
    /// Whether the page is on the screen. Before that, no press on it counts.
    private var hasAppeared = false
    private var clock: Task<Void, Never>?
    private var tabs: PaperTabs?
    private var tabNames: [String] = []
    private var offsets: [CGFloat] = [0, 0]
    private var offsetToKeep: CGFloat?
    private var showsEverything = false
    private var showsAllUsers = false
    private var goesToUsers = false
    private var isLayingOut = false
    private var drawnReview: String?
    /// The permissions behind the ticks as they stand on the drawn page.
    private var drawnRows: UInt64?

    private static let rowsTag = 9_158, usersTag = 9_157

    init(driver: CatalogDriver, logoStore: CatalogLogoStore, creature: @escaping (String) -> UIImage?, directory: AgentCreatureDirectory,
         ownerCheck: @escaping () -> DeviceOwnerCheck, keys: KeySave.Dependencies) {
        (self.driver, self.logoStore, self.creature, self.directory, self.ownerCheck, self.keys) = (driver, logoStore, creature, directory, ownerCheck, keys)
        signIns = CatalogReviewSignIns(driver: driver)
        super.init(title: driver.sheet.map { CauseText().string($0.title) } ?? "")
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit { clock?.cancel() }

    override var showsAlternateContent: Bool { showsEverything }
    private var sheet: CatalogReviewSheet? { navigationController as? CatalogReviewSheet }
    private var scroll: UIScrollView? { bodyView.superview as? UIScrollView }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneLeaves(_:)), name: UIScene.willDeactivateNotification, object: nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: CatalogReviewPage, _) in page.sheet?.measureAgain() }
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
        signIns.stop()
    }

    @objc private func sceneLeaves(_ notification: Notification) {
        if notification.object as? UIScene === viewIfLoaded?.window?.windowScene { signIns.stop() }
    }

    override func accessibilityPerformEscape() -> Bool {
        guard let sheet else { return false }
        sheet.close()
        return true
    }

    // MARK: Following the rules

    @objc private func refresh() {
        if !isObserving {
            isObserving = true
            withObservationTracking {
                _ = (driver.sheetChanges, driver.reviewChanges, driver.listChanges)
                for index in driver.review?.signIns?.rows.indices ?? 0..<0 { _ = (signIns.status(index), signIns.key(index)) }
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.isObserving = false
                    self?.refresh()
                }
            }
        }
        guard let now = driver.sheet else {
            if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed { sheet.close() }
            return
        }
        if drawnReview != now.reviewDigest {
            // A program or a key belongs to the review from which it was opened.
            if drawnReview != nil { sheet?.back(animated: false) }
            drawnReview = now.reviewDigest
            (showsEverything, showsAllUsers, goesToUsers, offsets, offsetToKeep) = (false, false, false, [0, 0], 0)
        }
        if hasAppeared, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive { signIns.ask() }
        redraw(heading: words.string(now.title))
        sheet?.measureAgain()
        follow(now)
    }

    /// Draws again when a button wakes up, and when what is left of the review's time reads differently.
    private func follow(_ now: Rules.Sheet) {
        clock?.cancel()
        let moments = [now.readyAt, now.yesReadyAt].filter { $0 > driver.clockNow }, end = now.end
        guard !moments.isEmpty || end != nil else { return clock = nil }
        let said = end.map { words.string($0) }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                guard let clockNow = self?.driver.clockNow else { return }
                let next = moments.filter { $0 > clockNow }.min().map { $0 - clockNow } ?? 5_000
                do { try await Task.sleep(for: .milliseconds(min(5_000, next + 1))) } catch { return }
                guard let self else { return }
                let isAwake = moments.contains { $0 > clockNow && $0 <= self.driver.clockNow }
                guard isAwake || end.map({ self.words.string($0) }) != said else { continue }
                return refresh()
            }
        }
    }

    private var words: CauseText { CauseText(now: .now, steady: driver.clockNow) }

    /// Whether the person sees this page and nothing over it. A press can still come from a page that is on its way out.
    private var isInFront: Bool {
        guard hasAppeared, let sheet, sheet.topViewController === self, sheet.transitionCoordinator == nil, sheet.presentedViewController == nil,
              !sheet.isBeingDismissed else { return false }
        return viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
    }

    private func press(_ action: () -> Void) { if isInFront { action() } }

    // MARK: Scrolling

    override func viewDidLayoutSubviews() {
        isLayingOut = true
        super.viewDidLayoutSubviews()
        if let scroll {
            func move(to y: CGFloat) { scroll.setContentOffset(.init(x: 0, y: max(0, min(y, scroll.contentSize.height - scroll.bounds.height))), animated: false) }
            if let offsetToKeep { move(to: offsetToKeep) }
            offsetToKeep = nil
            if goesToUsers, let users = bodyView.viewWithTag(Self.usersTag) {
                goesToUsers = false
                move(to: users.convert(users.bounds, to: scroll).minY)
            }
        }
        isLayingOut = false
        lookForTheEnd()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { lookForTheEnd() }

    /// A yes signs what the ticks allow, so the last line of that has to have been on the screen.
    private func lookForTheEnd() {
        guard isInFront, !showsEverything, !isLayingOut, offsetToKeep == nil, let drawnRows, let rows = driver.sheet?.rows, rows.id == drawnRows, !rows.wasRead,
              let scroll, scroll.bounds.height > 0, let last = bodyView.viewWithTag(Self.rowsTag) else { return }
        let end = last.convert(last.bounds, to: scroll).maxY
        if end >= scroll.bounds.minY, end <= scroll.bounds.maxY + 1 { driver.rowsWereRead(drawnRows) }
    }

    private func select(_ index: Int) {
        guard let tabs, index != (showsEverything ? 1 : 0), let scroll else { return }
        offsets[showsEverything ? 1 : 0] = offsetToKeep ?? scroll.contentOffset.y
        showsEverything = index == 1
        offsetToKeep = offsets[index]
        _ = tabs.configure(selected: index, font: PaperText.font(.subheadline, category: traitCollection.preferredContentSizeCategory), width: tabs.bounds.width)
        // The tab itself stays where it is, so VoiceOver keeps its focus there.
        view.setNeedsLayout()
    }

    // MARK: Drawing

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let all = boxesWithPinnedParts(layout)
        return (showsEverything ? all.pinned?.alternate ?? all.content : all.content, all.footer)
    }

    override func boxesWithPinnedParts(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox, pinned: PinnedParts?) {
        guard let sheet = driver.sheet else { return (.empty(0), .empty(0), nil) }
        let text = CatalogText(layout: layout, text: words), width = layout.width
        var rows: [MenuBox] = []
        if driver.hasSeveralComputers, let computer = driver.computer(sheet.computer) { rows.append(layout.note(computer.name)) }
        rows += standing(sheet, text)
        let footer = MenuBox.column(footer(sheet, text), gap: 8, width: width)
        guard let review = driver.review else {
            drawnRows = nil
            tabs = nil
            showsEverything = false
            rows.append(text.leading(sheet.key.symbol, width: width, picture: driver.picture(of: sheet.key), store: logoStore) { width in
                .column([text.words(sheet.package, width: width, style: .headline)] + (sheet.name == sheet.package ? [] : [text.code(sheet.name, width: width)]),
                        gap: 4, width: width)
            })
            return (.column(rows, gap: 12, width: width), footer, nil)
        }

        let canChange = sheet.isReviewing && !sheet.choicesAreFixed && driver.clockNow >= sheet.readyAt
        var content = CatalogReviewContent(text: text, review: review, change: sheet.change, picture: { [driver] in driver.picture(of: $0) }, creature: creature)
        content.openSource = { [weak self] tap in self?.press { self?.open { $0.openSource(tap) } } }
        content.openFiles = { [weak self] tap in self?.press { self?.open { $0.openFiles(tap) } } }
        rows += content.above()
        rows += content.ticks(sheet.access, enabled: canChange) { [weak self] access, on in self?.press { self?.driver.allow(access, on) } }
        rows += content.access()
        rows += content.signIns { [weak self] in self?.signIn($0, review, text) ?? .init(status: nil) }
        rows += content.choices(sheet, enabled: canChange) { [weak self] option, on in
            self?.press { self?.driver.choose(option.id, in: option.list, on: on, version: option.version) }
        }
        rows += whatYouAllow(sheet, text)
        // Pinned with the button, these would leave no room for the review at the largest sizes.
        if layout.category.isAccessibilityCategory { rows += besideTheYes(sheet, text) }
        rows += content.publishersNotes()
        if sheet.change == .update, let users = review.usedBy {
            rows.append(layout.group([text.action(users.title) { [weak self] in
                self?.showsAllUsers = true
                self?.goesToUsers = true
                self?.select(1)
                self?.redraw()
            }]))
        }
        let everything = content.everything(showsAllUsers: showsAllUsers) { [weak self] in
            self?.showsAllUsers = true
            self?.offsetToKeep = self?.scroll?.contentOffset.y
            self?.redraw()
        }
        let details = everything.enumerated().map { index, box in
            review.usedBy != nil && index == everything.count - 1 ? tagged(box, Self.usersTag) : box
        }
        return (.column(rows, gap: 12, width: width), footer,
                PinnedParts(header: tabBar(review.tabs.map(text.string), layout), alternate: .column(details, gap: 12, width: width)))
    }

    private func tabBar(_ names: [String], _ layout: HiringLayout) -> MenuBox {
        let bar: PaperTabs
        if let tabs, tabNames == names { bar = tabs } else {
            bar = PaperTabs(names) { [weak self] in self?.select($0) }
            (tabs, tabNames) = (bar, names)
        }
        let height = bar.configure(selected: showsEverything ? 1 : 0, font: PaperText.font(.subheadline, category: layout.category), width: layout.width)
        return layout.box(bar, width: layout.width, height: height)
    }

    private func tagged(_ box: MenuBox, _ tag: Int) -> MenuBox {
        MenuBox(size: box.size) {
            let view = box.make()
            view.tag = tag
            return view
        }
    }

    /// How the request stands, and what has just happened to it.
    private func standing(_ sheet: Rules.Sheet, _ text: CatalogText) -> [MenuBox] {
        let layout = text.layout, width = layout.width
        var rows: [MenuBox] = []
        if let first = sheet.state.first {
            let others = sheet.state.dropFirst().map { text.note($0, width: width) } + sheet.about.map { text.code($0, width: width) }
            let line: MenuBox
            if sheet.isBusy {
                let spinner = MenuBox.spinner(category: layout.category)
                line = .line([spinner, text.words(first, width: width - spinner.size.width - 10)], gap: 10)
                    .combined(text.string(first), traits: [.staticText, .updatesFrequently])
            } else {
                line = text.words(first, width: width, weight: .semibold)
            }
            rows.append(.column([line] + others, gap: 6, width: width))
        }
        if !sheet.computers.isEmpty {
            rows.append(layout.group(sheet.computers.map { text.fact(.init(label: $0.first, values: [.ours($0.second)])) }, ruleStart: layout.cardInset))
        }
        if let news = sheet.news { rows.append(text.warning(news)) }
        if let changed = sheet.changed {
            rows.append(CatalogPageLayout.warning(layout) { width in
                let packages = changed.packages.map { package in
                    MenuBox.column([text.words(package.first, width: width, weight: .semibold)] + package.second.map { text.note($0, width: width) }, gap: 2, width: width)
                }
                return .column([text.words(changed.words, width: width), text.note(changed.title, width: width)] + packages, gap: 6, width: width)
            })
        }
        return rows
    }

    /// What the ticks give for good, on all of the person's computers. These sentences come from the bytes that are signed.
    private func whatYouAllow(_ sheet: Rules.Sheet, _ text: CatalogText) -> [MenuBox] {
        drawnRows = sheet.rows?.id
        guard let allow = sheet.ticksAllow, let said = sheet.ticks else { return [] }
        let layout = text.layout
        var permissions: [ApprovalMachine.ForGood] = []
        if case let .these(these) = allow { permissions = these }
        var rows: [MenuBox] = []
        if !permissions.isEmpty {
            let lines = ChoicePermissionLines(traits: UITraitCollection(preferredContentSizeCategory: layout.category), names: nil, directory: directory)
            let ends = said.words.permissions.map { (computers: $0.computers.map(text.string), replaces: $0.replaces.map(text.string)) }
            let column = ApprovalUI.column(lines.views(permissions, limit: nil, said: ends))
            let height = ceil(column.sizeThatFits(.init(width: layout.inside, height: .greatestFiniteMagnitude)).height)
            rows.append(layout.box(column, width: layout.inside, height: height))
        }
        if case .reading = allow {
            let spinner = MenuBox.spinner(category: layout.category), words = said.words.reason.map { text.words($0, width: layout.inside - spinner.size.width - 10) }
            rows.append(.line([spinner] + (words.map { [$0] } ?? []), gap: 10))
        } else if let reason = said.words.reason { rows.append(text.words(reason)) }
        if case .notRead = allow {
            let title = String(localized: .Elicitations.tryAgain)
            rows.append(layout.words(title, width: layout.inside, weight: .semibold).inset(top: 8, bottom: 8)
                .action(title) { [weak self] in self?.press { self?.driver.readTicksAgain() } })
        }
        rows += said.tooMany.map { text.words($0, color: PaperPalette.brick) }
        if let count = said.count { rows.append(text.note(count)) }
        guard !rows.isEmpty else { return [] }
        let title = said.words.title.map { text.heading($0) } ?? text.heading("")
        return [tagged(text.section(title, rows), Self.rowsTag)]
    }

    private func besideTheYes(_ sheet: Rules.Sheet, _ text: CatalogText) -> [MenuBox] {
        guard let yes = sheet.yes else { return [] }
        let width = text.layout.width
        return (yes.whyNot.map { [text.note($0, width: width, color: PaperPalette.brick)] } ?? [])
            + (yes.asksOnceMore.map { [text.note($0, width: width)] } ?? []) + (sheet.end.map { [text.note($0, width: width)] } ?? [])
    }

    private func footer(_ sheet: Rules.Sheet, _ text: CatalogText) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let yes = sheet.yes {
            if let scroll = yes.scroll { rows.append(text.note(scroll, width: text.layout.width)) }
            // The rules say again whether it counts. A button that only just came under the finger does nothing yet, and looks like that.
            let isReady = sheet.canSayYes && driver.clockNow >= sheet.yesReadyAt
            rows.append(text.capsule(yes.button, symbol: yes.isVerifying || sheet.rows == nil ? nil : ownerCheck().symbol, primary: true, enabled: isReady) { [weak self] in
                self?.press { self?.driver.yes(sheet) }
            })
            if !text.layout.category.isAccessibilityCategory { rows += besideTheYes(sheet, text) }
        }
        if let again = sheet.checkAgain {
            rows.append(text.capsule(again, primary: sheet.yes == nil) { [weak self] in self?.press { self?.driver.checkAgain() } })
        }
        rows.append(text.capsule(sheet.close) { [weak self] in self?.sheet?.close() })
        return rows
    }

    // MARK: Pages over the review

    private func open(_ ask: (CatalogDriver) -> Void) {
        ask(driver)
        guard let id = driver.sheet?.textID else { return }
        sheet?.show(CatalogTextPage(driver: driver, id: id, creature: creature) { [weak self] in self?.sheet?.back() })
    }

    private func signIn(_ index: Int, _ review: Rules.Review, _ text: CatalogText) -> CatalogReviewContent.SignIn {
        var row = CatalogReviewContent.SignIn(status: signIns.status(index), providerID: signIns.ambiguousProvider(index))
        if let key = signIns.key(index) {
            let title = switch key {
            case .add: String(localized: .Catalog.keyAddButton)
            case .saving: String(localized: .Catalog.keyViewSave)
            }
            row.openKey = (title, { [weak self] in self?.press { self?.openKey(index, origins: self?.signIns.origins(index, in: review, text: text) ?? []) } })
        }
        return row
    }

    private func openKey(_ index: Int, origins: [String]) {
        guard let save = signIns.save(index, origins: origins, dependencies: keys, changed: { [weak self] in self?.sheet?.back() }) else { return }
        offsets[0] = scroll?.contentOffset.y ?? 0
        sheet?.show(KeyPage(save: save, showsProviderID: signIns.ambiguousProvider(index) != nil, ownerCheck: ownerCheck) { [weak self, weak save] in
            // The computer offers another form than the one that the page still knows. Nothing leads there before it has said so again.
            if save?.formHasChanged == true { self?.signIns.forgetForm(index) }
            self?.sheet?.back()
        })
    }
}
