import Observation
import UIKit

@MainActor
final class AgentDetailsPageController: UIViewController, HomeDetailsPage, UICollectionViewDelegateFlowLayout {
    static let creaturePointSize: CGFloat = 72

    let source: AgentPageSource
    let preferences: AgentHistoryPreferences
    private let openAsk: (String) -> Void
    private let openClosedAsk: (String, String?) -> Void
    private let openConsent: (String) -> Void
    private let openTranscript: (AgentWorkEntry) -> (() -> Void)?
    private let loadSessionDetails: (AgentWorkEntry) -> WorkSessionDetailsLoader?
    private let openBoardNote: ((BoardNoteZoomSource) -> Void)?
    private let now: () -> Date
    private let preparer = AgentDetailsRowPreparer()
    private let layout = AgentDetailsLayout()
    lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let wash = CAGradientLayer()
    private let fade = CAGradientLayer()
    private let creatureViews = PageCreatureViews()
    private var data: UICollectionViewDiffableDataSource<Int, AgentDetailsRow.ID>!
    private var input: AgentDetailsInput?
    private var pending: Task<Void, Never>?
    private var rows: [AgentDetailsRow.ID: AgentDetailsRow] = [:]
    private var ids: [AgentDetailsRow.ID] = []
    private var drawnTint: CreatureTint?
    private var drawnScope: ObjectIdentifier?
    private var clockDate: Date
    private var observationArmed = false
    private var appeared = false
    private var sceneIsActive = false
    private var clock: Task<Void, Never>?
    private var shellClock: Task<Void, Never>?
    private var offerCheck: Task<Void, Never>?
    private var shellFollow: Task<Void, Never>?
    private var followingFilter: ShellsFilter?
    private var workFilterRead: Task<Void, Never>?
    private var routedFilter: String?
    private var lastWidth: CGFloat = 0
    private var restoringAnchor = false

    private(set) var snapshotsApplied = 0
    private(set) var cellsConfigured = 0
    private(set) var preparations = 0
    private(set) var measurements = 0
    var preparationSettled: Bool { pending == nil }
    /// The move the newest preparation drew. A change to the move reaches the
    /// page on a later main-actor turn, so until this matches, the page can
    /// still be settled on the move before it.
    var rowIDs: [AgentDetailsRow.ID] { ids }
    func preparedRow(_ id: AgentDetailsRow.ID) -> AgentDetailsRow? { rows[id] }

    var isInView = false {
        didSet {
            guard isInView != oldValue else { return }
            updateActivity()
            if isInView { refresh() }
        }
    }

    init(source: AgentPageSource, preferences: AgentHistoryPreferences = .shared,
         openAsk: @escaping (String) -> Void = { _ in }, openConsent: @escaping (String) -> Void = { _ in },
         openTranscript: @escaping (AgentWorkEntry) -> (() -> Void)? = { _ in nil },
         loadSessionDetails: @escaping (AgentWorkEntry) -> WorkSessionDetailsLoader? = { _ in nil },
         openBoardNote: ((BoardNoteZoomSource) -> Void)? = nil, now: @escaping () -> Date = Date.init,
         openClosedAsk: ((String, String?) -> Void)? = nil) {
        self.source = source
        self.preferences = preferences
        self.openAsk = openAsk
        self.openClosedAsk = openClosedAsk ?? { id, _ in openAsk(id) }
        self.openConsent = openConsent
        self.openTranscript = openTranscript
        self.loadSessionDetails = loadSessionDetails
        self.openBoardNote = openBoardNote
        self.now = now
        self.clockDate = now()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.layer.addSublayer(wash)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = false
        // Like Board, start the dock effect with the rows it will soften.
        collectionView.bottomEdgeEffect.isHidden = true
        collectionView.delegate = self
        view.addSubview(collectionView)
        view.layer.addSublayer(fade)
        let cell = UICollectionView.CellRegistration<AgentDetailsCell, AgentDetailsRow.ID> { [weak self] cell, _, id in
            guard let self, let row = self.rows[id] else { return }
            self.cellsConfigured += 1
            cell.configure(row, tint: self.source.tint, scope: self.source.linkScope,
                           now: self.clockDate, openNote: { [weak self] in self?.openNote($0) },
                           perform: { [weak self] in self?.perform($0) })
            if id == .header, let anchor = cell.creatureAnchor {
                self.creatureViews.bind(anchor, image: self.source.detailsCreature)
            }
        }
        data = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, index, id in
            collection.dequeueConfiguredReusableCell(using: cell, for: index, item: id)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (self: AgentDetailsPageController, _) in
            self.updateGround()
            self.refresh()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(willDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.setFrameKeepingBounce(view.bounds)
        wash.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: AgentPageGround.washHeight)
        let depth = max(0, view.safeAreaInsets.bottom / 2 - AlfonsoDockView.glassHalfHeight)
        fade.frame = CGRect(x: 0, y: view.bounds.height - depth, width: view.bounds.width, height: depth)
        updateGround()
        updatePinnedBacking()
        if rowWidth != lastWidth {
            lastWidth = rowWidth
            refresh()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        sceneIsActive = view.window?.windowScene?.activationState == .foregroundActive
        updateActivity()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sceneIsActive = view.window?.windowScene?.activationState == .foregroundActive
        updateActivity()
        openPendingShell()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appeared = false
        updateActivity()
    }

    @objc private func didActivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        sceneIsActive = true
        ManagementReadPriority.withBackground { updateActivity() }
    }

    @objc private func willDeactivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        sceneIsActive = false
        updateActivity()
    }

    private var reads: Bool { isInView && appeared && sceneIsActive }

    private func updateActivity() {
        source.details.setSceneActive(sceneIsActive)
        source.details.setInView(reads)
        updateTabReads()
        if reads, clock == nil {
            minuteTick(at: now())
            clock = Task { [weak self] in
                while !Task.isCancelled {
                    let delay = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, let self else { return }
                    self.minuteTick(at: self.now())
                }
            }
        } else if !reads {
            clock?.cancel()
            clock = nil
        }
    }

    private func updateTabReads() {
        let history = source.details
        let shells = source.shells
        let shown = AgentHistoryTab.shown(shellsOffered: shells.offer == .offered)
        let tab = AgentHistoryTab.drawn(chosen: preferences.tab, shown: shown)
        if reads, shells.offer == .unknown {
            if offerCheck == nil {
                offerCheck = Task { [weak self] in
                    await shells.checkOffered()
                    if !Task.isCancelled { self?.offerCheck = nil }
                }
            }
        } else {
            offerCheck?.cancel()
            offerCheck = nil
        }
        // While this page is built but hidden beside the board, it may prepare
        // rows, but must not start a history read or a shell watch.
        let filter = reads && history.phase == .read && tab == .shells ? shells.filter : nil
        if filter != followingFilter {
            followingFilter = filter
            shellFollow?.cancel()
            shellClock?.cancel()
            shellFollow = nil
            shellClock = nil
            if let filter {
                shellFollow = Task {
                    if filter == .withWorkers && history.phase == .unread { await history.refresh() }
                    guard !Task.isCancelled else { return }
                    await shells.follow()
                }
                shellClock = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, let self else { return }
                        self.updateVisibleClocks(at: self.now(), shellsOnly: true)
                    }
                }
            }
        }
        let kinds = AgentHistoryPresentation.chipKinds(counts: history.workCounts)
        let workFilter = kinds.contains(preferences.workFilter) ? preferences.workFilter : AgentHistoryPreferences.allKinds
        let desired = reads && history.phase == .read && tab == .work ? workFilter : nil
        if desired != routedFilter {
            routedFilter = desired
            workFilterRead?.cancel()
            workFilterRead = desired.map { choice in
                Task {
                    guard !Task.isCancelled else { return }
                    await history.setWorkKinds(choice == AgentHistoryPreferences.allKinds ? nil : [choice])
                }
            }
        }
    }

    private var rowWidth: CGFloat { collectionView.bounds.width - AgentDetailsLayout.horizontalInset * 2 }

    private func updateGround() {
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection)
        let tint = source.tint.washColor.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.colors = [tint.cgColor, paper.cgColor]
        fade.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        CATransaction.commit()
    }

    func releasePageCreature() {
        creatureViews.show(source.creature)
    }

    func refresh() {
        guard isViewLoaded, rowWidth > 1 else { return }
        let next: AgentDetailsInput
        let creature: UIImage?
        if observationArmed {
            next = readInput()
            creature = source.detailsCreature
        } else {
            observationArmed = true
            (next, creature) = withObservationTracking { (readInput(), source.detailsCreature) } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.observationArmed = false
                    guard self.parent != nil || self.viewIfLoaded?.window != nil else { return }
                    self.updateTabReads()
                    self.refresh()
                    self.openPendingShell()
                }
            }
        }
        creatureViews.show(creature)
        guard input != next else { return }
        input = next
        let preparer = preparer
        let clock = now()
        clockDate = clock
        pending?.cancel()
        preparations += 1
        pending = Task { [weak self] in
            let result = await preparer.prepare(next, now: clock)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.measurements += result.measurements
            self.apply(result.rows)
        }
    }

    private func readInput() -> AgentDetailsInput {
        let history = source.details
        let shells = source.shells
        let shellOffer = shells.offer
        _ = shells.pendingTaskID
        let tabs = AgentHistoryTab.shown(shellsOffered: shellOffer == .offered)
        let selected = AgentHistoryTab.drawn(chosen: preferences.tab, shown: tabs)
        let choice = preferences.workFilter
        let open = source.needsYou ?? []
        // What waits to start counts as work, too, although it isn't running.
        let running = AgentHistoryPresentation.runningTotal(counts: history.runningCounts, loaded: history.work)
        let counts = AgentHistoryPresentation.counts(current: running + history.waiting.count, open: open.count)
        let content: AgentDetailsInput.Content
        switch (history.phase, selected) {
        case (.unavailable, _): content = .unavailable
        case (.unread, _): content = .unread
        case (.read, .work):
            let kinds = AgentHistoryPresentation.chipKinds(counts: history.workCounts)
            let filter = kinds.contains(choice) ? choice : AgentHistoryPreferences.allKinds
            let running = history.running ?? history.work.filter(AgentHistoryPresentation.isRunning)
            let paused = history.paused ?? history.work.filter { $0.status == "paused" }
            let ancestors = history.parents.filter { AgentHistoryPresentation.isRunning($0) || $0.status == "paused" }
            content = .work(.init(entries: history.work, running: history.running, paused: history.paused, waiting: history.waiting, parents: history.parents,
                                  kinds: kinds, filter: filter, counts: AgentHistoryPresentation.current(history.runningCounts, waiting: history.waiting), pausedCounts: history.pausedCounts,
                                  switching: history.switchingWorkKinds, more: history.workCursor != nil,
                                  loading: history.loadingMoreWork, transcripts: availableTranscripts(in: running + paused + ancestors)))
        case (.read, .asks):
            content = .asks(.init(open: open, closed: history.closedAsks, more: history.asksCursor != nil, loading: history.loadingMoreAsks))
        case (.read, .timeline):
            content = .timeline(.init(entries: history.timeline, more: history.timelineCursor != nil, loading: history.loadingMoreTimeline))
        case (.read, .shells):
            let work = (history.running ?? []) + history.work
            let entries = shells.rows
            let workers = entries.compactMap { $0.holder.kind == "worker" ? ShellsWording.work(for: $0, in: work) : nil }
            content = .shells(.init(filter: shells.filter, entries: entries, hasList: shells.state.hasList,
                                    failed: shells.lastReadFailed, work: work, transcripts: availableTranscripts(in: workers)))
        }
        return AgentDetailsInput(agent: source.row, tint: source.tint, reach: source.reach,
                                 holder: source.holderName, computer: source.computerName, scopeComputer: source.linkScope.computerName,
                                 linkScopeID: ObjectIdentifier(source.linkScope), mentions: MentionDisplay.current,
                                 tabs: tabs, selected: selected, counts: counts, failed: history.lastReadFailed, content: content,
                                 width: rowWidth, textSize: traitCollection.preferredContentSizeCategory.rawValue,
                                   displayScale: max(1, traitCollection.displayScale))
    }

    private func availableTranscripts(in entries: [AgentWorkEntry]) -> Set<AgentWorkKey> {
        Set(entries.compactMap { openTranscript($0) == nil ? nil : $0.key })
    }
}

// MARK: - Diffing, position and time

extension AgentDetailsPageController {
    private func apply(_ result: [AgentDetailsRow]) {
        let scope = ObjectIdentifier(source.linkScope)
        let recolor = drawnTint != source.tint || drawnScope != scope
        var next: [AgentDetailsRow.ID] = []
        var incoming: [AgentDetailsRow.ID: AgentDetailsRow] = [:]
        for row in result where incoming[row.id] == nil {
            next.append(row.id)
            incoming[row.id] = row
        }
        let changed = ids.filter { id in incoming[id].map { recolor || $0 != rows[id] } ?? false }
        guard next != ids || !changed.isEmpty else { return }
        let geometryChanged = next != ids || changed.contains { id in
            guard let old = rows[id], let new = incoming[id] else { return true }
            return old.width != new.width || old.before + old.bodyHeight + old.after != new.before + new.bodyHeight + new.after
        }
        let anchor = geometryChanged ? scrollAnchor(in: incoming) : nil
        var snapshot = NSDiffableDataSourceSnapshot<Int, AgentDetailsRow.ID>()
        snapshot.appendSections([0])
        snapshot.appendItems(next)
        snapshot.reconfigureItems(changed)
        ids = next
        rows = incoming
        drawnScope = scope
        drawnTint = source.tint
        let nextTabs = next.firstIndex(of: .tabs).map { IndexPath(item: $0, section: 0) }
        // A batch can ask for attributes from its old rows before committing the new ones.
        // Don't pin the tabs at their new index until the layout has those rows.
        if nextTabs != layout.tabsIndexPath { layout.tabsIndexPath = nil }
        snapshotsApplied += 1
        let revision = snapshotsApplied
        if recolor { updateGround() }
        if geometryChanged { layout.invalidateLayout() }
        data.apply(snapshot, animatingDifferences: false) { [weak self] in
            guard let self, self.snapshotsApplied == revision else { return }
            if self.layout.tabsIndexPath != nextTabs {
                self.layout.tabsIndexPath = nextTabs
                self.layout.invalidateLayout()
            }
            if geometryChanged { self.collectionView.layoutIfNeeded() }
            self.updatePinnedBacking()
        }
        collectionView.bottomEdgeEffect.isHidden = next.isEmpty
        if let (id, distance) = anchor, let index = data.indexPath(for: id) {
            restoringAnchor = true
            collectionView.layoutIfNeeded()
            if let y = collectionView.layoutAttributesForItem(at: index)?.frame.minY {
                let lower = -collectionView.adjustedContentInset.top
                let upper = max(lower, collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom)
                collectionView.contentOffset.y = min(max(y - distance, lower), upper)
            }
            restoringAnchor = false
        }
        updatePinnedBacking()
        // The shell locates the creature's frame when it lays out the pager.
        if geometryChanged { parent?.view.setNeedsLayout() }
    }

    private func scrollAnchor(in incoming: [AgentDetailsRow.ID: AgentDetailsRow]) -> (AgentDetailsRow.ID, CGFloat)? {
        let offset = collectionView.contentOffset.y
        let cutoff = collectionView.adjustedContentInset.top + offset
        // At the top UIKit already keeps the reader at the start; forcing a
        // layout here makes a tab switch draw its first cells inside the diff.
        guard cutoff > 0.5 else { return nil }
        let pinnedBottom = layout.pinnedBottom ?? cutoff
        return collectionView.indexPathsForVisibleItems.sorted().lazy.compactMap { index in
            guard let id = self.data.itemIdentifier(for: index), id != .tabs, incoming[id] != nil,
                  let frame = self.collectionView.layoutAttributesForItem(at: index)?.frame,
                  frame.maxY > pinnedBottom else { return nil }
            return (id, frame.minY - offset)
        }.first
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        guard let id = data?.itemIdentifier(for: indexPath), let row = rows[id] else {
            return CGSize(width: max(1, rowWidth), height: 1)
        }
        return CGSize(width: min(row.width, rowWidth), height: AgentDetailsRow.height(for: row, width: row.width))
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !restoringAnchor { updatePinnedBacking() }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if data?.itemIdentifier(for: indexPath) == .tabs { updatePinnedBacking(cell as? AgentDetailsCell) }
    }

    private func updatePinnedBacking(_ held: AgentDetailsCell? = nil) {
        guard let index = layout.tabsIndexPath,
              let top = layout.originalTabFrame?.minY,
              let cell = held ?? collectionView.cellForItem(at: index) as? AgentDetailsCell else { return }
        let pageTop = collectionView.contentOffset.y
        let edge = pageTop + collectionView.adjustedContentInset.top
        let height = max(top, edge) - pageTop + cell.bounds.height
        cell.setBacking(tint: source.tint, topDepth: height - cell.bounds.height,
                        width: collectionView.bounds.width, alpha: AgentDetailsPinnedBacking.shown(headerTop: top - edge))
    }

    func minuteTick(at now: Date) {
        clockDate = now
        updateVisibleClocks(at: now)
    }

    private func updateVisibleClocks(at now: Date, shellsOnly: Bool = false) {
        guard isViewLoaded else { return }
        for cell in collectionView.visibleCells {
            guard let cell = cell as? AgentDetailsCell, let id = cell.rowID, let row = rows[id] else { continue }
            if shellsOnly {
                guard case .shell = id else { continue }
            }
            cell.updateClock(row, now: now)
        }
    }
}

// MARK: - Navigation and modals

extension AgentDetailsPageController {
    func openNote(_ item: AgentPagePresentation.NeedsYouItem) {
        if let openBoardNote, let origin = BoardNoteZoomSource(item: item, visibleView: { [weak self, id = item.id] in
            guard let self, source.needsYou?.contains(where: { $0.id == id }) == true,
                  let index = data?.indexPath(for: AgentDetailsRow.ID.note(id)) else { return nil }
            return BoardNoteZoomSource.contentView(in: collectionView, at: index)
        }) {
            openBoardNote(origin)
            return
        }
        switch item.source {
        case .ask(let id): openAsk(id)
        case .consent(let id): openConsent(id)
        case .unreadable: break
        }
    }

    func perform(_ action: AgentDetailsRow.Action) {
        let history = source.details
        switch action {
        case .tab(let tab):
            if preferences.tab != tab { Haptics.play(.selection); preferences.tab = tab }
        case .workFilter(let filter): preferences.workFilter = filter
        case .shellFilter(let filter): source.shells.filter = filter
        case .older(let tab):
            switch tab {
            case .work: Task { await history.loadMoreWork() }
            case .asks: Task { await history.loadMoreAsks() }
            case .timeline: Task { await history.loadMoreTimeline() }
            case .shells: break
            }
        case .work(let entry): presentWork(entry)
        case .transcript(let entry): openTranscript(entry)?()
        case .ask(let id): openClosedAsk(id, history.computerID)
        case .shell(let shell, let who): presentShell(shell, who: who)
        case .detailsTab, .configurationTab, .openHarnessMove, .stopHarnessMove, .retryHarnessMove: break
        }
        updateTabReads()
        refresh()
    }

    private func presentWork(_ entry: AgentWorkEntry) {
        guard presentedViewController == nil, view.window != nil else { return }
        let work = AgentWorkCard(entryID: entry.id, entryKind: entry.kind, model: source.details, tint: source.tint,
                                 loadSessionDetails: loadSessionDetails, openTranscript: { [weak self] entry in
            self?.openTranscript(entry).map { open in
                { [weak self] in self?.presentedViewController?.dismiss(animated: true, completion: open) }
            }
        }, names: source.workerNames)
        present(work, animated: true)
    }

    private func openPendingShell() {
        guard reads, source.details.phase == .read, preferences.tab == .shells,
              presentedViewController == nil, let shell = source.shells.takePendingTask() else { return }
        let work = (source.details.running ?? []) + source.details.work
        let who: String = switch shell.holder.kind {
        case "agent": source.row.displayName ?? String(localized: .Home.shellByThisFonso)
        case "worker": ShellsWording.work(for: shell, in: work).map {
            "\(AgentHistoryPresentation.kindName($0.kind)) · \(AgentHistoryPresentation.title(of: $0))"
        } ?? String(localized: .Home.shellByWorker)
        default: String(localized: .Home.chatSomeoneElse)
        }
        presentShell(shell, who: who)
    }

    private func presentShell(_ shell: ShellRow, who: String) {
        guard presentedViewController == nil, view.window != nil else { return }
        let model = source.shells
        let computerName = source.linkScope.computerName ?? source.computerName
        let screen = ShellScreenView(row: shell, list: model, output: model.outputModel(for: shell.taskId), tint: source.tint,
                                     who: who, place: ShellsWording.place(shell, computerName: computerName),
                                     fonsoName: source.row.displayName, computerName: computerName)
        screen.modalPresentationStyle = .fullScreen
        present(screen, animated: true)
    }
}
