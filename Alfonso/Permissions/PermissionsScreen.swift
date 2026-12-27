import SignedKit
import UIKit

/// A fleet's permission holders, or one holder's inventory on the same navigation stack.
/// The holders' page has a second part, the history of answers, once a paired
/// computer keeps one.
final class PermissionsScreen: MenuScrollPage, UIScrollViewDelegate {
    enum Part: CaseIterable {
        case allowedNow, history

        var title: String {
            switch self {
            case .allowedNow: String(localized: .Permissions.permPartNow)
            case .history: String(localized: .Permissions.permPartHistory)
            }
        }
    }

    private let model: PermissionsFleetViewModel
    private let route: PermissionsRoute
    private let navigator: ScreenNavigator?
    private let history: AnswerHistoryModel?
    private(set) var part = Part.allowedNow
    /// Where the rows of the history that is drawn start.
    private var rowTops: [(id: LocatedAnswer.Key, top: CGFloat)] = []
    private var rowWidth: CGFloat = 0
    private var rowCategory = UIContentSizeCategory.unspecified
    private lazy var parts = PaperTabs(Part.allCases.map(\.title)) { [weak self] in self?.choose(Part.allCases[$0]) }
    private lazy var filters = AnswerHistoryFilters(onAnswerer: { [weak self] answerer in
        self?.askHistory { await $0.choose(answerer) }
    }, onFonso: { [weak self] fonso in
        self?.askHistory { await $0.choose(fonsoID: fonso) }
    })
    private lazy var more = AnswerHistoryMoreButton { [weak self] in self?.confirmDeletion(on: $0) }
    private let search = PaperSearchRow(prompt: String(localized: .Permissions.permSearch))
    private let checkedLabel = UILabel()
    private var query = ""
    private var snapshot = Snapshot()
    private var sceneState: UIScene.ActivationState
    private var reloadTask: Task<Void, Never>?
    private var appeared = false
    private var pendingRevoke: LocatedPermissionGrant?
    private let pull = UIRefreshControl()
    /// Where each row of a holder's page starts, for a line that leads to one.
    private var grantTops: [LocatedPermissionGrant.Key: CGFloat] = [:]
    private var rowToShow: LocatedPermissionGrant.Key?

    init(model: PermissionsFleetViewModel, route: PermissionsRoute = .holders, pendingRevoke: LocatedPermissionGrant? = nil,
          sceneState: UIScene.ActivationState = .foregroundActive, navigator: ScreenNavigator? = nil,
          clock: MenuPageClock = MenuPageClock(), history: AnswerHistoryModel? = nil) {
        self.model = model
        self.route = route
        self.navigator = navigator
        self.history = history
        self.pendingRevoke = pendingRevoke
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
        updateBar()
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
        if sceneState == .foregroundActive, route == .holders || !model.hasLoaded { reload() }
        // An answer that was opened comes back to the list as it was left, so
        // appearing again reads no history.
        if let history { Task { await history.findOffers() } }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showRow(animated: false)
        if let pendingRevoke {
            self.pendingRevoke = nil
            confirmRevoke(pendingRevoke, animated: false)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        reloadTask?.cancel()
        reloadTask = nil
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        let wasActive = sceneState == .foregroundActive
        sceneState = state
        guard wasActive != (state == .foregroundActive) else { return }
        reloadTask?.cancel()
        reloadTask = nil
        if appeared && state == .foregroundActive { reload() }
    }

    // MARK: History

    func choose(_ part: Part) {
        guard part != self.part, let history else { return }
        view.endEditing(true)
        self.part = part
        pull.endRefreshing()
        scroll.setContentOffset(.zero, animated: false)
        refresh()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
        if part == .history, !history.hasOpened { askHistory { await $0.refresh() } }
    }

    private func pulled() {
        guard part == .history else { return reload() }
        askHistory { [weak self] history in
            await history.refresh()
            self?.pull.endRefreshing()
        }
    }

    private func askHistory(_ question: @escaping (AnswerHistoryModel) async -> Void) {
        guard let history else { return }
        Task { await question(history) }
    }

    override func refresh() {
        // A computer that answers late can add rows above the one being read,
        // and the lines about absent computers come and go. That row stays put.
        let offset = scroll.contentOffset.y
        let anchor = part == .history && offset >= 0 ? rowTops.last { $0.top <= offset } ?? rowTops.first : nil
        let width = rowWidth, category = rowCategory
        super.refresh()
        if let anchor, width == rowWidth, category == rowCategory, let top = rowTops.first(where: { $0.id == anchor.id })?.top, top != anchor.top {
            scroll.contentOffset.y = max(0, offset + top - anchor.top)
        }
        readOnNearEnd()
        if rowToShow != nil, view.window != nil { showRow(animated: false) }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { readOnNearEnd() }

    /// Reads on while less than a screen of rows is left below, so that the
    /// next ones usually stand there before the person arrives.
    private func readOnNearEnd() {
        guard part == .history, let history, view.window != nil, scroll.bounds.height > 0,
              scroll.contentSize.height - scroll.bounds.maxY < scroll.bounds.height else { return }
        history.readOn()
    }

    private func open(_ answer: LocatedAnswer) {
        guard let history, answer.entry.opensPage else { return }
        navigator?.open(.answeredRequest(.init(answer: answer, names: history.names)))
    }

    private func confirmDeletion(on computer: PermissionsComputer) {
        guard presentedViewController == nil, let history else { return }
        DeleteHistorySheet(history: history, computer: computer).present(from: self)
    }

    private func reload() {
        guard reloadTask == nil else { return }
        let model = model
        reloadTask = Task { [weak self] in
            await model.reload()
            guard !Task.isCancelled else { return }
            if self?.part == .allowedNow { self?.pull.endRefreshing() }
            self?.reloadTask = nil
        }
    }

    private struct Entry: Equatable {
        let id: PermissionSection.Holder
        let title: String
        let creature: UIImage?
        var count: Int
        var projectDetail: String? = nil
        var rows: [PermissionRowPresentation] = []
    }

    private struct Snapshot: Equatable {
        var checked: String?
        var coverage: String?
        var query = ""
        var loading = false
        var waiting = false
        var showNoticesFirst = false
        var entries: [Entry] = []
        var groups: [String?] = []
        var rows: [PermissionRowPresentation] = []
        var workers = 0
        var hasWorkerRows = false
        var lastRead: [TroubleNote] = []
        /// What the page of a holder without permissions says, with what couldn't be read.
        var nothing: [TroubleNote] = []
        var confirmable: [PermissionsFleetViewModel.Waiting] = []
        var notices: [TroubleNote] = []
        var wentBack: [PermissionsFleetViewModel.WentBack] = []
        var hasParts = false
        var history: AnswerHistoryList?
        var deletable: [AnswerHistoryMoreButton.Computer] = []
    }

    override func renderToken() -> MenuRenderToken {
        var next = Snapshot()
        if let history {
            next.hasParts = history.isOffered || part == .history
            if part == .history {
                next.history = AnswerHistoryList(history, now: now) { [model] in model.fleet.agents[$0]?.creature }
                next.deletable = AnswerHistoryMoreButton.computers(of: history)
                snapshot = next
                return MenuRenderToken(next)
            }
        }
        let sections = model.sections
        next.loading = model.shouldShowSpinner
        next.waiting = model.isWaitingForInventory
        next.notices = model.revokeNotices
        switch route {
        case .holders:
            if let date = model.checkedAt { next.checked = PermissionsPresentation.checked(date, now: now) }
            let coverage = model.coverageLines
            if !coverage.isEmpty { next.coverage = coverage.joined(separator: " ") }
            next.wentBack = model.wentBack(now: now)
            next.query = query
            let filter = PermissionSearch(query)
            next.entries = sections.compactMap { section in
                var entry = Entry(id: section.holder, title: section.title,
                                  creature: creature(for: section.holder),
                                  count: section.directGrants.count { !$0.grant.keptRemoval.isKept && $0.grant.hold == nil })
                if case let .project(root, _) = entry.id {
                    entry.projectDetail = root
                    if model.showsComputerNames, let computer = section.grants.first?.computerName {
                        entry.projectDetail = String(localized: .Permissions.permProjectOn(project: root, computer: computer))
                    }
                }
                if !filter.isEmpty {
                    entry.rows = section.grants.filter { row in
                        let grant = row.grant
                        return filter.matches(([grant.permissionTitle, grant.scopeLabel] + [grant.installedModuleTitle].compactMap { $0 }
                            + (model.emailDetails(for: row) ?? [])).joined(separator: " "))
                    }.map { model.rowPresentation($0, now: now, namesHolder: true) }
                    let heading = [entry.title, entry.projectDetail].compactMap { $0 }.joined(separator: " ")
                    if !filter.matches(heading), entry.rows.isEmpty { return nil }
                }
                return entry
            }
            if filter.isEmpty, !next.waiting {
                let present = Set(next.entries.map(\.id))
                for id in PermissionSection.Holder.otherHolders where id != .other && !present.contains(id) {
                    next.entries.append(Entry(id: id, title: id.listTitle, creature: nil, count: 0))
                }
                next.lastRead = model.lastReadNotes
                next.notices += model.computerNotices + model.emptyLines.map { TroubleNote($0) } + model.unreadableModules
                next.showNoticesFirst = sections.isEmpty
            }
        case let .holder(id), let .workers(id), let .row(id, _):
            let section = sections.first { $0.holder == id }
            updateBar(section: section)
            if let section {
                let isWorkerList = route == .workers(id)
                let workers = section.sourceGroups.first?.grants ?? []
                let grants = isWorkerList ? workers : section.directGrants
                next.hasWorkerRows = !isWorkerList && !workers.isEmpty
                next.workers = workers.count { !$0.grant.keptRemoval.isKept && $0.grant.hold == nil }
                if id == .enrolled || id == .modules {
                    for group in section.programGroups(for: grants) {
                        for (index, row) in group.grants.enumerated() {
                            next.groups.append(index == 0 ? group.title : nil)
                            next.rows.append(present(row))
                        }
                    }
                } else {
                    next.rows = grants.map(present)
                }
                next.lastRead = model.lastReadNotes(for: grants)
                next.confirmable = model.waiting(among: grants)
            }
            if next.rows.isEmpty, !next.hasWorkerRows, next.lastRead.isEmpty, !next.loading, !next.waiting {
                next.nothing = [TroubleNote(String(localized: .Permissions.permNoneHeld))] + model.computerNotices + model.unreadableModules
            }
        }
        snapshot = next
        return MenuRenderToken(next)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = PermissionsLayout(width: width, category: category)
        let places = navigator?.places(besides: .permissions) ?? [:]
        var result: [MenuBox] = []
        if let history { more.show(snapshot.deletable, among: history.computers, on: view) }
        if snapshot.hasParts {
            let height = parts.configure(selected: part == .history ? 1 : 0,
                                         font: PaperText.font(.subheadline, category: category, weight: .semibold), width: width)
            result.append(MenuBox(size: CGSize(width: width, height: height)) { [parts] in parts }.retainingView(for: "permissions-parts"))
            if snapshot.history == nil { result.append(.empty(16)) }
        }
        if let history = snapshot.history {
            let height = filters.configure(history.filters, width: width, category: category)
            result.append(.empty(10))
            result.append(MenuBox(size: CGSize(width: width, height: height)) { [filters] in filters }.retainingView(for: "history-filters"))
            result += history.boxes(width: width, category: category) { [weak self] in self?.open($0) }
            rowTops = history.tops(in: result, from: topPadding)
            (rowWidth, rowCategory) = (width, category)
            return result
        }
        rowTops = []
        switch route {
        case .holders:
            if let checked = snapshot.checked {
                checkedLabel.text = checked
                checkedLabel.font = PaperText.font(.footnote, category: category)
                checkedLabel.textColor = PaperPalette.inkSoft
                checkedLabel.accessibilityHint = snapshot.coverage
                checkedLabel.numberOfLines = 0
                checkedLabel.lineBreakMode = .byWordWrapping
                let height = MenuBox.text(checked, checkedLabel.font, PaperPalette.inkSoft, width: width).size.height + 12
                result.append(MenuBox(size: CGSize(width: width, height: height)) { [checkedLabel] in
                    // The label's own bounds exclude the space before search.
                    let container = UIView()
                    checkedLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    container.bounds.size = CGSize(width: width, height: height)
                    checkedLabel.frame = CGRect(x: 0, y: 0, width: width, height: height - 12)
                    container.addSubview(checkedLabel)
                    return container
                }.retainingView(for: "permissions-checked"))
            }
            for note in snapshot.wentBack {
                result.append(layout.wentBack(note) { [model] in Task { await model.dismissWentBack(on: note.id) } }.inset(bottom: 12))
            }
            search.configure(query: query, category: category)
            result.append(MenuBox(size: CGSize(width: width, height: PaperSearchRow.height(category)), make: { [search] in search })
                .retainingView(for: "permissions-search"))
            if snapshot.loading { result.append(reading(width: width, category: category).inset(top: 28)) }
            if !snapshot.lastRead.isEmpty { result.append(layout.notices(snapshot.lastRead, places: places).inset(top: 16)) }
            if snapshot.showNoticesFirst, !snapshot.notices.isEmpty {
                result.append(layout.notices(snapshot.notices, places: places).inset(top: 16))
            }
            if PermissionSearch(query).isEmpty {
                result += roster(layout: layout)
            } else {
                result += searchResults(layout: layout)
            }
        case let .holder(id), let .workers(id), let .row(id, _):
            if snapshot.loading { result.append(reading(width: width, category: category).inset(top: 12)) }
            if !snapshot.lastRead.isEmpty { result.append(layout.notices(snapshot.lastRead, places: places).inset(bottom: snapshot.rows.isEmpty ? 0 : 10)) }
            for waiting in snapshot.confirmable {
                result.append(layout.waiting(PermissionSigningWords.needConfirmation(waiting.rows.count, on: waiting.computerName),
                                             button: PermissionSigningWords.confirm(waiting.covered, of: waiting.rows.count)) { [weak self] in
                    self?.sign(.confirm, waiting.taken, among: waiting.rows)
                }.inset(bottom: 10))
            }
            if !snapshot.nothing.isEmpty { result.append(layout.notices(snapshot.nothing, places: places)) }
            grantTops = [:]
            var top = topPadding + result.map(\.size.height).reduce(0, +)
            func add(_ box: MenuBox) {
                result.append(box)
                top += box.size.height
            }
            for (index, row) in snapshot.rows.enumerated() {
                if snapshot.groups.indices.contains(index), let heading = snapshot.groups[index] {
                    add(layout.heading(heading).inset(top: index == 0 ? 0 : 14, bottom: 8))
                }
                let action: (() -> Void)? = row.canRevoke ? { [weak self] in self?.confirmRevoke(row.located) } : nil
                let sign: (() -> Void)? = row.signing.map { action in { [weak self] in self?.sign(action, [row.located]) } }
                let showStop: (() -> Void)? = row.stoppedBy.map { stopping in { [weak self] in self?.show(stopping) } }
                grantTops[row.located.id] = top
                add(layout.grant(row, revoke: action, sign: sign, showStop: showStop).inset(top: index == 0 ? 0 : 10))
            }
            if snapshot.hasWorkerRows {
                let title = "\(PermissionSourceGroupKind.workersAccess.title) · \(snapshot.workers)"
                result.append(layout.link(title) { [weak self] in self?.open(.workers(id)) }.card(.paper).inset(top: 20))
            }
        }
        if !snapshot.showNoticesFirst, !snapshot.notices.isEmpty {
            result.append(layout.notices(snapshot.notices, places: places).inset(top: 16))
        }
        return result
    }

    /// Shown in the list's place until the first list arrives, as the other
    /// menu pages show their first read. It only shows while nothing is known
    /// yet, so it never pushes rows down.
    private func reading(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        .column([.spinner(PaperPalette.inkSoft, category: category),
                 .text(String(localized: .Permissions.permReading), PaperText.font(.footnote, category: category), PaperPalette.inkSoft,
                       width: width, alignment: .center)],
                gap: 12, centered: true, width: width)
    }

    private func roster(layout: PermissionsLayout) -> [MenuBox] {
        var alfonsos: [Entry] = []
        var projects: [Entry] = []
        var other: [PermissionSection.Holder: Entry] = [:]
        for entry in snapshot.entries {
            switch entry.id {
            case .agent, .agentAndWorkers, .anyAlfonso: alfonsos.append(entry)
            case .project: projects.append(entry)
            default: other[entry.id] = entry
            }
        }
        func links(_ entries: [Entry], agents: Bool) -> [MenuBox] {
            entries.enumerated().map { index, entry in
                let count = "\(entry.count)"
                let detail = agents ? "\(count) \(entry.count == 1 ? "permission" : "permissions")" : entry.projectDetail
                return layout.link(entry.title, detail: detail,
                                    count: agents ? nil : count, creature: entry.creature, divider: index < entries.count - 1) {
                    [weak self] in self?.open(.holder(entry.id))
                }
            }
        }
        func group(_ title: String, _ entries: [Entry], agents: Bool) -> [MenuBox] {
            guard !entries.isEmpty else { return [] }
            return [layout.heading(title).inset(top: 20),
                    .scrollGroup(links(entries, agents: agents), width: layout.width, top: 10, style: .paper)]
        }
        let projectLinks = projects.isEmpty ? [] : [MenuBox.scrollGroup(links(projects, agents: false),
                                                                       width: layout.width, top: 20, style: .paper)]
        return group(String(localized: .Permissions.permHeadingFonsos), alfonsos, agents: true)
            + projectLinks
            + group(String(localized: .Permissions.permHeadingOther), PermissionSection.Holder.otherHolders.compactMap { other[$0] }, agents: false)
    }

    private func searchResults(layout: PermissionsLayout) -> [MenuBox] {
        let query = PermissionSearch(query)
        if snapshot.entries.isEmpty, !snapshot.waiting {
            return [PaperSearchRow.emptyResult(String(localized: .Permissions.permNoMatch(query: snapshot.query)), width: layout.width,
                                               category: layout.category).inset(top: 18)]
        }
        var result: [MenuBox] = []
        for entry in snapshot.entries {
            result.append(layout.resultHeading(entry.title, detail: entry.projectDetail, creature: entry.creature, search: query) { [weak self] in
                self?.open(.holder(entry.id))
            }.inset(top: 20))
            let rows = entry.rows.enumerated().map { index, row in
                layout.grant(row, search: query, divider: index < entry.rows.count - 1, open: { [weak self] in
                    self?.open(row.located.grant.isThroughWorker ? .workers(entry.id) : .holder(entry.id))
                })
            }
            if !rows.isEmpty { result.append(.scrollGroup(rows, width: layout.width, top: 8, style: .paper)) }
        }
        return result
    }

    private func creature(for holder: PermissionSection.Holder) -> UIImage? {
        guard let id = holder.fonsoID else { return nil }
        return model.fleet.agents[id]?.creature
    }

    private func updateBar(section: FleetPermissionSection? = nil) {
        switch route {
        case .holders: setBar(String(localized: .Permissions.permTitle))
        case .holder(let id), .row(let id, _): setBar(section?.title ?? id.listTitle, image: creature(for: id))
        case .workers(let id): setBar(PermissionSourceGroupKind.workersAccess.title, image: creature(for: id))
        }
    }

    private func open(_ route: PermissionsRoute) {
        view.endEditing(true)
        navigator?.open(.permissions(route))
    }

    /// Leads to a row, on this page or on that of its holder.
    private func show(_ row: LocatedPermissionGrant) {
        guard grantTops[row.id] == nil else {
            rowToShow = row.id
            return showRow(animated: true)
        }
        let holder = PermissionsViewModel.holder(of: row.grant, computerID: row.computerID)
        navigator?.open(.permissions(.row(holder, row.id)))
    }

    private func showRow(animated: Bool) {
        guard let key = rowToShow, let top = grantTops[key], scroll.bounds.height > 0 else { return }
        rowToShow = nil
        let lowest = max(0, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, top - topPadding), lowest)), animated: animated)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func sign(_ action: PreparedRecords.Action, _ rows: [LocatedPermissionGrant], among waiting: [LocatedPermissionGrant] = []) {
        guard presentedViewController == nil, let signing = model.signing(action, rows, among: waiting) else { return }
        PermissionSigningSheet(signing, names: { [model] in model.computerDisplayNames }).present(from: self)
    }

    private func present(_ row: LocatedPermissionGrant) -> PermissionRowPresentation {
        model.rowPresentation(row, now: now)
    }

    private func confirmRevoke(_ row: LocatedPermissionGrant, animated: Bool = true) {
        guard presentedViewController == nil, model.canRevoke(row), !model.isRevoking(row) else { return }
        if let question = model.revokeQuestion(for: row) {
            let sheet = PermissionRevokeSheet(question) { [model] choice in Task { await model.revoke(choice) } }
            return sheet.present(from: self, animated: animated)
        }
        var message = model.revokeConfirmationMessage(for: row)
        if row.grant.isPlexusRule {
            let grant = row.grant
            let context = grant.scopeLabel.isEmpty || grant.scopeLabel == grant.subjectLabel
                ? grant.subjectLabel : "\(grant.subjectLabel)\n\(grant.scopeLabel)"
            message = "\(context)\n\n\(message)"
        }
        let prompt = PaperConfirmationContent.Prompt(title: model.revokeConfirmationTitle(for: row),
            message: message, confirmTitle: model.revokeConfirmButtonTitle(for: row))
        let confirmation = PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [model] in
            Task { await model.revoke(row) }
        }
        confirmation.present(from: self, animated: animated)
    }
}
