import Observation
import SignedKit
import UIKit

@MainActor
final class RoomTranscriptController: UIViewController, UICollectionViewDelegate {
    typealias RowID = RoomRowInput.ID
    private let model: RoomsViewModel
    private let roomId: String
    private let targetPostSeq: UInt64?
    private let clearance: RoomComposerClearance
    private let control: RoomTranscriptControl
    private let openAsk: OpenAskAction
    private let followsRoom: Bool
    private let rowLayout = RoomRowsLayout()
    private(set) lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: rowLayout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var rowKeys: [String: RowID] = [:]
    private var window = RoomRenderWindow()
    private var unfolded: Set<UInt64> = []
    private var unfoldedSends: Set<RowID> = []
    private let sendProblemDelegate = SendProblemPopoverDelegate()
    private var applied: [RowID: PreparedRoomRow] = [:]
    private var rowIDs: [RowID] = []
    private var orderedHeights: [CGFloat] = []
    private var requested: [RoomRowInput] = []
    private var requestedSize: (CGFloat, UIContentSizeCategory)?
    private var requestedHead: UInt64?
    private var appliedHead: UInt64?
    private var restingSpace: CGFloat = 0
    private var laidOutWidth: CGFloat = 0
    private var isUpdating = false
    private var readerScrolling = false
    private var growsWhenIdle = false
    private var followsNewest: Bool
    private var newestOnScreen = false
    private var pendingPost: UInt64?
    private var pendingNewest = false
    private var loadedTarget = false
    private var usedOldestFallback = false
    private var targetPagingBefore: UInt64?
    private var latestNewestRequest = 0
    private var openTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?
    private var preparation: Task<[PreparedRoomRow], Never>?
    private var installation: Task<Void, Never>?
    private var placeholderTask: Task<Void, Never>?
    private var placeholderView: UIView?
    #if DEBUG
    var makeUnavailableViewForTesting: ((UIContentUnavailableConfiguration) -> UIContentUnavailableView)?
    #endif
    private var shownPlaceholder: Placeholder?
    /// By machine ID. Each keeps what its computer answered about the links.
    private var linkScopes: [String: ChatLinkScope] = [:]
    private var isVisible = false
    private var isForeground = false
    private var observationGeneration = 0
    private static let transcriptBottomPadding: CGFloat = 10
    private static let reuseID = "room-row"

    init(model: RoomsViewModel, roomId: String, targetPostSeq: UInt64? = nil, clearance: RoomComposerClearance,
         control: RoomTranscriptControl = RoomTranscriptControl(), openAsk: OpenAskAction = .init(perform: nil),
         followsRoom: Bool = true) {
        self.model = model
        self.roomId = roomId
        self.targetPostSeq = targetPostSeq
        self.clearance = clearance
        self.control = control
        self.openAsk = openAsk
        self.followsRoom = followsRoom
        followsNewest = targetPostSeq == nil
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        openTask?.cancel()
        followTask?.cancel()
        preparation?.cancel()
        installation?.cancel()
        placeholderTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.automaticallyAdjustsScrollIndicatorInsets = false
        collection.alwaysBounceVertical = true
        collection.keyboardDismissMode = .interactive
        collection.isPrefetchingEnabled = false
        collection.delegate = self
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            collection.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        collection.register(RoomTranscriptCell.self, forCellWithReuseIdentifier: Self.reuseID)
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collection) { [weak self] view, path, key in
            let cell = view.dequeueReusableCell(withReuseIdentifier: Self.reuseID, for: path) as? RoomTranscriptCell
            if let self, let id = self.rowKeys[key], let row = self.applied[id] {
                cell?.linkScope = { [weak self] in self?.linkScope(machine: $0) }
                cell?.configure(row, showProblem: { [weak self] id, mark in
                    self?.presentTrouble(id, from: mark)
                }) { [weak self] in self?.perform($0) }
            }
            return cell
        }
        clearance.applyBottom = { [weak self] in self?.applyInset() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.refreshRows()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(sceneChanged(_:)),
            name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneChanged(_:)),
            name: UIScene.willDeactivateNotification, object: nil)
        applyInset()
    }

    private func linkScope(machine: String) -> ChatLinkScope? {
        if let scope = linkScopes[machine] { return scope }
        guard let computer = model.computer(machine: machine) else { return nil }
        let scope = ChatLinkScope(client: computer.client)
        scope.computerName = computer.name
        scope.openDocument = { [weak self, weak scope] document, link in
            guard let self, let scope, presentedViewController == nil else { return }
            ChatDocumentReaderController.open(document, scope: scope, from: link, over: self)
        }
        linkScopes[machine] = scope
        return scope
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        model.prepareRoom(roomId)
        observeModel()
        setForeground(view.window?.windowScene?.activationState == .foregroundActive)
        openTask = Task { [model, roomId] in await model.openRoom(roomId) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setForeground(view.window?.windowScene?.activationState == .foregroundActive)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isVisible = false
        setForeground(false)
        openTask?.cancel()
        openTask = nil
        model.closeRoom(roomId)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let placeholder = placeholderView as? UIContentUnavailableView, placeholder.frame != collection.frame {
            placeholder.frame = collection.frame
        }
        let changedWidth = laidOutWidth != collection.bounds.width
        if changedWidth, collection.bounds.width > 0 { observeModel() }
        if refreshRestingSpace(), !rowIDs.isEmpty {
            let anchor = readerAnchor()
            updateLayout()
            restoreAfterLayout(anchor, animateNewest: false)
        }
        reportPosition()
    }

    @objc private func sceneChanged(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === viewIfLoaded?.window?.windowScene else { return }
        setForeground(notification.name == UIScene.didActivateNotification)
    }

    private func setForeground(_ active: Bool) {
        let foreground = active && isVisible && followsRoom
        guard foreground != isForeground else { return }
        isForeground = foreground
        if foreground {
            followTask = Task { [model, roomId] in await model.followRoom(roomId) }
            markReadIfNewestOnScreen()
        } else {
            followTask?.cancel()
            followTask = nil
        }
    }

    private func observeModel() {
        observationGeneration &+= 1
        let generation = observationGeneration
        withObservationTracking {
            refreshRows()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isVisible, self.observationGeneration == generation else { return }
                self.observeModel()
            }
        }
    }

    func referenceProject(author: EventAuthor?, isPerson: Bool) -> ProjectInformation? {
        rowSource.referenceProject(author: author, isPerson: isPerson)
    }

    private var rowSource: RoomRowSource {
        RoomRowSource(model: model, roomID: roomId, opensAsks: openAsk.perform != nil)
    }

    private func refreshRows() {
        let events = model.events
        showPlaceholder(Self.placeholder(hasPosts: !events.isEmpty || !model.pendingPosts.isEmpty || model.waitingForCreate,
                                         state: model.transcriptState))
        window = window.resolved(for: events)
        resolveRoomTarget(events)
        pageToRoomTarget(events)
        let newestRequest = control.newestRequests
        if newestRequest != latestNewestRequest {
            latestNewestRequest = newestRequest
            followsNewest = true
            pendingPost = nil
            pendingNewest = true
        }
        let width = collection.bounds.width
        let category = traitCollection.preferredContentSizeCategory
        let head = events.last?.seq
        guard width > 0 else { return }
        laidOutWidth = width
        let inputs = rowSource.rows(window: window, unfolded: unfolded, unfoldedSends: unfoldedSends)
        if inputs == requested, requestedSize?.0 == width, requestedSize?.1 == category {
            requestedHead = head
            if preparation == nil {
                appliedHead = head
                finishScrollRequests()
                reportPosition()
            }
            return
        }
        requested = inputs
        requestedSize = (width, category)
        requestedHead = head
        preparation?.cancel()
        installation?.cancel()
        let retained = applied
        let worker = Task.detached(priority: .userInitiated) {
            PreparedRoomRow.prepare(inputs, width: width, category: category, retaining: retained)
        }
        preparation = worker
        installation = Task { [weak self] in
            let rows = await worker.value
            guard !Task.isCancelled, let self else { return }
            self.preparation = nil
            self.install(rows)
        }
    }

    private func install(_ rows: [PreparedRoomRow]) {
        let anchor = readerAnchor()
        let previousHead = appliedHead
        let previous = applied
        let ids = rows.map(\.input.id)
        var foldChanged = false
        let changed = rows.compactMap { row -> RowID? in
            guard let old = previous[row.input.id], old.input != row.input || old.width != row.width
                || old.category != row.category else { return nil }
            if case .post(let before) = old.input.content, case .post(let after) = row.input.content,
               before.unfolded != after.unfolded { foldChanged = true }
            return row.input.id
        }
        // Show more is a reading gesture, not a new message. Keep the start of
        // the passage in place even when the last post was visible before the tap.
        let keepPlace = foldChanged && pendingPost == nil && !pendingNewest
        let fold = keepPlace && !UIAccessibility.isReduceMotionEnabled ? FoldStart(rowsOnScreen) : nil
        #if DEBUG
        for row in rows where row.input.id.isPost {
            let old = previous[row.input.id]
            if old?.input != row.input || old?.width != row.width || old?.category != row.category {
                control.postCardDidBuildForTesting?()
            }
        }
        #endif
        applied = Dictionary(uniqueKeysWithValues: rows.map { ($0.input.id, $0) })
        rowKeys = Dictionary(uniqueKeysWithValues: ids.map { ($0.key, $0) })
        orderedHeights = rows.map(\.drawing.height)
        rowIDs = ids
        appliedHead = requestedHead

        isUpdating = true
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids.map(\.key))
        snapshot.reconfigureItems(changed.map(\.key))
        updateLayout()
        dataSource.apply(snapshot, animatingDifferences: false)
        // Publish the collection's new scroll range before an animated
        // offset can be clamped against the previous snapshot's content size.
        collection.layoutIfNeeded()
        let confirmed = rows.contains { row in
            guard case .post(let post) = row.input.content, post.pending == nil,
                  case .post(let old)? = previous[row.input.id]?.input.content else { return false }
            return old.pending != nil
        }
        let glide = !confirmed && previousHead != appliedHead
            && Self.glidesToNewest(previousNewest: previousHead ?? 0, events: model.events)
        restoreAfterLayout(anchor, animateNewest: glide, animateTarget: !previous.isEmpty, keepPlace: keepPlace)
        isUpdating = false
        collection.layoutIfNeeded()
        for cell in collection.visibleCells { (cell as? RoomTranscriptCell)?.willDisplay() }
        if let fold { move(from: fold) }
        reportPosition()
        if keepPlace, !readerInMotion { finishReaderScroll() }
    }

    /// Where every row stood on the screen before a post opened or closed, and pictures of those that could be seen.
    private struct FoldStart {
        let tops: [RowID: CGFloat]
        let pictures: [RowID: UIView]

        init(_ rows: (tops: [RowID: CGFloat], pictures: [RowID: UIView])) { (tops, pictures) = rows }
    }

    private var rowsOnScreen: (tops: [RowID: CGFloat], pictures: [RowID: UIView]) {
        let offset = collection.contentOffset.y
        var tops: [RowID: CGFloat] = [:]
        for id in rowIDs { tops[id] = frame(of: id).map { $0.minY - offset } }
        let pictures = collection.indexPathsForVisibleItems.compactMap { path -> (RowID, UIView)? in
            guard rowIDs.indices.contains(path.item),
                  let picture = collection.cellForItem(at: path)?.snapshotView(afterScreenUpdates: false) else { return nil }
            return (rowIDs[path.item], picture)
        }
        return (tops, Dictionary(pictures, uniquingKeysWith: { first, _ in first }))
    }

    /// The rows go from where they stood to where they stand now. One that an opened post pushed off the screen has no cell any more,
    /// so its picture goes down in its place.
    private func move(from start: FoldStart) {
        let offset = collection.contentOffset.y
        var drawn: Set<RowID> = []
        var leaving: [UIView] = []
        RoomFoldMotion.run {
            for path in collection.indexPathsForVisibleItems {
                guard rowIDs.indices.contains(path.item), let cell = collection.cellForItem(at: path) else { continue }
                drawn.insert(rowIDs[path.item])
                guard let top = start.tops[rowIDs[path.item]] else { continue }
                RoomFoldMotion.move(cell, from: top - (cell.frame.minY - offset))
            }
            for (id, picture) in start.pictures where !drawn.contains(id) {
                guard let top = start.tops[id], let place = frame(of: id) else { continue }
                picture.frame = place
                picture.isUserInteractionEnabled = false
                picture.accessibilityElementsHidden = true
                collection.addSubview(picture)
                leaving.append(picture)
                RoomFoldMotion.move(picture, from: top - (place.minY - offset))
            }
        } after: {
            for picture in leaving { picture.removeFromSuperview() }
        }
    }

    private func updateLayout() {
        rowLayout.install(orderedHeights, width: collection.bounds.width, restingSpace: restingSpace,
            bottomPadding: rowIDs.isEmpty ? 0 : Self.transcriptBottomPadding)
    }

    /// Short rooms fill the height above the resting bar. The moving bottom
    /// inset never changes the amount of space before their first row.
    @discardableResult private func refreshRestingSpace() -> Bool {
        let space = max(0, collection.bounds.height - clearance.resting)
        guard space != restingSpace else { return false }
        restingSpace = space
        return true
    }

    private func applyInset() {
        let inset = max(clearance.resting, clearance.bottom)
        let changesRestingSpace = refreshRestingSpace()
        guard collection.contentInset.bottom != inset || changesRestingSpace else { return }
        let anchor = changesRestingSpace ? readerAnchor() : nil
        isUpdating = true
        if changesRestingSpace, !rowIDs.isEmpty { updateLayout() }
        if collection.contentInset.bottom != inset {
            collection.contentInset.bottom = inset
            collection.verticalScrollIndicatorInsets.bottom = inset
        }
        if changesRestingSpace { restoreAfterLayout(anchor, animateNewest: false) }
        else if followsNewest, !readerInMotion { setOffset(bottomOffset) }
        isUpdating = false
        reportPosition()
    }

    private var readerInMotion: Bool {
        readerScrolling || collection.isTracking || collection.isDragging || collection.isDecelerating
    }

    private var topOffset: CGFloat { -collection.adjustedContentInset.top }

    private var bottomOffset: CGFloat {
        max(topOffset, rowLayout.collectionViewContentSize.height + collection.adjustedContentInset.bottom - collection.bounds.height)
    }

    private func setOffset(_ offset: CGFloat, animated: Bool = false) {
        let y = max(topOffset, min(offset, bottomOffset))
        if collection.contentOffset.y != y {
            collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: y), animated: animated)
        }
    }

    private var visibleRect: CGRect {
        let frame = collection.bounds.inset(by: collection.adjustedContentInset)
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height))
    }

    private struct ReaderAnchor {
        var row: RowID
        var distance: CGFloat
    }

    private func readerAnchor() -> ReaderAnchor? {
        let visible = visibleRect
        let frames = rowLayout.layoutAttributesForElements(in: visible) ?? []
        let candidates = frames.filter { rowIDs.indices.contains($0.indexPath.item) }
        let frame = candidates.first { rowIDs[$0.indexPath.item].isPost } ?? candidates.first
        guard let frame else { return nil }
        return ReaderAnchor(row: rowIDs[frame.indexPath.item], distance: frame.frame.minY - visible.minY)
    }

    private func frame(of id: RowID) -> CGRect? {
        guard let item = rowIDs.firstIndex(of: id) else { return nil }
        return rowLayout.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame
    }

    private func restoreAfterLayout(_ anchor: ReaderAnchor?, animateNewest: Bool, animateTarget: Bool = true,
                                    keepPlace: Bool = false) {
        if finishScrollRequests(animateTarget: animateTarget) { return }
        if !keepPlace, followsNewest, !readerInMotion, newestOnScreen || anchor == nil {
            setOffset(bottomOffset, animated: animateNewest)
        } else if let anchor, let frame = frame(of: anchor.row) {
            setOffset(frame.minY - anchor.distance - collection.adjustedContentInset.top)
        }
    }

    @discardableResult private func finishScrollRequests(animateTarget: Bool = true) -> Bool {
        if let target = pendingPost, let event = model.events.first(where: { $0.seq == target }),
           let frame = frame(of: RoomRowSource.postID(event, mine: model.isSelf(event.author))) {
            pendingPost = nil
            setOffset(frame.midY - visibleRect.height / 2 - collection.adjustedContentInset.top, animated: animateTarget)
            return true
        }
        if pendingNewest, !readerInMotion, !rowIDs.isEmpty {
            pendingNewest = false
            setOffset(bottomOffset, animated: true)
            return true
        }
        return false
    }

    private func reportPosition() {
        guard !isUpdating, !rowIDs.isEmpty else { return }
        let visible = visibleRect
        let endOfPosts = rowLayout.collectionViewContentSize.height - Self.transcriptBottomPadding
        let onScreen = visible.maxY >= endOfPosts - 0.5
        if onScreen != newestOnScreen || control.awayFromNewest == onScreen {
            newestOnScreen = onScreen
            control.awayFromNewest = !onScreen
        }
        markReadIfNewestOnScreen()
        guard preparation == nil, pendingPost == nil, let marker = frame(of: .olderMarker),
              marker.midY >= visible.minY, marker.midY <= visible.maxY else { return }
        if readerInMotion {
            growsWhenIdle = true
        } else {
            drawOlderPosts()
        }
    }

    private func drawOlderPosts() {
        let grown = window.resolved(for: model.events).grown(in: model.events)
        guard window != grown else { return }
        window = grown
        refreshRows()
    }

    private func markReadIfNewestOnScreen() {
        guard newestOnScreen, isForeground, let newest = appliedHead, newest == model.events.last?.seq else { return }
        model.didShowNewestPost(roomId: roomId, seq: newest, isForeground: true)
    }

    private func resolveRoomTarget(_ events: [RoomEvent]) {
        guard let target = targetPostSeq, !loadedTarget, !events.isEmpty else { return }
        if events.contains(where: { $0.seq == target && $0.beat == .post }) {
            loadedTarget = true
            pendingPost = target
            window = window.including(target, in: events)
        } else if model.reachedStart, !usedOldestFallback, let oldest = events.first(where: { $0.beat == .post })?.seq {
            usedOldestFallback = true
            pendingPost = oldest
            window = window.including(oldest, in: events)
        }
    }

    private func pageToRoomTarget(_ events: [RoomEvent]) {
        guard let target = targetPostSeq, !loadedTarget, let first = events.first?.seq, target < first,
            !model.reachedStart, !model.isLoadingEarlier, targetPagingBefore != first else { return }
        targetPagingBefore = first
        Task { [model] in await model.loadEarlier() }
    }

    private func perform(_ action: RoomRowDrawing.Action) {
        switch action {
        case .earlier:
            Task { [model] in await model.loadEarlier() }
        case .quote(let seq):
            window = window.including(seq, in: model.events)
            pendingPost = seq
            pendingNewest = false
            refreshRows()
        case .fold(let seq):
            if !unfolded.insert(seq).inserted { unfolded.remove(seq) }
            refreshRows()
        case .foldPending(let id):
            if !unfoldedSends.insert(id).inserted { unfoldedSends.remove(id) }
            refreshRows()
        case .ask(let id):
            openAsk(id)
        case .report(let seq):
            guard case .post(let post)? = applied[.post(seq)]?.input.content else { return }
            WordsReportSheet.present(post.body, from: self)
        case .agree(let seq):
            Task { [model, roomId] in
                guard model.activeRoomId == roomId, model.showsAgreeSignal,
                      model.signalAvailability.isPermitted else { return }
                await model.signal("ACK_AGREE", seq: seq)
            }
        }
    }

    private func presentTrouble(_ id: String, from mark: UIView) {
        let presenter = parent ?? self
        guard presenter.presentedViewController == nil, model.activeRoomId == roomId,
              let row = model.pendingPosts.first(where: { $0.id == id }), let trouble = row.trouble else { return }
        let first = trouble.buttons.first { $0.command != .delete }?.command
        let actions = trouble.buttons.map { button in
            SendProblemCard.Action(id: button.title, title: button.title, role: button.command == .delete ? .destructive : nil,
                                   isProminent: button.command == first) { [weak self, weak presenter] in
                presenter?.dismiss(animated: true) { [weak self] in
                    guard let self, model.activeRoomId == roomId else { return }
                    Task { [model] in await model.carryOut(button.command, on: row) }
                }
            }
        }
        presenter.view.endEditing(true)
        SendProblemCard(trouble: trouble, actions: actions).present(from: presenter, at: mark, delegate: sendProblemDelegate)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard !isUpdating else { return }
        (cell as? RoomTranscriptCell)?.willDisplay()
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? RoomTranscriptCell)?.didEndDisplaying()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { reportPosition() }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { readerScrolling = true }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { finishReaderScroll() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishReaderScroll() }

    private func finishReaderScroll() {
        readerScrolling = false
        followsNewest = newestOnScreen
        finishScrollRequests()
        if growsWhenIdle {
            growsWhenIdle = false
            drawOlderPosts()
        }
    }

    enum Placeholder: Equatable { case posts, reading, empty, unreadable }

    static func placeholder(hasPosts: Bool, state: RoomsViewModel.TranscriptState) -> Placeholder {
        guard !hasPosts else { return .posts }
        switch state {
        case .notRead: return .reading
        case .read: return .empty
        case .failed: return .unreadable
        }
    }

    static let glideLimit = 3

    static func glidesToNewest(previousNewest: UInt64, events: [RoomEvent]) -> Bool {
        guard previousNewest != 0, let index = events.lastIndex(where: { $0.seq == previousNewest }) else { return false }
        return events.count - 1 - index <= glideLimit
    }

    private func showPlaceholder(_ placeholder: Placeholder) {
        guard placeholder != shownPlaceholder else { return }
        shownPlaceholder = placeholder
        placeholderTask?.cancel()
        placeholderView?.removeFromSuperview()
        placeholderView = nil
        switch placeholder {
        case .posts:
            break
        case .reading:
            placeholderTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                self?.placePlaceholder(spinner)
            }
        case .empty, .unreadable:
            var configuration = UIContentUnavailableConfiguration.empty()
            if placeholder == .empty {
                configuration.image = UIImage(systemName: "text.bubble")
                configuration.text = String(localized: .Rooms.roomEmpty)
                configuration.secondaryText = String(localized: .Rooms.roomEmptyText)
            } else {
                configuration.image = UIImage(systemName: "wifi.exclamationmark")
                configuration.text = String(localized: .Rooms.roomTranscriptFailed)
                configuration.secondaryText = String(localized: .Rooms.roomTranscriptFailedExplained)
            }
            let unavailable: UIContentUnavailableView
            #if DEBUG
            unavailable = makeUnavailableViewForTesting?(configuration) ?? UIContentUnavailableView(configuration: configuration)
            #else
            unavailable = UIContentUnavailableView(configuration: configuration)
            #endif
            placePlaceholder(unavailable)
        }
    }

    private func placePlaceholder(_ placeholder: UIView) {
        placeholderView = placeholder
        if placeholder is UIContentUnavailableView {
            // The collection already determines the viewport. Giving the empty
            // state its resolved frame keeps the placeholder's intrinsic size out
            // of the viewport's constraints. UIKit can otherwise recalculate the
            // placeholder's safe-area margins while solving those constraints and
            // invalidate its intrinsic size, starting layout over again.
            placeholder.frame = collection.frame
            view.addSubview(placeholder)
        } else {
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.centerXAnchor.constraint(equalTo: collection.centerXAnchor),
                placeholder.centerYAnchor.constraint(equalTo: collection.centerYAnchor),
            ])
        }
    }
}

private extension RoomRowInput.ID {
    var key: String {
        switch self {
        case .cover: "cover"
        case .olderMarker: "older-marker"
        case .earlier: "earlier"
        case .day(let date): "day-\(date.timeIntervalSinceReferenceDate)"
        case .post(let seq): "post-\(seq)"
        case .signal(let seq): "signal-\(seq)"
        case .system(let seq): "system-\(seq)"
        case .sentPost(let id): "sent-post-\(id)"
        case .pendingPost(let id): "pending-post-\(id)"
        }
    }

    var isPost: Bool {
        switch self {
        case .post, .sentPost, .pendingPost: true
        default: false
        }
    }
}
