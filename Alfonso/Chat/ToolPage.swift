import UIKit

/// The app-owned destinations a page template may name instead of drawing content.
typealias ToolPageWholeCallLoader = @MainActor (AgentToolCall) async -> AgentToolCall?
typealias ToolPagePrepare = @MainActor (
    ToolRowTemplate, ToolCallTemplateInput, CGFloat, String, ToolPageLayout
) async -> ToolPagePrepared?

enum AppPageTarget: Equatable, Sendable {
    case ask(requestID: String)
    case peer(agentID: String)
    case workItem(id: String)
    case artifact(id: String)

    init?(id: String) {
        if id.hasPrefix("peer:") {
            let agentID = String(id.dropFirst("peer:".count))
            guard !agentID.isEmpty else { return nil }
            self = .peer(agentID: agentID)
            return
        }
        if WorkItemReference.matches(id) {
            self = .workItem(id: id)
            return
        }
        guard let url = URL(string: id) else { return nil }
        switch ChatLinkTarget(url) {
        case .ask(let requestID): self = .ask(requestID: requestID)
        case .artifact(let artifactID): self = .artifact(id: artifactID)
        default: return nil
        }
    }
}

/// Evaluation finishes before this value is handed to the chat's presenter.
@MainActor
enum ToolPagePresentation {
    case sheet(ToolCallDetailViewController)
    case page(ToolPageViewController)
    case route(AppPageTarget, action: () -> Void)
}

@MainActor
final class ToolPageViewController: UIViewController {
    enum DetailState: Equatable {
        case notRequested, waiting, filled, empty
    }

    typealias LoadCall = @MainActor () async -> AgentToolCall?
    typealias LoadDetail = @MainActor () async -> ToolCallDetailReply?
    typealias Prepare = @MainActor (
        AgentToolCall, AgentToolCall, ToolCallRecordsReply, ToolCallDetailReply?, CGFloat
    ) async -> ToolPagePrepared?

    let call: AgentToolCall?
    private(set) var wholeCall: AgentToolCall?
    private(set) var records: ToolCallRecordsReply
    private(set) var detail: ToolCallDetailReply?
    private(set) var detailState: DetailState
    private(set) var measurement: ToolRowMeasurement
    private let fileTitle: ToolPageFileTitle?
    private let display: ToolDisplayStore?
    private let loadWholeCall: LoadCall
    private let loadDetail: LoadDetail
    private let prepare: Prepare
    private let prepareNotice: (@MainActor (CGFloat) async -> ToolPagePrepared?)?
    private let openShells: (() -> Void)?
    private let shells: ShellsTabModel?
    private let shellCall: ToolPageShellCall?
    private let embedded: Bool
    private var context: ToolComponentContext
    private var contentWidth: CGFloat
    private var pageTree: RichJSON?
    private var sourcePaths: Set<String> = []
    private var expanded: Set<String> = []

    private let scroll = ToolPageScrollView()
    private let stack = UIStackView()
    private let content = UIView()
    private(set) var shellsLink = UIButton(type: .system)
    private var contentHeight: NSLayoutConstraint?
    private var observationTask: Task<Void, Never>?
    // The read of the call's detail. `readFence` names the one whose answer may
    // still land: hiding the page moves it, so a late answer from a loader that
    // ignored cancellation changes nothing.
    private var readTask: Task<Void, Never>?
    private var readFence = 0
    // Set from disappearing until appearing again. A hidden page follows no
    // records, starts no read and draws nothing; it catches up on return.
    private var hidden = false
    // Counts suspensions, so a read that answers can tell that the page hid
    // while it waited, even if it has appeared again since.
    private var suspensions = 0
    private var appearedInParent = false
    private var tabShown = true
    private var effectiveVisible: Bool?
    private var pendingRedraw: Bool?
    private var shellOfferTask: Task<Void, Never>?
    private var shellListTask: Task<Void, Never>?
    private var shellObservationTask: Task<Void, Never>?
    private var shellOutputs: [String?: ToolPageShellOutput] = [:]
    private var shellBlocks: [[Int]: ToolPageShellOutputView] = [:]
    private var pictures: [ToolPagePictureView] = []
    private var shellTasks: [String?: Task<Void, Never>] = [:]
    private var shellLayoutTask: Task<Void, Never>?
    private var pageVisible = false
    private var pageReads: ToolPageReads?
    private var readsRedraw: Task<Void, Never>?
    private var needsReadsRedraw = false
    private var storedMessageID: String?
    private var refreshGeneration = 0
    private var wholeReadGeneration = 0
    private var layoutGeneration = 0
    private var started = false

    private lazy var detailsRow = makeDetailsRow()
    /// Shows the call as it was recorded: everything that went in and came
    /// out. The sheet that holds this page sets it; without it there is no row.
    var openDetails: (() -> Void)? {
        didSet { detailsRow.isHidden = openDetails == nil }
    }

    /// The containing sheet owns dismissal when this page is embedded.
    var dismissBeforeOpening: ((@escaping () -> Void) -> Void)?

    init(
        call: AgentToolCall, wholeCall: AgentToolCall,
        records: ToolCallRecordsReply, measurement: ToolRowMeasurement,
        context: ToolComponentContext, contentWidth: CGFloat,
        display: ToolDisplayStore?,
        loadWholeCall: @escaping LoadCall,
        loadDetail: @escaping LoadDetail,
        prepare: @escaping Prepare,
        openShells: (() -> Void)?,
        shells: ShellsTabModel? = nil,
        session: String? = nil,
        embedded: Bool = false
    ) {
        self.call = call
        fileTitle = call.pageFileTitle
        self.wholeCall = wholeCall
        self.records = records
        self.measurement = measurement
        pageTree = measurement.pageTree
        self.detailState = call.callKey.flatMap { records.calls[$0] }?.hasDetail == true ? .waiting : .notRequested
        self.context = context
        self.contentWidth = contentWidth
        self.display = display
        self.loadWholeCall = loadWholeCall
        self.loadDetail = loadDetail
        self.prepare = prepare
        prepareNotice = nil
        self.openShells = openShells
        self.shells = shells
        shellCall = session.map { ToolPageShellCall(session: $0, callKey: call.callKey, callID: call.callID) }
        self.embedded = embedded
        super.init(nibName: nil, bundle: nil)
        title = fileTitle?.name ?? call.name
        configureActions()
    }

    init(notice: NoticeCardSource, measurement: ToolRowMeasurement, context: ToolComponentContext,
         contentWidth: CGFloat, shells: ShellsTabModel?, prepare: @escaping @MainActor (CGFloat) async -> ToolPagePrepared?) {
        call = nil
        fileTitle = nil
        wholeCall = nil
        records = .init()
        self.measurement = measurement
        pageTree = measurement.pageTree
        detailState = .notRequested
        self.context = context
        self.contentWidth = contentWidth
        display = nil
        loadWholeCall = { nil }
        loadDetail = { nil }
        self.prepare = { _, _, _, _, _ in nil }
        prepareNotice = prepare
        openShells = nil
        self.shells = shells
        shellCall = nil
        embedded = false
        super.init(nibName: nil, bundle: nil)
        title = ModuleNames.name(for: notice.record.sender)
        configureActions()
    }

    private func configureActions() {
        context.registerPicture = { [weak self] in self?.pictures.append($0) }
        context.setExpanded = { [weak self] path, show in
            guard let self else { return }
            if show { expanded.insert(path) } else { expanded.remove(path) }
            Task { await self.remeasurePage() }
        }
        context.shellOutputView = { [weak self] path, output, width in
            let block = self?.shellBlocks[path] ?? ToolPageShellOutputView(frame: .zero)
            block.apply(output, width: width, category: self?.view.traitCollection.preferredContentSizeCategory ?? .large)
            self?.shellBlocks[path] = block
            return block
        }
        context.shellAction = afterDismissing(context.shellAction)
        context.workItemAction = afterDismissing(context.workItemAction)
        if call != nil, let scope = context.linkScope {
            context.openFile = { [weak self, weak scope] file, source in
                guard let self, let scope, let call, source.window != nil,
                      context.fileScope(for: call, records: records, detail: detail)?.machineID == file.machineID else { return }
                // Cover the call sheet rather than dismissing it, so Back
                // reveals the same page and the same place in its scroll.
                ChatDocumentReaderController.open(.toolFile(file), scope: scope, from: source,
                                                  over: navigationController ?? self)
            }
        }
        context.selectFileSource = { [weak self] path, source in
            guard let self else { return }
            if source { self.sourcePaths.insert(path) } else { self.sourcePaths.remove(path) }
            Task { await self.remeasurePage(switchPath: path) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        readsRedraw?.cancel()
        observationTask?.cancel()
        readTask?.cancel()
        shellOfferTask?.cancel()
        shellListTask?.cancel()
        shellObservationTask?.cancel()
        shellTasks.values.forEach { $0.cancel() }
        shellLayoutTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        let top: NSLayoutYAxisAnchor
        if embedded {
            top = view.topAnchor
        } else {
            let bar = ToolReaderBar.install(in: view, title: title ?? "", fileTitle: fileTitle) { [weak self] in
                self?.dismiss(animated: true)
            }
            top = bar.bottomAnchor
        }

        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        stack.addArrangedSubview(content)
        shellsLink.setAttributedTitle(NSAttributedString(string: String(localized: .Chat.stepOpenShells), attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: AgentPagePalette.UIColors.ink,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]), for: .normal)
        shellsLink.contentHorizontalAlignment = .leading
        shellsLink.addTarget(self, action: #selector(shellsTapped), for: .touchUpInside)
        stack.addArrangedSubview(shellsLink)
        stack.addArrangedSubview(detailsRow)
        let height = content.heightAnchor.constraint(equalToConstant: measurement.height)
        contentHeight = height
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: top, constant: embedded ? 0 : 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: embedded ? 12 : 20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            height,
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: ToolPageViewController, _) in
            Task { await page.remeasurePage() }
        }
        render()
    }

    func follow(_ reads: ToolPageReads?) {
        pageReads = reads
        reads?.changed = { [weak self] in
            self?.needsReadsRedraw = true
            self?.redrawReadsIfNeeded()
        }
    }

    /// The parent sheet indexes the stored transcript. A live call alone
    /// does not yet have a message to ask about.
    func showReads(in messageID: String?) {
        guard pageReads != nil, storedMessageID != messageID else { return }
        storedMessageID = messageID
        if messageID == nil { readsRedraw?.cancel(); readsRedraw = nil }
        pageReads?.show(pageVisible ? storedMessageID : nil)
        redrawReadsIfNeeded()
    }

    private func redrawReadsIfNeeded() {
        guard pageVisible, storedMessageID != nil, needsReadsRedraw else { return }
        readsRedraw?.cancel()
        readsRedraw = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await refresh(reloadCall: false)
            if !Task.isCancelled { needsReadsRedraw = false }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearedInParent = true
        updateVisibility()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appearedInParent = false
        updateVisibility()
    }

    /// The sheet hosting this page says whether its View tab shows it. Raw and
    /// Tool cover the page without telling it through appearance callbacks.
    func setTabShown(_ shown: Bool) {
        tabShown = shown
        updateVisibility()
    }

    /// The one place that decides whether the page is visible: it must have
    /// appeared and its tab must show it. Repeated calls with the same answer,
    /// such as a second viewDidAppear after a cancelled swipe to dismiss,
    /// change nothing, so the display store counts each page once.
    private func updateVisibility() {
        let visible = appearedInParent && tabShown
        guard visible != effectiveVisible else { return }
        let counted = effectiveVisible == true
        effectiveVisible = visible
        if visible {
            display?.setPageOnScreen(true)
            pageVisible = true
            showPictures()
            followShellOutputs()
            let returning = hidden
            hidden = false
            pageReads?.show(storedMessageID)
            start()
            if returning { resume() }
            if detailState == .waiting { readDetail() }
        } else {
            if counted { display?.setPageOnScreen(false) }
            // A page that never started, such as one mounted under Raw, has
            // nothing to stop: it starts when it first shows.
            guard counted || started else { return }
            suspend()
            shellListTask?.cancel()
            shellObservationTask?.cancel()
            shellObservationTask = nil
            pageVisible = false
            pictures.forEach { $0.stop() }
            readsRedraw?.cancel()
            readsRedraw = nil
            pageReads?.show(nil)
            shellTasks.values.forEach { $0.cancel() }
            shellTasks.removeAll()
            if shellOutputs.values.contains(where: { $0.emptyText != nil }) { noteHiddenRedraw(reloadCall: false) }
            shellOutputs = shellOutputs.mapValues { output in
                var buffered = output
                buffered.isConnected = false
                return buffered
            }
            shellLayoutTask?.cancel()
            shellLayoutTask = nil
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = max(1, view.bounds.width - 40)
        guard abs(width - contentWidth) > 0.5 else { return }
        contentWidth = width
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.pageTree != nil { await self.remeasurePage() }
            else { await self.refresh(reloadCall: false) }
        }
    }

    func start() {
        followShellItems()
        guard !started else { return }
        started = true
        requestDetailIfAvailable()
        observeDisplay()
    }

    /// Follows what the chat says of this call until the page hides.
    private func observeDisplay() {
        guard let display, observationTask == nil, !hidden else { return }
        let key = call?.callKey
        // What the page shows now.
        var ran = (wholeCall?.phase ?? call?.phase) == .running
        observationTask = Task { @MainActor [weak self, display, call] in
            for await next in Observations({ @MainActor in
                (records: display.cache.recordsReply(for: key), runs: call.map { display.isRunning($0) } ?? false)
            }) {
                guard let self, !Task.isCancelled, !self.hidden else { return }
                let ended = ran && !next.runs
                ran = next.runs
                let reload = self.takeRecords(next.records) ?? (ended && self.missesItsEnd ? true : nil)
                if let reload { await self.refresh(reloadCall: reload) }
            }
        }
    }

    /// Hiding stops following the display and fences every answer still in
    /// flight, so none of them can change the page, draw it or read again. A
    /// detail read keeps its slot until its loader returns, so showing the page
    /// again soon after waits for it rather than reading beside it.
    private func suspend() {
        hidden = true
        suspensions &+= 1
        observationTask?.cancel()
        observationTask = nil
        readTask?.cancel()
        readFence &+= 1
    }

    /// Returning takes what the display learned while the page was hidden, then
    /// follows it again. At most one redraw runs, and a final detail already
    /// held is never read again.
    private func resume() {
        var redraw = pendingRedraw
        pendingRedraw = nil
        if let display, let reload = takeRecords(display.cache.recordsReply(for: call?.callKey)) {
            redraw = (redraw ?? false) || reload
        }
        observeDisplay()
        if let redraw { scheduleRefresh(reloadCall: redraw) }
    }

    private func scheduleRefresh(reloadCall: Bool) {
        Task { @MainActor [weak self] in await self?.refresh(reloadCall: reloadCall) }
    }

    private func requestDetailIfAvailable() {
        guard started, detailState == .notRequested || detailState == .waiting,
              let key = call?.callKey, records.calls[key]?.hasDetail == true else { return }
        detailState = .waiting
        render()
        readDetail()
    }

    /// A call's record tells the page that it ended. Where nothing recorded
    /// one, the chat's word for it is all there is.
    private var missesItsEnd: Bool {
        let held = call?.callKey.flatMap { records.calls[$0] }
        return held?.record == nil && held?.completion == nil && wholeCall?.hasNoRecordedOutcome == true
    }

    /// Reads the detail that the call's record announced. It never changes, so
    /// one answer is enough, also an empty one.
    private func readDetail() {
        guard readTask == nil, started, !hidden, detailState == .waiting else { return }
        readFence &+= 1
        let fence = readFence
        let load = loadDetail
        // The page is not held while the read waits.
        readTask = Task { @MainActor [weak self] in
            // A read cancelled before it began sends no request.
            var reply: ToolCallDetailReply?
            if !Task.isCancelled { reply = await load() }
            guard let self else { return }
            self.readTask = nil
            // Hiding fenced this read. If the page shows again, it reads anew.
            guard fence == self.readFence else { self.readDetail(); return }
            if let reply, reply.callKey == self.call?.callKey, reply.detail != nil { self.detail = reply }
            self.detailState = self.detail == nil ? .empty : .filled
            await self.refresh(reloadCall: false)
        }
    }

    private func noteHiddenRedraw(reloadCall: Bool) {
        pendingRedraw = (pendingRedraw ?? false) || reloadCall
    }

    /// A record or completion also refreshes the exact call: a bash completion
    /// can carry the ending whose output replaces the Shells link. A hidden
    /// page draws nothing; it remembers the redraw for its return.
    func refresh(reloadCall: Bool = true) async {
        guard !hidden else { noteHiddenRedraw(reloadCall: reloadCall); return }
        // A detail-only redraw must not discard a slower exact read that
        // carries the final output. Only a newer exact read replaces it.
        if reloadCall {
            // A cancelled task sends no request; a fresh one reads instead.
            guard !Task.isCancelled else { scheduleRefresh(reloadCall: true); return }
            wholeReadGeneration += 1
            let read = wholeReadGeneration
            let suspension = suspensions
            let reloaded = await loadWholeCall()
            guard read == wholeReadGeneration else { return }
            if let reloaded {
                // An exact read that answers after the page hid is still the
                // newest; keep it so returning only has to draw.
                wholeCall = reloaded
            } else if suspension != suspensions {
                // Hiding cancelled this read, and a cancelled loader answers
                // nil. That says nothing about the call, so read it once more
                // when the page shows. A nil from a read nothing interrupted is
                // kept as the answer.
                if hidden { noteHiddenRedraw(reloadCall: true) } else { scheduleRefresh(reloadCall: true) }
                return
            }
            guard !hidden else { noteHiddenRedraw(reloadCall: false); return }
        }
        refreshGeneration += 1
        let generation = refreshGeneration
        let next: ToolPagePrepared?
        if let prepareNotice { next = await prepareNotice(contentWidth) }
        else if let call, let wholeCall { next = await prepare(call, wholeCall, records, detail, contentWidth) }
        else { return }
        guard generation == refreshGeneration else { return }
        guard !hidden else { noteHiddenRedraw(reloadCall: false); return }
        guard case .content(let measured)? = next else { return }
        pageTree = measured.pageTree
        let nativeOutputs = nativeShellOutputs
        let hasShellOutput = measured.shellOutputTasks.contains { nativeOutputs[$0] != nil }
        if pageTree != nil, !expanded.isEmpty || !sourcePaths.isEmpty || hasShellOutput {
            await remeasurePage()
        } else {
            layoutGeneration += 1
            replaceMeasurement(measured)
        }
    }

    func updateRecords(_ next: ToolCallRecordsReply) async {
        guard let reload = takeRecords(next) else { return }
        await refresh(reloadCall: reload)
    }

    /// Takes newer records and says how to redraw: nil for not at all, true
    /// for a new exact read after a record or completion, false for a redraw
    /// after a start record, which needs no exact read.
    private func takeRecords(_ next: ToolCallRecordsReply) -> Bool? {
        guard let key = call?.callKey, records != next else { return nil }
        let prior = records.calls[key]
        let current = next.calls[key]
        records = next
        requestDetailIfAvailable()
        if prior?.record != current?.record || prior?.completion != current?.completion { return true }
        return prior?.start != current?.start ? false : nil
    }

    private func followShellOutputs() {
        let wanted = measurement.shellOutputTasks
        for task in shellTasks.keys.filter({ !wanted.contains($0) }) {
            shellTasks.removeValue(forKey: task)?.cancel()
        }
        shellOutputs = shellOutputs.filter { wanted.contains($0.key) }
        guard pageVisible, let shellCall, let shells else { return }
        for task in wanted where shellTasks[task] == nil {
            shellTasks[task] = Task { [weak self] in
                await ToolPageShellFollower.follow(shellCall, taskID: task, shells: shells) { [weak self] output in
                    self?.updateShellOutput(output, task: task)
                }
            }
        }
    }

    private func updateShellOutput(_ output: ToolPageShellOutput, task: String?) {
        let output = output.retainingLines(from: shellOutputs[task])
        let prior = shellOutputs.updateValue(output, forKey: task)
        guard prior != output else { return }
        shellsLink.isHidden = shellsAction == nil
        let finished = shellCommandFinished
        guard shellLayoutTask == nil,
              output.showsNativeOutput(commandFinished: finished) || prior?.showsNativeOutput(commandFinished: finished) == true
        else { return }
        shellLayoutTask = Task { [weak self] in
            // Batch output from different nodes into a single page measurement.
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.shellLayoutTask = nil
            guard !self.measurement.shellOutputTasks.isEmpty else { return }
            await self.remeasurePage(followShellEnd: true)
        }
    }

    private var shellScrollEnd: CGFloat {
        max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
    }

    private func remeasurePage(switchPath: String? = nil, followShellEnd: Bool = false) async {
        guard let pageTree, isViewLoaded else { return }
        guard !hidden else { noteHiddenRedraw(reloadCall: false); return }
        layoutGeneration += 1
        let generation = layoutGeneration
        var page = context.pageLayout(category: view.traitCollection.preferredContentSizeCategory, sourcePaths: sourcePaths)
        page.expanded = expanded
        page.shellOutputs = nativeShellOutputs
        if let call {
            page.resultFiles = wholeCall?.files(for: call) ?? []
            page.fileScope = context.fileScope(for: call, records: records, detail: detail)
        }
        guard let next = await ToolRowPreparer.shared.remeasurePage(pageTree, width: contentWidth,
                textSize: RichTextStyleTable.contentSizeCategory, page: page),
              generation == layoutGeneration, !Task.isCancelled else { return }
        guard !hidden else { noteHiddenRedraw(reloadCall: false); return }
        replaceMeasurement(next, switchPath: switchPath, followShellEnd: followShellEnd)
    }

    private func fileSwitch(_ path: String, in root: UIView) -> UIView? {
        if let file = root as? ToolFileContentView, file.file.path == path { return file.faceSwitch }
        for child in root.subviews {
            if let found = fileSwitch(path, in: child) { return found }
        }
        return nil
    }

    private func replaceMeasurement(_ next: ToolRowMeasurement, switchPath: String? = nil, followShellEnd: Bool = false) {
        guard isViewLoaded else { measurement = next; return }
        view.layoutIfNeeded()
        let before = scroll.contentOffset
        let followsEnd = followShellEnd && before.y >= shellScrollEnd - 2 && !scroll.isDragging && !scroll.isDecelerating
        let readingLine = followShellEnd && !followsEnd ? shellBlocks.compactMap { path, block in
            block.visibleLine(in: scroll).map { (path: path, id: $0.id, y: $0.y) }
        }.min(by: { $0.y < $1.y }) : nil
        let switchY = switchPath.flatMap { fileSwitch($0, in: content)?.convert(.zero, to: view).y }
        // When an item becomes openable, keep a block the reader was already looking at in place.
        let blocks = zip(measurement.nodes, content.subviews).compactMap { node, block -> (RichJSON, CGFloat)? in
            let frame = block.convert(block.bounds, to: scroll)
            guard frame.intersects(scroll.bounds) else { return nil }
            return (node.node, block.convert(.zero, to: view).y)
        }
        measurement = next
        render()
        view.layoutIfNeeded()
        if followsEnd {
            scroll.contentOffset.y = shellScrollEnd
        } else if let readingLine, let y = shellBlocks[readingLine.path]?.lineY(readingLine.id, in: scroll) {
            scroll.contentOffset.y = min(shellScrollEnd, max(-scroll.adjustedContentInset.top, y - readingLine.y))
        } else if let switchPath, let switchY, let control = fileSwitch(switchPath, in: content) {
            scroll.contentOffset.y += control.convert(.zero, to: view).y - switchY
        } else if let (node, y) = blocks.first(where: { block in next.nodes.contains { $0.node == block.0 } }),
                  let index = next.nodes.firstIndex(where: { $0.node == node }) {
            scroll.contentOffset.y += content.subviews[index].convert(.zero, to: view).y - y
        } else {
            scroll.contentOffset = before
        }
    }

    private func showPictures() {
        guard pageVisible, let call, let load = context.pictureThumbnail else { return }
        let files = wholeCall?.files(for: call) ?? []
        for picture in pictures where files.contains(picture.file) {
            picture.open = { [weak self] in self?.openPicture($0) }
            picture.show(using: load)
        }
    }

    private func openPicture(_ picture: ToolPagePictureView) {
        let digest = picture.file.id, whole = context.pictureWhole
        guard presentedViewController == nil, let thumbnail = picture.thumbnail,
              let small = TranscriptImageSource(identity: .toolResult(sha256: digest), bytes: thumbnail.bytes,
                                                pixelSize: CGSize(width: thumbnail.width, height: thumbnail.height))
        else { return }
        let source = TranscriptKeptPhotoSource(source: small, kept: { await whole?(digest) }, fallback: nil)
        guard let viewer = TranscriptImageViewerViewController(selection: .init(source: source, sourceView: { [weak picture] in
            guard let picture, let window = picture.window,
                  picture.convert(picture.bounds, to: window).intersects(window.bounds) else { return nil }
            return picture
        })) else { return }
        // The picture on the page hides while the open one stands in for it.
        picture.alpha = 0
        viewer.onDismiss = { [weak picture] in picture?.alpha = 1 }
        present(viewer, animated: true)
    }

    private func render() {
        guard isViewLoaded else { return }
        pictures.forEach { $0.stop() }
        pictures.removeAll()
        content.subviews.forEach { $0.removeFromSuperview() }
        context.profile = .page
        context.timing = ToolSlotTiming(
            notKept: detailState == .empty,
            waitsIndefinitely: detailState == .waiting)
        var drawing = context
        // The detail can name a different root or computer than the record.
        // Do not offer the record's path while that answer is on the way.
        if detailState == .waiting { drawing.openFile = nil }
        for (index, node) in measurement.nodes.enumerated() {
            let view = ToolTemplateRowView.make(
                node, context: drawing, path: [index], interactive: true)
            view.frame = node.frame
            content.addSubview(view)
        }
        shellBlocks = shellBlocks.filter { $0.value.isDescendant(of: content) }
        showPictures()
        followShellOutputs()
        contentHeight?.constant = measurement.height
        if started, view.window != nil { followShellItems() }
        shellsLink.isHidden = shellsAction == nil
        view.setNeedsLayout()
    }

    private var isRunning: Bool {
        (wholeCall?.phase ?? call?.phase) == .running && wholeCall?.finishedAtMs == nil
    }

    private var shellCommandFinished: Bool {
        guard let call, let wholeCall else { return false }
        return ToolPageCommandState(row: call, exact: wholeCall, records: records).isFinished
    }

    private var nativeShellOutputs: [String?: ToolPageShellOutput] {
        let finished = shellCommandFinished
        return shellOutputs.filter { $0.value.showsNativeOutput(commandFinished: finished) }
    }

    private var runningShellsAction: (() -> Void)? {
        guard isRunning, shells == nil || shells?.offer == .offered else { return nil }
        return openShells
    }

    private var shellsAction: (() -> Void)? {
        let tasks = measurement.shellOutputTasks
        if tasks.isEmpty { return runningShellsAction }
        return tasks.contains { shellOutputs[$0]?.isFollowing == true } ? openShells : nil
    }

    private func followShellItems() {
        guard let shells, !shellItems.isEmpty || (measurement.shellOutputTasks.isEmpty && openShells != nil && isRunning)
        else { return }
        if shells.offer == .unknown, shellOfferTask == nil {
            shellOfferTask = Task {
                guard !Task.isCancelled, shells.offer == .unknown else { return }
                await shells.checkOffered()
            }
        }
        loadShellListIfNeeded(shells)
        guard shellObservationTask == nil else { return }
        shellObservationTask = Task { @MainActor [weak self, shells] in
            for await _ in Observations({ @MainActor in (shells.offer, shells.state.rows) }) {
                guard let self, !Task.isCancelled else { return }
                self.shellsLink.isHidden = self.shellsAction == nil
                self.loadShellListIfNeeded(shells)
                let open = Set(self.shellItems.filter { self.context.itemAction(id: $0) != nil })
                if open != self.measurement.openItems.intersection(self.shellItems) {
                    await self.remeasurePage()
                }
            }
        }
    }

    private func loadShellListIfNeeded(_ shells: ShellsTabModel) {
        guard shellListTask == nil, shells.offer == .offered else { return }
        let taskIDs = Set(shellItems.compactMap(ToolComponentContext.shellTaskID))
        guard !taskIDs.isSubset(of: shells.state.rows.keys) else { return }
        shellListTask = Task { await shells.loadForToolPage(taskIDs: taskIDs) }
    }

    private var shellItems: Set<String> {
        guard let pageTree else { return [] }
        return ToolRowPreparer.openItemIDs(pageTree, replacingShellTasks: Set(nativeShellOutputs.keys))
            .filter { ToolComponentContext.shellTaskID($0) != nil }
    }

    private func makeDetailsRow() -> UIButton {
        var look = UIButton.Configuration.plain()
        look.attributedTitle = AttributedString(String(localized: .Chat.stepDetails), attributes: .init([.font: UIFont.preferredFont(forTextStyle: .headline)]))
        look.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium))
        look.imagePlacement = .trailing
        look.baseForegroundColor = AgentPagePalette.UIColors.ink
        look.contentInsets = .init(top: 13, leading: 14, bottom: 13, trailing: 14)
        look.background.backgroundColor = AgentPagePalette.UIColors.card
        look.background.cornerRadius = 12
        let row = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.openDetails?() })
        row.contentHorizontalAlignment = .fill
        row.accessibilityIdentifier = "call-page-details"
        row.isHidden = openDetails == nil
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return row
    }

    @objc private func shellsTapped() {
        guard let openShells = shellsAction else { return }
        dismissAndOpen(openShells)
    }

    /// The chat can present a work card only after its current sheet has closed.
    private func afterDismissing(_ resolve: @escaping (String) -> (() -> Void)?) -> (String) -> (() -> Void)? {
        { [weak self] id in
            guard let open = resolve(id), self != nil else { return nil }
            return { [weak self] in self?.dismissAndOpen(open) }
        }
    }

    private func dismissAndOpen(_ action: @escaping () -> Void) {
        if let dismissBeforeOpening {
            dismissBeforeOpening(action)
        } else {
            dismiss(animated: true, completion: action)
        }
    }
}
