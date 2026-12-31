import SignedKit
import UIKit

/// Everybody who has a permission, or what one of them has. The shared rules say all of it (`PermissionDriver`); here it's only drawn.
///
/// The first page has a second part, the history of answers, once a paired computer keeps one.
final class PermissionsScreen: MenuScrollPage, UIScrollViewDelegate {
    typealias Rules = PermissionRules

    override var reusesTextMeasurements: Bool { true }
    enum Part: CaseIterable {
        case allowedNow, history

        var title: String {
            switch self {
            case .allowedNow: String(localized: .Permissions.permPartNow)
            case .history: String(localized: .Permissions.permPartHistory)
            }
        }
    }

    private let driver: PermissionDriver
    private let fleet: PermissionsFleetContext
    private let route: PermissionsRoute
    private let navigator: ScreenNavigator?
    private let history: HistoryDriver?
    private(set) var part = Part.allowedNow
    private var timeline = AnswerHistoryTimeline()
    private var rowWidth: CGFloat = 0
    private var rowCategory = UIContentSizeCategory.unspecified
    private var readingMore = false
    private var answerWasOpened = false
    private var historyBackgrounded = false
    private lazy var parts = PaperTabs(Part.allCases.map(\.title)) { [weak self] in self?.choose(Part.allCases[$0]) }
    private lazy var filters = HistoryFilterBar(onAnswerer: { [weak self] answerer in
        self?.filterHistory { $0.choose(answerer) }
    }, onFonso: { [weak self] fonso in
        self?.filterHistory { $0.choose(fonso: fonso) }
    })
    private lazy var more = AnswerHistoryMoreButton { [weak self] in self?.confirmDeletion(on: $0) }
    private let search = PaperSearchRow(prompt: String(localized: .Permissions.permSearch))
    private let checkedLabel = UILabel()
    private var query = ""
    private var snapshot = Snapshot()
    private var sceneState: UIScene.ActivationState
    private var following: Task<Void, Never>?
    private var appeared = false
    private let pull = UIRefreshControl()
    private var pulledAt: Date?
    /// Where each row of a holder's page starts, for a line that leads to one.
    private var permissionTops: [String: CGFloat] = [:]
    private var rowToShow: String?
    private lazy var asking = PermissionAsking(on: self, driver: driver)
    #if DEBUG
    /// For a picture of the question.
    var pressesTheFirstRow = false
    #endif

    init(driver: PermissionDriver, fleet: PermissionsFleetContext, route: PermissionsRoute = .holders,
         sceneState: UIScene.ActivationState = .foregroundActive, navigator: ScreenNavigator? = nil,
         clock: MenuPageClock = MenuPageClock(), history: HistoryDriver? = nil) {
        (self.driver, self.fleet, self.route, self.navigator, self.history) = (driver, fleet, route, navigator, history)
        self.sceneState = sceneState
        if case let .row(_, key) = route { rowToShow = key }
        super.init(clock: clock, cadence: .periodic(30))
        close = navigator?.close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 20 }
    override var sides: CGFloat { 20 }

    override func viewDidLoad() {
        super.viewDidLoad()
        pull.tintColor = PaperPalette.ink
        pull.addAction(UIAction { [weak self] _ in self?.pulled() }, for: .valueChanged)
        scroll.refreshControl = pull
        scroll.keyboardDismissMode = .interactive
        search.onQuery = { [weak self] query in
            guard let self, self.query != query else { return }
            self.query = query
            refresh()
        }
        checkedLabel.isAccessibilityElement = true
        if history != nil { scroll.delegate = self }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if history != nil { more.place(on: view) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        follow()
        // Returning from an answer keeps the same list and the same place in it.
        if answerWasOpened {
            answerWasOpened = false
            history?.tell(.closeAnswer)
        }
        resumeHistory()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showRow(animated: false)
        readOnNearEnd()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        follow()
        // What only a reader of the page had to know goes with it.
        if route == .holders, isLeavingParent || navigationController == nil {
            driver.tell(.closeOverTheRules)
            if part == .history { history?.close() }
        }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        if state == .background, part == .history { historyBackgrounded = true }
        sceneState = state
        follow()
        resumeHistory()
    }

    private func resumeHistory() {
        guard historyBackgrounded, part == .history, appeared, sceneState == .foregroundActive else { return }
        historyBackgrounded = false
        history?.cameBack()
    }

    /// The computers are read while the page is on the screen of an app that is in front.
    private func follow() {
        guard appeared, sceneState == .foregroundActive else {
            following?.cancel()
            following = nil
            return
        }
        guard following == nil else { return }
        following = Task { [driver] in await driver.follow() }
    }

    // MARK: History

    func choose(_ part: Part) {
        guard part != self.part, let history else { return }
        view.endEditing(true)
        self.part = part
        historyBackgrounded = false
        pull.endRefreshing()
        timeline = .init()
        scroll.setContentOffset(.zero, animated: false)
        if part == .history { history.open() } else { history.close() }
        refresh()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func pulled() {
        guard part == .history else {
            driver.read()
            pulledAt = .now
            // It ends with the first answer (`refresh`), or here when nobody answers.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.endPull()
            }
            return
        }
        history?.refresh()
        refresh()
    }

    private func endPull() {
        guard pulledAt != nil else { return }
        pulledAt = nil
        pull.endRefreshing()
    }

    private func filterHistory(_ choice: (HistoryDriver) -> Void) {
        guard let history else { return }
        timeline = .init()
        scroll.setContentOffset(.zero, animated: false)
        choice(history)
    }

    override func refresh() {
        // A computer that answers late can add rows above the one being read,
        // and the lines about absent computers come and go. That row stays put.
        let offset = scroll.contentOffset.y
        let anchor = part == .history && offset >= 0 ? timeline.firstVisible(at: offset) : nil
        let width = rowWidth, category = rowCategory, checked = snapshot.checked
        super.refresh()
        asking.follow()
        if let anchor, width == rowWidth, category == rowCategory, let delta = timeline.displacement(of: anchor), delta != 0 {
            let bottom = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            scroll.contentOffset.y = max(0, min(bottom, offset + delta))
        }
        if part == .history, snapshot.history?.page.isRefreshing != true { pull.endRefreshing() }
        if pulledAt != nil, snapshot.checked != checked { endPull() }
        readOnNearEnd()
        if rowToShow != nil, view.window != nil { showRow(animated: false) }
        #if DEBUG
        if pressesTheFirstRow, view.window != nil, let row = snapshot.holder?.rows.first, let button = row.buttons.first {
            pressesTheFirstRow = false
            press(button.command, on: row)
        }
        #endif
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { readOnNearEnd() }

    /// Reads on while less than a screen of rows is left below, so that the
    /// next ones usually stand there before the person arrives.
    private func readOnNearEnd() {
        guard part == .history, !readingMore, appeared, view.window != nil, scroll.bounds.height > 0,
              snapshot.history?.page.more == .can,
              scroll.contentSize.height - scroll.bounds.maxY < scroll.bounds.height else { return }
        readingMore = true
        Task { [weak self] in
            guard let self else { return }
            defer { readingMore = false }
            if part == .history, appeared, let history, history.page()?.more == .can { history.more() }
        }
    }

    private func open(_ key: String) {
        guard let history, let navigator else { return }
        history.tell(.openAnswer(row: key))
        guard history.answer()?.key == key else { return }
        answerWasOpened = true
        navigator.open(.answeredRequest(.init(key: key)))
    }

    private func confirmDeletion(on computer: String) {
        guard presentedViewController == nil, let history else { return }
        history.tell(.pressDelete(computer: computer))
        guard let question = history.question() else { return }
        DeleteHistorySheet(driver: history, question: question).present(from: self)
    }

    // MARK: What is drawn

    private struct Snapshot: Equatable {
        var isWaiting = false
        var page: Rules.Page?
        /// The groups that always stand there, in case the page doesn't have them.
        var empty: [Rules.Holder] = []
        var found: Rules.Search?
        var holder: Rules.HolderPage?
        var creatures: [String: UIImage] = [:]
        var query = ""
        /// The times in the sentences move on.
        var minute = 0
        var hasParts = false
        var history: AnswerHistoryList?
        var deletable: [AnswerHistoryMoreButton.Computer] = []

        var checked: SharedSentence? { (page?.checked ?? holder?.checked)?.words }
    }

    override func renderToken() -> MenuRenderToken {
        var next = Snapshot()
        if let history {
            next.hasParts = history.isOffered || part == .history
            if part == .history {
                if let page = history.page() {
                    let says = PermissionSays(now: now)
                    next.history = AnswerHistoryList(page, says: says) { [fleet] in fleet.agents[$0]?.creature }
                    next.deletable = page.delete.map { .init(id: $0.computer, title: says($0.label).text) }
                }
                snapshot = next
                return MenuRenderToken(next)
            }
        }
        next.isWaiting = !driver.hasBegun
        next.minute = Int(now.timeIntervalSince1970 / 60)
        var shown: [Rules.Holder] = []
        switch route {
        case .holders:
            next.query = query
            next.page = driver.page()
            if PermissionSearch(query).isEmpty {
                let there = Set(next.page?.holders.map(\.key) ?? [])
                next.empty = Rules.HolderKey.standing.filter { !there.contains($0) }.compactMap { driver.holder($0)?.holder }
                shown = next.page?.holders ?? []
            } else {
                next.found = driver.search(query)
                shown = next.found?.groups.map(\.holder) ?? []
            }
        case let .holder(key), let .row(key, _):
            next.holder = driver.holder(key)
            shown = (next.holder?.holder).map { [$0] } ?? []
        }
        for id in shown.compactMap(\.fonso) { next.creatures[id] = fleet.agents[id]?.creature }
        snapshot = next
        return MenuRenderToken(next)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = PermissionsLayout(width: width, category: category, says: PermissionSays(now: now))
        updateBar(layout.says)
        var result: [MenuBox] = []
        if history != nil { more.show(snapshot.deletable, on: view) }
        if snapshot.hasParts {
            let height = parts.configure(selected: part == .history ? 1 : 0,
                                         font: PaperText.font(.subheadline, category: category, weight: .semibold), width: width)
            result.append(MenuBox(size: CGSize(width: width, height: height)) { [parts] in parts }.retainingView(for: "permissions-parts"))
            if snapshot.history == nil { result.append(.empty(16)) }
        }
        if let list = snapshot.history, let history {
            let historyLayout = AnswerHistoryLayout(width: width, category: category, says: layout.says)
            let height = filters.configure(list.page, says: layout.says, width: width, category: category)
            result.append(.empty(10))
            result.append(MenuBox(size: CGSize(width: width, height: height)) { [filters] in filters }.retainingView(for: "history-filters"))
            result += list.boxes(historyLayout, driver: history) { [weak self] in self?.open($0) }
            timeline = .init(keys: list.page.rows.map(\.key), boxes: result, top: topPadding)
            (rowWidth, rowCategory) = (width, category)
            return result
        }
        timeline = .init()
        if part == .history { return result }
        if route == .holders { result += holders(layout) } else { result += permissions(layout, below: result) }
        return result
    }

    private func holders(_ layout: PermissionsLayout) -> [MenuBox] {
        var result: [MenuBox] = []
        let width = layout.width, category = layout.category, page = snapshot.page
        if let checked = page?.checked, checked.old { result.append(self.checked(checked.words, layout)) }
        for card in page?.restored ?? [] {
            result.append(layout.restored(card) { [driver] in
                driver.tell(.dismissWentBack(computer: card.computer, noticedAtMs: card.noticedAtMs))
            }.inset(bottom: 12))
        }
        search.configure(query: query, category: category)
        result.append(MenuBox(size: CGSize(width: width, height: PaperSearchRow.height(category)), make: { [search] in search })
            .retainingView(for: "permissions-search"))
        guard !snapshot.isWaiting, let page else { return result + [reading(layout).inset(top: 28)] }
        if !page.said.isEmpty { result.append(layout.said(page.said).inset(top: 16)) }
        if let found = snapshot.found { return result + results(found, layout) }
        // Without anybody in the list, what isn't known is the first thing to say.
        let notes = page.notes.isEmpty ? [] : [layout.notes(page.notes).inset(top: 16)]
        let empty = page.empty.map { [layout.notes([], below: $0).inset(top: 16)] } ?? []
        return result + (page.holders.isEmpty ? notes + empty + roster(page, layout) : roster(page, layout) + notes)
    }

    private func checked(_ words: SharedSentence, _ layout: PermissionsLayout) -> MenuBox {
        let line = layout.says(words), width = layout.width
        checkedLabel.attributedText = PermissionText.spoken([line])
        checkedLabel.font = PaperText.font(.footnote, category: layout.category)
        checkedLabel.textColor = PaperPalette.inkSoft
        checkedLabel.numberOfLines = 0
        checkedLabel.lineBreakMode = .byWordWrapping
        let height = MenuBox.text(line.text, checkedLabel.font, PaperPalette.inkSoft, width: width).size.height + 12
        return MenuBox(size: CGSize(width: width, height: height)) { [checkedLabel] in
            // The label's own bounds exclude the space before search.
            let container = UIView()
            checkedLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.bounds.size = CGSize(width: width, height: height)
            checkedLabel.frame = CGRect(x: 0, y: 0, width: width, height: height - 12)
            container.addSubview(checkedLabel)
            return container
        }.retainingView(for: "permissions-checked")
    }

    /// Stands there until the list from the last start or the first answer is there, so it never pushes rows down.
    private func reading(_ layout: PermissionsLayout) -> MenuBox {
        .column([.spinner(PaperPalette.inkSoft, category: layout.category),
                 .text(String(localized: .Permissions.permReading), PaperText.font(.footnote, category: layout.category), PaperPalette.inkSoft,
                       width: layout.width, alignment: .center)],
                gap: 12, centered: true, width: layout.width)
    }

    private func roster(_ page: Rules.Page, _ layout: PermissionsLayout) -> [MenuBox] {
        let holders = page.holders + snapshot.empty
        func isFonso(_ holder: Rules.Holder) -> Bool { holder.fonso != nil || holder.key == .anyFonso }
        func isProject(_ holder: Rules.Holder) -> Bool { if case .project = holder.key { true } else { false } }
        func group(_ title: SharedSentence?, _ holders: [Rules.Holder], detailed: Bool) -> [MenuBox] {
            guard !holders.isEmpty else { return [] }
            let links = holders.enumerated().map { index, holder in
                layout.link(holder, detailed: detailed, counted: page.checked != nil, creature: holder.fonso.flatMap { snapshot.creatures[$0] }, divider: index < holders.count - 1) {
                    [weak self] in self?.open(.holder(holder.key))
                }
            }
            let card = MenuBox.scrollGroup(links, width: layout.width, top: title == nil ? 20 : 10, style: .paper)
            return (title.map { [layout.heading(layout.says($0).text).inset(top: 20)] } ?? []) + [card]
        }
        let others = holders.filter { !isFonso($0) && !isProject($0) }
        // Those that always stand there keep their places, whether they have something or not.
        let standing = Rules.HolderKey.standing.compactMap { key in others.first { $0.key == key } }
        return group(page.fonsos, holders.filter(isFonso), detailed: true) + group(nil, holders.filter(isProject), detailed: false)
            + group(page.other, standing + others.filter { !Rules.HolderKey.standing.contains($0.key) }, detailed: false)
    }

    private func results(_ found: Rules.Search, _ layout: PermissionsLayout) -> [MenuBox] {
        if let empty = found.empty {
            return [PaperSearchRow.emptyResult(layout.says(empty).text, width: layout.width, category: layout.category).inset(top: 18)]
        }
        let query = PermissionSearch(query)
        return found.groups.flatMap { group -> [MenuBox] in
            let heading = layout.resultHeading(group.holder, creature: group.holder.fonso.flatMap { snapshot.creatures[$0] }, search: query) { [weak self] in
                self?.open(.holder(group.holder.key))
            }.inset(top: 20)
            let rows = group.rows.enumerated().map { index, row in
                layout.result(row, search: query, divider: index < group.rows.count - 1) { [weak self] in self?.open(.row(group.holder.key, row.key)) }
            }
            return [heading] + (rows.isEmpty ? [] : [.scrollGroup(rows, width: layout.width, top: 8, style: .paper)])
        }
    }

    private func permissions(_ layout: PermissionsLayout, below head: [MenuBox]) -> [MenuBox] {
        guard !snapshot.isWaiting, let page = snapshot.holder else { return [reading(layout).inset(top: 12)] }
        var result: [MenuBox] = []
        if !page.said.isEmpty { result.append(layout.said(page.said).inset(bottom: 10)) }
        for all in page.confirmAll {
            result.append(layout.confirmAll(all) { [weak self] in
                self?.asking.ask(.pressConfirmAll(holder: page.holder.key, computer: all.computer))
            }.inset(bottom: 10))
        }
        if let empty = page.empty { result.append(layout.notes(page.notes, below: empty)) }
        permissionTops = [:]
        var top = topPadding + (head + result).map(\.size.height).reduce(0, +)
        // A row that ends with another one stands on that one's card. Should the other one not be there, it has a card of its own.
        let keys = Set(page.rows.map(\.key)), linked = Dictionary(grouping: page.rows) { row in row.parent.flatMap { keys.contains($0) ? $0 : nil } }
        for (index, row) in (linked[nil] ?? []).enumerated() {
            let card = layout.permission(row, linked: linked[row.key] ?? [], press: { [weak self] in self?.press($0, on: $1) },
                                         show: { [weak self] in self?.show($0) })
            let box = card.box.inset(top: index == 0 ? 0 : 10)
            for (key, offset) in card.tops { permissionTops[key] = top + offset }
            result.append(box)
            top += box.size.height
        }
        if page.empty == nil, !page.notes.isEmpty { result.append(layout.notes(page.notes).inset(top: 16)) }
        return result
    }

    private func updateBar(_ says: PermissionSays) {
        if let history = snapshot.history { return setBar(says(history.page.title).text) }
        switch route {
        case .holders: setBar(snapshot.page.map { says($0.title).text } ?? String(localized: .Permissions.permTitle))
        case .holder, .row:
            guard let holder = snapshot.holder?.holder else { return setBar(String(localized: .Permissions.permTitle)) }
            setBar(says(holder.title).text, image: holder.fonso.flatMap { snapshot.creatures[$0] })
        }
    }

    // MARK: What the person does

    private func open(_ route: PermissionsRoute) {
        view.endEditing(true)
        navigator?.open(.permissions(route))
    }

    /// Leads to the refusal that stops a row, on this page or on that of its holder.
    private func show(_ key: String) {
        guard permissionTops[key] == nil else {
            rowToShow = key
            return showRow(animated: true)
        }
        guard let holder = driver.page()?.holders.map(\.key).first(where: { holder in driver.holder(holder)?.rows.contains { $0.key == key } == true }) else { return }
        navigator?.open(.permissions(.row(holder, key)))
    }

    private func showRow(animated: Bool) {
        guard let key = rowToShow, let top = permissionTops[key], scroll.bounds.height > 0 else { return }
        rowToShow = nil
        let lowest = max(0, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, top - topPadding), lowest)), animated: animated)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func press(_ command: Rules.Command, on row: Rules.Row) {
        switch command {
        case .revoke, .allowAgain: asking.ask(.press(row: row.key))
        case let .confirm(computer): asking.ask(.pressConfirm(row: row.key, computer: computer))
        case .other: break
        }
    }

}
