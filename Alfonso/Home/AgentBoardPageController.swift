import Observation
import SubcChatAskSupport
import UIKit

/// Shares in-flight preparation with the controller that eventually mounts;
/// a nearby agent need not build a view hierarchy to make its first rows ready.
@MainActor
final class AgentBoardPreparation {
    private let preparer = AgentBoardRowPreparer()
    private var input: AgentBoardInput?
    private var minute: Double?
    private var task: Task<AgentBoardRowPreparer.Result, Never>?
    private(set) var ready: AgentBoardRowPreparer.Result?

    func prepare(_ input: AgentBoardInput, now: Date) -> Task<AgentBoardRowPreparer.Result, Never> {
        // Subtracting fractional Unix seconds from a Date can round two
        // instants in the same minute to slightly different cache keys.
        let minute = floor(now.timeIntervalSince1970 / 60)
        if self.input == input, self.minute == minute, let task { return task }
        task?.cancel()
        self.input = input
        self.minute = minute
        ready = nil
        let preparer = preparer
        let task = Task { await preparer.prepare(input, now: now) }
        self.task = task
        Task { [weak self] in
            let result = await task.value
            guard !task.isCancelled, let self, self.input == input, self.minute == minute else { return }
            self.ready = result
        }
        return task
    }
}

extension AgentPageSource {
    func boardInput(width: CGFloat, category: UIContentSizeCategory, defaults: UserDefaults,
                    later: Bool = false, finished: Set<String> = [], openItems: Set<AgentBoardRow.ID> = [], allNotes: Bool = false,
                    artifactProblem: String? = nil, agentName: (String) -> String? = { _ in nil }) -> AgentBoardInput {
        let snapshot = board?.board
        // Copy only the names this board needs; the background worker never
        // calls back into the live fleet or the scope that checks its links.
        let items = (snapshot?.laneBlocks ?? []).flatMap { entry -> [BoardLaneItem] in
            guard case let .lane(lane) = entry else { return [] }
            return lane.items
        }
        let roots = Dictionary(items.compactMap { item in item.wait?.appRoot.map { (item.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        var peers = Set(items.compactMap { $0.wait?.agentId })
        for root in roots.values {
            if case let .peer(id) = root.target { peers.insert(id) }
        }
        let parked = parkedAsks
        let rootAsks = roots.values.compactMap { root -> String? in
            guard case let .ask(id) = root.target else { return nil }
            return id
        }
        let ownAsks = items.compactMap { $0.wait.flatMap(BoardLanePresentation.askReference) }
        let marks = Dictionary((rootAsks + ownAsks).compactMap { id in parked[id].map { (id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        let names = Dictionary(uniqueKeysWithValues: peers.compactMap { id in agentName(id).map { (id, $0) } })
        return AgentBoardInput(
            agent: row, board: snapshot, hasBoard: board.map { $0.status != .missing } ?? false,
            boardFailed: board?.status.message != nil,
            needsYou: needsYou, tint: tint, holder: holderName,
            computer: linkScope.computerName ?? computerName, linkScopeID: ObjectIdentifier(linkScope),
            reach: reach, lanes: laneOverrides,
            later: later, finished: finished, openItems: openItems, allNotes: allNotes,
            chosenTab: defaults.string(forKey: AgentPageTab.storageKey).flatMap(AgentPageTab.init(rawValue:)) ?? .board,
            artifactPhase: artifacts.phase, newReplies: artifacts.newReplies, recent: artifacts.recent,
            artifactCount: artifacts.phase == .read && !artifacts.rows.isEmpty ? artifacts.count.label : "",
            moreArtifacts: artifacts.hasMore, loadingArtifacts: artifacts.loadingOlder, artifactFailed: artifacts.lastReadFailed,
            artifactProblem: artifactProblem, names: names, mentions: MentionDisplay.current, width: width,
            textSize: category.rawValue, waitRoots: roots, parkedWaitAsks: marks)
    }
}

@MainActor
final class AgentBoardPageController: UIViewController, HomeBoardPage, UICollectionViewDelegateFlowLayout {
    static let creaturePointSize: CGFloat = 96
    static let rowInset: CGFloat = 18

    let source: AgentPageSource
    private let preparation: AgentBoardPreparation
    private let defaults: UserDefaults
    private let openAsk: (String) -> Void
    private let openConsent: (String) -> Void
    private let agentName: (String) -> String?
    private let agentFace: (String) -> UIImage?
    private let openBoardNote: ((BoardNoteZoomSource) -> Void)?
    private let now: () -> Date
    var isInView = false { didSet { if isInView != oldValue { updateActivity() } } }
    private var appeared = false
    private var sceneIsActive = false
    private var clock: Task<Void, Never>?
    private var observationPending = false
    private var pending: Task<Void, Never>?
    private var animatesNextUpdate = false
    private var input: AgentBoardInput?
    private var prepared: [AgentBoardRow] = []
    private var rows: [AgentBoardRow.ID: AgentBoardRow] = [:]
    private var later = false
    private var finished: Set<String> = []
    private var openItems: Set<AgentBoardRow.ID> = []
    private var allNotes = false
    private var artifactProblem: String?
    private var lastWidth: CGFloat = 0
    private var drawnTint: CreatureTint?
    private var drawnScope: ObjectIdentifier?
    private let wash = CAGradientLayer()
    private let fade = CAGradientLayer()
    private let creatureViews = PageCreatureViews()
    private var data: UICollectionViewDiffableDataSource<Int, AgentBoardRow.ID>!
    private(set) var snapshotsApplied = 0
    private(set) var cellsConfigured = 0
    private(set) var measurements = 0
    var rowIDs: [AgentBoardRow.ID] { prepared.map(\.id) }

    let collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 10, left: rowInset, bottom: 40, right: rowInset)
        return UICollectionView(frame: .zero, collectionViewLayout: layout)
    }()

    init(source: AgentPageSource, preparation: AgentBoardPreparation = AgentBoardPreparation(),
         defaults: UserDefaults = AppStores.current.settings, openAsk: @escaping (String) -> Void,
         openConsent: @escaping (String) -> Void, agentName: @escaping (String) -> String? = { _ in nil },
         agentFace: @escaping (String) -> UIImage? = { _ in nil }, openBoardNote: ((BoardNoteZoomSource) -> Void)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.source = source
        self.preparation = preparation
        self.defaults = defaults
        self.openAsk = openAsk
        self.openConsent = openConsent
        self.agentName = agentName
        self.agentFace = agentFace
        self.openBoardNote = openBoardNote
        self.now = now
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.layer.addSublayer(wash)
        collectionView.backgroundColor = .clear
        collectionView.showsVerticalScrollIndicator = false
        collectionView.alwaysBounceVertical = true
        // On first launch, iOS can leave the dock unblurred if the effect
        // starts on an empty list. Enable it with the first snapshot.
        collectionView.bottomEdgeEffect.isHidden = true
        collectionView.delegate = self
        view.addSubview(collectionView)
        view.layer.addSublayer(fade)
        let cell = UICollectionView.CellRegistration<AgentBoardCell, AgentBoardRow.ID> { [weak self] cell, _, id in
            guard let self, let row = self.rows[id] else { return }
            self.cellsConfigured += 1
            cell.configure(row, tint: self.source.tint, scope: self.source.linkScope, face: self.agentFace,
                           openNote: { [weak self] in self?.openNote($0) },
                           perform: { [weak self] action in self?.perform(action) })
            if id == .header, let anchor = cell.creatureAnchor {
                self.creatureViews.bind(anchor, image: self.source.boardCreature)
            }
        }
        data = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, path, id in
            collection.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (self: AgentBoardPageController, _) in
            self.updateGround()
            self.refresh()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(willDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(preferenceChanged), name: UserDefaults.didChangeNotification, object: defaults)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.setFrameKeepingBounce(view.bounds)
        wash.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 420)
        let inset = view.safeAreaInsets.bottom
        let depth = max(0, inset / 2 - AlfonsoDockView.glassHalfHeight)
        fade.frame = CGRect(x: 0, y: view.bounds.height - depth, width: view.bounds.width, height: depth)
        updateGround()
        let width = availableRowWidth
        if width != lastWidth {
            lastWidth = width
            refresh()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        sceneIsActive = view.window?.windowScene?.activationState == .foregroundActive
        updateActivity()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sceneIsActive = view.window?.windowScene?.activationState == .foregroundActive
        updateActivity()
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

    @objc nonisolated private func preferenceChanged() {
        // A defaults write elsewhere in the app can notify from a background thread.
        Task { @MainActor [weak self] in
            guard let self, self.parent != nil || self.viewIfLoaded?.window != nil else { return }
            self.refresh()
        }
    }

    private func updateActivity() {
        let reads = isInView && appeared && sceneIsActive
        source.setPolling(reads)
        if isInView, isViewLoaded { refresh() }
        if reads {
            guard clock == nil else { return }
            minuteTick(at: now())
            clock = Task { [weak self] in
                while !Task.isCancelled {
                    let now = Date()
                    let delay = 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, let self else { return }
                    self.minuteTick(at: Date())
                }
            }
        } else {
            clock?.cancel()
            clock = nil
        }
    }

    private var availableRowWidth: CGFloat { collectionView.bounds.width - 2 * Self.rowInset }

    private func updateGround() {
        let tint = source.tint
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.colors = [tint.washColor.resolvedColor(with: traitCollection).cgColor, paper.cgColor]
        fade.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        CATransaction.commit()
    }

    func releasePageCreature() {
        creatureViews.show(source.creature)
    }

    func refresh() {
        let width = availableRowWidth
        guard isViewLoaded, width > 1 else { return }
        let (next, creature) = withObservationTracking {
            let rows = source.boardInput(width: width, category: traitCollection.preferredContentSizeCategory,
                                         defaults: defaults, later: later, finished: finished, openItems: openItems, allNotes: allNotes,
                                         artifactProblem: artifactProblem, agentName: agentName)
            return (rows, source.boardCreature)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.sourceChanged() }
        }
        creatureViews.show(creature)
        guard input != next else { return }
        input = next
        prepare(next, at: now())
    }

    private func sourceChanged() {
        guard !observationPending, parent != nil || viewIfLoaded?.window != nil else { return }
        observationPending = true
        Task { [weak self] in
            guard let self else { return }
            self.observationPending = false
            self.refresh()
        }
    }

    func minuteTick(at now: Date) {
        guard let input else { return }
        prepare(input, at: now)
    }

    private func prepare(_ input: AgentBoardInput, at now: Date) {
        pending?.cancel()
        let work = preparation.prepare(input, now: now)
        if let ready = preparation.ready {
            apply(ready.rows)
            return
        }
        pending = Task { [weak self] in
            let result = await work.value
            guard !Task.isCancelled, let self else { return }
            self.measurements += result.measurements
            self.apply(result.rows)
        }
    }

    var preparationSettled: Bool { pending == nil }
    func preparedRow(_ id: AgentBoardRow.ID) -> AgentBoardRow? { rows[id] }

    private func apply(_ next: [AgentBoardRow]) {
        pending = nil
        let animated = animatesNextUpdate && viewIfLoaded?.window != nil && !UIAccessibility.isReduceMotionEnabled
        animatesNextUpdate = false
        let tintChanged = drawnTint != source.tint
        let scope = ObjectIdentifier(source.linkScope)
        let scopeChanged = drawnScope != scope
        guard prepared != next || tintChanged || scopeChanged else { return }
        let prior = data.snapshot()
        var snapshot = NSDiffableDataSourceSnapshot<Int, AgentBoardRow.ID>()
        snapshot.appendSections([0])
        let incoming = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<AgentBoardRow.ID>()
        let ids = next.map(\.id).filter { seen.insert($0).inserted }
        snapshot.appendItems(ids)
        snapshot.reconfigureItems(prior.itemIdentifiers.filter { id in
            incoming[id].map { $0 != rows[id] || tintChanged || scopeChanged } ?? false
        })
        let anchor = collectionView.indexPathsForVisibleItems.sorted().lazy.compactMap { [self] index -> (AgentBoardRow.ID, CGFloat)? in
            guard let id = data.itemIdentifier(for: index), incoming[id] != nil,
                  let frame = collectionView.layoutAttributesForItem(at: index)?.frame else { return nil }
            return (id, frame.minY - collectionView.contentOffset.y)
        }.first
        let geometryChanged = prior.itemIdentifiers != ids || next.contains { row in
            guard let old = rows[row.id] else { return true }
            return old.bodyHeight + old.before != row.bodyHeight + row.before || old.width != row.width
        }
        drawnTint = source.tint
        drawnScope = scope
        updateGround()
        prepared = next
        rows = incoming
        snapshotsApplied += 1
        if geometryChanged { collectionView.collectionViewLayout.invalidateLayout() }
        data.apply(snapshot, animatingDifferences: animated)
        collectionView.bottomEdgeEffect.isHidden = ids.isEmpty
        if geometryChanged, let (id, distance) = anchor, let index = data.indexPath(for: id) {
            collectionView.layoutIfNeeded()
            if let y = collectionView.layoutAttributesForItem(at: index)?.frame.minY {
                let lower = -collectionView.adjustedContentInset.top
                let upper = max(lower, collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom)
                collectionView.contentOffset.y = min(max(y - distance, lower), upper)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        guard let id = data.itemIdentifier(for: indexPath), let row = rows[id] else {
            return CGSize(width: max(1, availableRowWidth), height: 1)
        }
        return CGSize(width: min(row.width, availableRowWidth), height: AgentBoardRow.height(for: row, width: row.width))
    }

    func openNote(_ item: AgentPagePresentation.NeedsYouItem) {
        if let openBoardNote, let origin = BoardNoteZoomSource(item: item, visibleView: { [weak self, id = item.id] in
            guard let self, source.needsYou?.contains(where: { $0.id == id }) == true,
                  let index = data?.indexPath(for: AgentBoardRow.ID.note(id)) else { return nil }
            return BoardNoteZoomSource.contentView(in: collectionView, at: index)
        }) {
            openBoardNote(origin)
            refresh()
        } else {
            switch item.source {
            case let .ask(id): perform(.ask(id))
            case let .consent(id): perform(.consent(id))
            case .unreadable: break
            }
        }
    }

    func perform(_ action: AgentBoardRow.Action) {
        switch action {
        case .ask(let id): openAsk(id)
        case .consent(let id): openConsent(id)
        case .lane(let id, let open):
            animatesNextUpdate = true
            source.laneOverrides[id] = open
        case .item(let id, let open):
            animatesNextUpdate = true
            if open { openItems.insert(id) } else { openItems.remove(id) }
        case .later:
            animatesNextUpdate = true
            later.toggle()
        case .finished(let id):
            animatesNextUpdate = true
            if finished.remove(id) == nil { finished.insert(id) }
        case .notes:
            animatesNextUpdate = true
            allNotes.toggle()
        case .tab(let tab):
            if input?.chosenTab != tab {
                animatesNextUpdate = true
                Haptics.play(.selection)
            }
            defaults.set(tab.rawValue, forKey: AgentPageTab.storageKey)
        case .artifact(let artifact): openArtifact(artifact)
        case .olderArtifacts: Task { await source.artifacts.loadOlder() }
        case .endQuiet(let kind): Task { await source.changeQuiet(.end(kind)) }
        }
        refresh()
    }

    private func openArtifact(_ artifact: AgentArtifact) {
        guard let target = AgentPageTab.target(of: artifact) else { return }
        artifactProblem = nil
        let scope = source.linkScope
        Task { [weak self] in
            let opened = await scope.confirmAndOpen(target, from: nil, asPage: artifact.opensAsPage)
            guard let self, !opened else { return }
            self.artifactProblem = self.source.reach == .unconfirmed
                ? String(localized: .Home.artifactNotOpened(title: artifact.title)) + " " + UnconfirmedAppWords.sentence(self.source.holderName)
                : String(localized: .Home.artifactNotOpened(title: artifact.title)) + " " + String(localized: .Home.artifactNotOpenedWhy)
            self.refresh()
        }
    }
}
