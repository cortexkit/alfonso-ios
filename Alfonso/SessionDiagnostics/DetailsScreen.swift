import Observation
import SignedKit
import SubcFed
import UIKit

/// Shows an Alfonso's team and setup, with context and prompt-cache steps on their own tab.
final class DetailsScreen: ChatSidePage {
    let route: DetailsRoute
    private(set) var selectedTab: DetailsTab
    private let agents: DetailsAgents?
    private let onTab: (DetailsTab) -> Void
    private let openAlfonso: ((String) -> Void)?
    var projectLastRow: ((String) -> DetailsTeamAction?)? { didSet { invalidateRows() } }
    var reportsLastRow: ((String) -> DetailsTeamAction?)? { didSet { invalidateRows() } }
    var teamProjectID: String? { agentDetails?.project?.id ?? agents?.source.row.project?.id }
    var openProject: ((CatalogProjectRoute) -> Void)? { didSet { invalidateRows() } }
    private var teamProject: ProjectInformation? {
        let fleet = agents?.source.row.project
        guard var details = agentDetails?.project else { return fleet?.information }
        if fleet?.id == details.id {
            details.name = details.name ?? fleet?.name
            details.roots = fleet?.roots ?? details.roots
        }
        return details
    }
    private var renderedProject: ProjectInformation?
    var teamWorkspaceID: String? { agentDetails?.workspace?.id ?? agents?.source.row.workspace?.id }
    var teamAgentName: String { DetailsTeam.text(agents?.source.row.displayName) ?? route.agentName }
    private var agentDetails: AgentDetailsPage?
    var configurationTarget: (() -> (ConfigurationClient, ConfigurationModel.Agent)?)?
    var visitMail: ((MailPage.Fonso) -> MailSetupVisit?)?
    private var mailVisit: MailSetupVisit?
    private var mailRow: MailPage.Row?
    var botLinksVisits: BotLinkVisits?
    var openBotLinks: ((String) -> Void)?
    private struct BotLinksRow: Equatable {
        let title: SharedSentence
        let count: Int?
        let warning: SharedSentence?
    }
    private var botLinksVisit: BotLinksVisit?
    private var botLinksRow: BotLinksRow?
    private var botLinksObservation = UUID()
    /// Personalization's settings, for the time zone of flow names and dates on the configuration page.
    var flowProfile: UserProfileStore?
    private var configurationWatch: Task<Void, Never>?
    private var configurationRead: Task<Void, Never>?
    private var configurationResult: ConfigurationResult?
    private var configurationBinding: ConfigurationModel.TargetBinding?
    private var agentReadFailed = false
    private var agentReadCompleted = false
    private var readResidence: AgentFleetResidence?
    private var hirePurposes: [String: String] = [:]
    private var team: DetailsTeam?
    private var teamComputer: String?
    private var setup = HarnessMoveDetailsContent()
    private var computerMove = ComputerMoveDetailsContent()
    /// The Runs on card's New plan row value, from the live fleet's plan.
    private var nextPlanValue: String?
    private var readingAgent: Task<Void, Never>?
    private var namingHead: Task<Void, Never>?
    private let rowPreparer = AgentDetailsRowPreparer()
    private let linkScope: ChatLinkScope
    private let stepsComputer: String
    /// What this phone calls the computer, if it has a name for it.
    private let computerName: String?
    private struct MoveLayout: Equatable {
        let content: HarnessMoveDetailsContent
        let width, scale: CGFloat
        let category: String
    }
    private var moveLayout: MoveLayout?
    private var moveRows: [AgentDetailsRow] = []
    #if DEBUG
    private(set) var preparedHarnessMove: HarnessMoveRecord?
    #endif
    private var preparingMove: Task<Void, Never>?
    private let steps: SessionCacheSteps?
    private let context: SessionContextReads?
    private let summarizerClient: (any ManagementClient)?
    private let summarizerRunner: @MainActor @Sendable () -> String?
    private var summarizer: SummarizerState?
    private lazy var summarizerReads = summarizerClient.map { client in
        SummarizerReads(client: client) { [weak self] value in
            guard let self, summarizer != value else { return }
            summarizer = value
            refresh()
        }
    }
    private let navigator: ScreenNavigator?
    private let readPresentation: ChatReadPresentation?
    private var coldHeadReader: SessionRouteClient?
    private var readingColdHead: Task<Void, Never>?
    private var sceneState: UIScene.ActivationState
    private var visible = false
    private var reading: Task<Void, Never>?
    private var readingEarlier: Task<Void, Never>?
    #if DEBUG
    // ChatNotReadableTests checks that reactivating a refused page starts no reads.
    var isReadingForTesting: Bool { reading != nil }
    // ChatNotReadableTests waits for the mounted page to lay out the chat refusal message.
    var onRefusalRowsPlacedForTesting: (() -> Void)?
    #endif
    private var observedSteps: [CacheStepRow]?

    private enum ConfigurationResult: Equatable {
        case ready(ConfigurationWire.Snapshot)
        case failed(ConfigurationFailure)
    }

    private enum ConfigurationFailure: Equatable {
        case refused(String), unreachable, unreadable

        init(_ error: any Error) {
            if let code = error.managementCode {
                self = .refused(code)
            } else if error is UndispatchedCallError {
                self = .unreachable
            } else if error is DecodingError || error is ManagementCallError {
                self = .unreadable
            } else {
                self = .unreachable
            }
        }

        func message(computer: String?) -> String {
            switch self {
            case .refused: String(localized: .SessionDiagnostics.setupReadRefused(computer: computer))
            case .unreachable: String(localized: .SessionDiagnostics.setupComputerAway(computer: computer))
            case .unreadable: String(localized: .SessionDiagnostics.setupReplyUnreadable)
            }
        }
    }

    private struct Content: Equatable {
        let chatNotReadable: Bool
        let state: SessionCacheSteps.State?
        let steps: [CacheStepRow]
        let breakdown: SessionContextReads.Breakdown
        let reasons: [UInt64: CacheWhyDecision]
        var contextSize: SessionDiagnosticsPresentation.ContextSize? = nil
        var hasEarlierSteps = false
        var earlierPageState: SessionCacheSteps.EarlierPageState = .idle
        var summarizer: SummarizerProgress? = nil
        var fallback: ModelFallbackRound.Words? = nil
        /// Why the chat may not be read, and why there's no breakdown, as the computer says it.
        var chatRefusal: RefusalReason? = nil
        var breakdownReason: RefusalReason? = nil
    }

    private var content: Content?
    private let now: () -> Date
    /// Tells whether the computer serves anything of the Context tab.
    private var asksForContext: (@Sendable () async -> Bool)?
    /// The tabs to choose from. Context goes when the computer serves nothing
    /// for it and there are others.
    private var tabs = DetailsTab.allCases

    convenience init(route: DetailsRoute, client: (any ManagementClient)?,
                     computerName: String? = nil,
                     routeRegistry: SessionRouteRegistry = .shared, sceneState: UIScene.ActivationState = .foregroundActive,
                     navigator: ScreenNavigator? = nil, agents: DetailsAgents? = nil, tab: DetailsTab? = nil,
                     onTab: @escaping (DetailsTab) -> Void = { _ in }, openAlfonso: ((String) -> Void)? = nil) {
        let lifetime = routeRegistry.chatReadLifetime(computerID: route.computerKey, harness: route.harness, session: route.session)
            ?? SessionRouteLifetime()
        let reader = client.map { SessionRouteClient(base: $0, lifetime: lifetime, computerID: $0.computerID) }
        let runner: @MainActor @Sendable () -> String? = {
            routeRegistry.magicContextRunner(computerID: route.computerKey, harness: route.harness, session: route.session)
                ?? route.runner
        }
        self.init(route: route,
                  steps: reader.map { SessionCacheSteps(client: $0, harness: route.harness, session: route.session) },
                  context: reader.map { client in
                       SessionContextReads(client: client, runnerProvider: runner, harness: route.harness, session: route.session)
                    }, computerName: computerName, sceneState: sceneState, navigator: navigator,
                    readPresentation: lifetime.readPresentation, summarizerClient: reader, summarizerRunner: runner,
                     agents: agents, tab: tab, onTab: onTab, openAlfonso: openAlfonso)
        if route.agentID != nil, let reader {
            asksForContext = {
                if await reader.isOperationAvailable(FedOperation.usageStepsRead.rawValue) { return true }
                return await reader.isOperationAvailable(FedOperation.sessionDataRead.rawValue)
            }
        }
        if route.agentID != nil, let client,
           routeRegistry.magicContextRunner(computerID: route.computerKey, harness: route.harness, session: route.session) != nil,
           let base = ModuleRoutedClient.sessionReader(over: client) {
            coldHeadReader = SessionRouteClient(base: base, lifetime: lifetime, computerID: client.computerID)
        }
    }

    init(route: DetailsRoute, steps: SessionCacheSteps?, context: SessionContextReads?,
         computerName: String? = nil,
         sceneState: UIScene.ActivationState = .foregroundInactive,
         navigator: ScreenNavigator? = nil, now: @escaping () -> Date = { .now },
         readPresentation: ChatReadPresentation? = nil, summarizerClient: (any ManagementClient)? = nil,
         summarizerRunner: (@MainActor @Sendable () -> String?)? = nil, agents: DetailsAgents? = nil,
         tab: DetailsTab? = nil, onTab: @escaping (DetailsTab) -> Void = { _ in }, openAlfonso: ((String) -> Void)? = nil) {
        self.route = route
        selectedTab = tab ?? route.requestedTab ?? (route.agentID == nil ? .context : .team)
        self.agents = agents
        self.onTab = onTab
        self.openAlfonso = openAlfonso
        linkScope = agents?.source.linkScope ?? ChatLinkScope(client: NoDetailsLinks())
        stepsComputer = computerName ?? HiringWords.unnamedComputer
        self.computerName = computerName
        self.steps = steps
        self.context = context
        self.sceneState = sceneState
        self.navigator = navigator
        self.readPresentation = readPresentation
        self.summarizerClient = summarizerClient
        self.summarizerRunner = summarizerRunner ?? { route.runner }
        self.now = now
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        readingColdHead?.cancel()
        configurationWatch?.cancel()
        configurationRead?.cancel()
        reading?.cancel()
        readingEarlier?.cancel()
        readingAgent?.cancel()
        namingHead?.cancel()
        preparingMove?.cancel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let top = PaperPageTopBar(title: String(localized: .SessionDiagnostics.details)) { [weak self] in self?.goBack() }
        bar = top
        topPadding = 8
        bottomPadding = 40
        list.onScroll = { [weak self] in self?.loadEarlierIfNearEnd() }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        (bar as? PaperPageTopBar)?.paperExtensionAbove = view.safeAreaInsets.top
        super.viewDidLayoutSubviews()
        loadEarlierIfNearEnd()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        onTab(selectedTab)
        updateMailVisit()
        updateBotLinksVisit()
        updateAgentReading()
        updateReading()
        updateTabs()
    }

    private func updateTabs() {
        guard let asksForContext else { return }
        Task { [weak self] in
            let tabs = await asksForContext() ? DetailsTab.allCases : DetailsTab.allCases.filter { $0 != .context }
            guard let self, tabs != self.tabs else { return }
            self.tabs = tabs
            if tabs.contains(selectedTab) { invalidateRows() } else { selectTab(.team) }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        updateMailVisit()
        updateBotLinksVisit()
        updateAgentReading()
        updateReading()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        guard sceneState != state else { return }
        sceneState = state
        updateAgentReading()
        updateReading()
    }

    func selectTab(_ tab: DetailsTab) {
        guard selectedTab != tab else { return }
        Haptics.play(.selection)
        selectedTab = tab
        onTab(tab)
        updateMailVisit()
        updateBotLinksVisit()
        updateAgentReading()
        updateReading()
        invalidateRows()
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
    }

    private func updateAgentReading() {
        guard let agents else { return }
        let active = visible && sceneState == .foregroundActive
        updateConfigurationReading(active: active && selectedTab == .setup)
        agents.source.harnessMove.setDetailsVisible(active && selectedTab == .setup)
        agents.source.computerMove.setVisible(active && selectedTab == .setup)
        readingAgent?.cancel()
        readingAgent = nil
        namingHead?.cancel()
        namingHead = nil
        guard active else { return }
        if selectedTab == .context {
            // Context only needs the header. A completed read with no plan still counts.
            guard readPresentation?.isDenied != true, !agentReadCompleted,
                  agents.source.details.runnerHead == nil else { return }
        }
        readResidence = agents.source.row.residence
        let tab = selectedTab
        readingAgent = Task { [weak self] in
            let id = agents.source.agentID
            let page: AgentDetailsPage?
            let failed: Bool
            do {
                page = try await agents.read(id)
                failed = false
            } catch {
                page = nil
                failed = !AgentDetailsModel.isUnavailable(error)
            }
            guard !Task.isCancelled else { return }
            self?.agentReadCompleted = true
            if !failed { self?.agentDetails = page }
            if tab == .context {
                self?.invalidateRows()
                return
            }
            if tab == .setup { self?.invalidateRows() }
            if self?.agentReadFailed != failed {
                self?.agentReadFailed = failed
                self?.invalidateRows()
            }
            self?.refresh()
            if tab == .team, let members = self?.team?.project, let headID = self?.team?.projectHeadID {
                for memberID in members.compactMap(\.id) where memberID != id && memberID != headID {
                    guard !Task.isCancelled else { break }
                    let hire = try? await agents.read(memberID)
                    guard !Task.isCancelled else { break }
                    if let hire { self?.hirePurposes[memberID] = hire.purpose }
                    self?.refresh()
                }
            }
        }
    }

    private func updateConfigurationReading(active: Bool) {
        configurationWatch?.cancel()
        configurationWatch = nil
        configurationRead?.cancel()
        configurationRead = nil
        guard active else { return }
        guard let (client, agent) = configurationTarget?() else {
            setConfigurationResult(nil)
            return
        }
        if configurationBinding?.matches((client, agent)) != true {
            configurationBinding = nil
            setConfigurationResult(nil)
        }
        guard let catalogSource = client.management as? any ManagementCatalogSource else {
            readConfiguration(client, agent: agent)
            return
        }
        configurationWatch = Task { [weak self] in
            // The stream yields once on subscription, then again if the computer sends a later catalog.
            let changes = await catalogSource.reachabilityChanges(includeSessionReplacements: false, includeCatalogChanges: true)
            for await _ in changes {
                guard !Task.isCancelled else { break }
                guard let (currentClient, currentAgent) = self?.configurationTarget?() else { break }
                await self?.readConfiguration(currentClient, agent: currentAgent).value
            }
        }
    }

    @discardableResult
    private func readConfiguration(_ client: ConfigurationClient, agent: ConfigurationModel.Agent) -> Task<Void, Never> {
        configurationRead?.cancel()
        let binding = ConfigurationModel.TargetBinding(client, agent)
        let read = Task { [weak self] in
            let offered = await client.management.isOperationAvailable(FedOperation.agentConfiguration.rawValue)
            guard !Task.isCancelled, binding.matches(self?.configurationTarget?()) else { return }
            let result: ConfigurationResult?
            if offered {
                do {
                    result = .ready(try await client.configuration(.alfonso(agent.id)))
                } catch {
                    // The catalog can remove the operation between the check and the call.
                    if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure {
                        result = nil
                    } else {
                        result = .failed(.init(error))
                    }
                }
            } else {
                result = nil
            }
            guard !Task.isCancelled, let self, binding.matches(configurationTarget?()) else { return }
            let targetChanged = configurationBinding?.matches((client, agent)) != true
            configurationBinding = binding
            if targetChanged, configurationResult == result { invalidateRows() }
            else { setConfigurationResult(result) }
        }
        configurationRead = read
        return read
    }

    private func setConfigurationResult(_ result: ConfigurationResult?) {
        guard configurationResult != result else { return }
        configurationResult = result
        invalidateRows()
    }

    private func configurationCard(_ layout: DetailsTabRows) -> MenuBox? {
        let mail = mailRow.flatMap { row -> MenuBox? in
            guard row.isShown else { return nil }
            let words = CauseText()
            return layout.setupLink(words.string(row.label), value: row.value.map(words.string)) { [weak self] in
                guard let self, visible, selectedTab == .setup, mailRow?.isShown == true else { return }
                mailVisit?.open()
            }
        }
        let bots = botLinksRow.map { row in
            let words = CauseText()
            let count = row.count.map { SentenceValues(locale: words.locale(for: row.title.language)).count($0) }
            return layout.setupLink(words.string(row.title), value: nil, count: count,
                                    warning: row.warning.map(words.string), reservesCount: true) { [weak self] in
                guard let self, visible, selectedTab == .setup, botLinksRow != nil, let id = route.agentID else { return }
                openBotLinks?(id)
            }
        }
        let links = [mail, bots].compactMap { $0 }
        guard let (client, agent) = configurationTarget?(), configurationBinding?.matches((client, agent)) == true else {
            return layout.configurationLinks(agentDetails?.persona, links: links)
        }
        switch configurationResult {
        case let .ready(snapshot):
            let summary = String(localized: .SessionDiagnostics.setupMadeOf(counts: ConfigurationWords.counts(snapshot)))
            return layout.configuration(agentDetails?.persona, summary: summary, links: links) { [weak self] in self?.openConfiguration() }
        case let .failed(failure):
            let computer = agent.computer ?? teamComputer
            return layout.configurationFailure(agentDetails?.persona, message: failure.message(computer: computer), links: links) { [weak self] in
                self?.readConfiguration(client, agent: agent)
            }
        case nil:
            return layout.configurationLinks(agentDetails?.persona, links: links)
        }
    }

    private func updateMailVisit() {
        guard visible, selectedTab == .setup, let id = route.agentID else {
            mailVisit = nil
            if mailRow != nil { mailRow = nil; invalidateRows() }
            return
        }
        guard mailVisit == nil, let visit = visitMail?(.init(id: id, name: teamAgentName)) else { return }
        mailVisit = visit
        observeMail(visit)
    }

    private func observeMail(_ visit: MailSetupVisit) {
        let row: MailPage.Row? = withObservationTracking {
            visit.driver.available ? visit.driver.turn.row : nil
        } onChange: { [weak self, weak visit] in
            Task { @MainActor in
                guard let self, let visit, self.mailVisit === visit else { return }
                self.observeMail(visit)
            }
        }
        if row != mailRow { mailRow = row; invalidateRows() }
    }

    private func updateBotLinksVisit() {
        let generation = UUID()
        botLinksObservation = generation
        guard visible, selectedTab == .setup, let id = route.agentID, let visits = botLinksVisits else {
            botLinksVisit = nil
            if botLinksRow != nil { botLinksRow = nil; invalidateRows() }
            return
        }
        let row: BotLinksRow? = withObservationTracking {
            let computer = visits.homes[id] ?? configurationTarget?()?.0.management.computerID ?? route.computerKey
            if botLinksVisit?.driver.fonso.computer.id != computer {
                botLinksVisit = computer.flatMap { BotLinksVisit(visits, fonso: id, name: teamAgentName, computer: $0) }
            }
            guard let visit = botLinksVisit, case .page(let page) = visit.driver.draw(.page) else { return nil }
            return BotLinksRow(title: page.title, count: page.count, warning: page.needsYou)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.botLinksObservation == generation else { return }
                self.updateBotLinksVisit()
            }
        }
        if row != botLinksRow { botLinksRow = row; invalidateRows() }
    }

    private func openConfiguration() {
        let currentTarget = { [weak self] in self?.configurationTarget?() }
        guard let (client, target) = currentTarget(), configurationBinding?.matches((client, target)) == true,
              case let .ready(snapshot) = configurationResult else { return }
        var agent = target
        agent.persona = agentDetails?.persona?.title
        agent.projectID = teamProjectID ?? agent.projectID
        if !agent.elsewhere, let runner = summarizerRunner() {
            agent.chat = .init(runner: runner, harness: route.harness, session: route.session)
        }
        let profile = flowProfile
        ConfigurationPage.open(.init(client: client, agent: agent, snapshot: snapshot, currentTarget: currentTarget), from: self, tint: route.tint,
                               flowZoneID: { [weak profile] in profile?.flowsTimeZone },
                               prepareFlowZone: { [weak profile] in if profile?.hasRead == false { profile?.refresh() } })
    }

    private func harnessMoveContent() -> HarnessMoveDetailsContent {
        let source = agents?.source
        let reader = source?.harnessMove
        let move = reader?.detailsMove
        var result = HarnessMoveDetailsContent(move: move,
            canStop: move?.cancellable == true && reader?.stopOffered == true && reader?.changing == false,
            canRetry: reader?.startOffered == true && reader?.changing == false, notice: reader?.stopNotice)
        let rawHarness = source?.row.residence?.harness ?? route.harness
        guard let harness = HarnessMoveWords.Harness(rawValue: rawHarness) else { return result }
        result.harness = harness.title
        if let head = agentDetails?.runnerHead ?? source?.details.runnerHead,
           head.runnerHarness == rawHarness || (head.runnerHarness == nil && head.runnerModule == harness.runner) {
            if let model = head.appliedRunnerHeadModel ?? head.runnerHeadModel {
                let id = ModelNames.id(model: model.model, provider: model.provider)
                result.model = HeadModelPresentation.modelName(provider: model.provider, model: model.model,
                                                              answer: reader?.names.answer(for: id))
                if visible, sceneState == .foregroundActive, selectedTab == .setup, let reader, namingHead == nil {
                    namingHead = Task { await reader.names.load([id]) }
                }
            }
            // OpenCode and Claude Code can always ask. From any other harness the computer has to offer a way first.
            let canAsk = [.openCode, .claudeCode].contains(harness) && head.runnerModule == harness.runner
                || reader?.moveOptions?.contains(where: \.offered) == true
            result.canStart = canAsk && head.runnerHarness == rawHarness && reader?.startOffered == true
                && move?.isOpen != true && source?.row.harnessMove == nil && source?.computerMove.isMoving != true
        }
        return result
    }

    private func perform(_ action: AgentDetailsRow.Action) {
        switch action {
        case .detailsTab(let tab): selectTab(tab)
        case .openHarnessMove:
            guard presentedViewController == nil, view.window != nil, harnessMoveContent().canStart,
                  let source = agents?.source, let value = source.row.residence?.harness,
                  let from = HarnessMoveWords.Harness(rawValue: value) else { return }
            present(HarnessMoveSheet(model: source.harnessMove, name: source.row.displayName ?? source.agentID,
                                     from: from, computer: source.holderName ?? source.linkScope.computerName
                                         ?? HiringWords.unnamedComputer), animated: true)
        case .stopHarnessMove: Task { await agents?.source.harnessMove.stop() }
        case .retryHarnessMove: Task { await agents?.source.harnessMove.retry() }
        default: break
        }
    }

    private func openComputerMove() {
        guard presentedViewController == nil, view.window != nil, let source = agents?.source, source.computerMove.canChoose else { return }
        present(ComputerMoveSheet(model: source.computerMove, creature: source.creature, now: now), animated: true)
    }

    /// The Runs on card's New plan row opens the same sheet as the chat's
    /// creature panel, for the plan the computer serving this Alfonso reports.
    private func openNextPlan() {
        guard presentedViewController == nil, view.window != nil, let source = agents?.source,
              source.nextPlan.rowValue != nil else { return }
        present(NextPlanSheet(model: source.nextPlan), animated: true)
    }

    private func goBack() {
        if let navigator { navigator.close() }
        else if let navigationController, navigationController.viewControllers.count > 1 { navigationController.popViewController(animated: true) }
        else { dismiss(animated: true) }
    }

    private func updateReading() {
        updateSummarizerReading()
        updateColdHeadRead()
        if readPresentation?.isDenied == true {
            readingEarlier?.cancel()
            reading?.cancel()
            reading = nil
            return
        }
        guard selectedTab == .context, visible, sceneState == .foregroundActive, let steps, let context else {
            readingEarlier?.cancel()
            reading?.cancel()
            reading = nil
            return
        }
        guard reading == nil else { return }
        reading = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await steps.run() }
                group.addTask { await context.run() }
            }
        }
    }

    private func loadEarlierIfNearEnd() {
        guard content?.earlierPageState == .idle, steps?.earlierPageState == .idle,
              list.bounds.height > 0, list.contentSize.height > 0,
              list.contentOffset.y + list.bounds.height >= list.contentSize.height - 60 else { return }
        loadEarlier()
    }

    private func loadEarlier() {
        guard selectedTab == .context, visible, sceneState == .foregroundActive,
              readPresentation?.isDenied != true, let steps, steps.canLoadEarlier, readingEarlier == nil else { return }
        readingEarlier = Task { [weak self] in
            await steps.loadEarlier()
            self?.readingEarlier = nil
            self?.viewIfLoaded?.setNeedsLayout()
        }
    }

    private func updateSummarizerReading() {
        let reference: MagicContextReads.SessionReference?
        if selectedTab == .context, visible, sceneState == .foregroundActive,
           readPresentation?.isDenied != true, let runner = summarizerRunner() {
            reference = .init(runner: runner, harness: route.harness, session: route.session)
        } else {
            reference = nil
        }
        summarizerReads?.show(reference)
    }

    /// The chat keeps its watch while Details covers it. If the person went
    /// straight to Details, the chat may not have read its fallback model yet.
    private func updateColdHeadRead() {
        guard visible, sceneState == .foregroundActive, let reader = coldHeadReader,
              reader.lifetime.permitsReads, let readPresentation, !readPresentation.isDenied else {
            readingColdHead?.cancel()
            readingColdHead = nil
            return
        }
        guard readingColdHead == nil, readPresentation.headRevision == 0 else { return }
        let route = self.route
        readingColdHead = Task {
            await reader.readInitialFallback(harness: route.harness, session: route.session)
        }
    }

    func refresh() {
        if selectedTab == .setup, readingAgent != nil, let agents, readResidence != agents.source.row.residence {
            agentDetails = nil
            updateAgentReading()
        }
        let tabs = withObservationTracking {
            let team = agents.map { DetailsTeam(current: $0.source.row, details: agentDetails, fleet: $0.fleet, purposes: hirePurposes) }
            let computer = agents?.source.computerName ?? agents?.source.linkScope.computerName
            return (team, harnessMoveContent(), computer, agents?.source.row.quiet, agents?.source.quietNotices,
                    agents?.source.teamQuietMarks, nextPlan: agents?.source.nextPlan.rowValue, project: teamProject,
                    computerMove: agents.map { ComputerMoveDetailsContent($0.source.computerMove, creature: $0.source.creature) })
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        if team != tabs.0 || setup != tabs.1 || teamComputer != tabs.2 || quietContent != tabs.3
            || quietNotices != tabs.4 || quietMarks != tabs.5 || nextPlanValue != tabs.nextPlan || renderedProject != tabs.project
            || computerMove != tabs.computerMove ?? .init() {
            team = tabs.0
            setup = tabs.1
            teamComputer = tabs.2
            quietContent = tabs.3
            quietNotices = tabs.4
            quietMarks = tabs.5
            nextPlanValue = tabs.nextPlan
            renderedProject = tabs.project
            computerMove = tabs.computerMove ?? .init()
            invalidateRows()
        }
        let next = withObservationTracking {
            if readPresentation?.isDenied == true {
                return Content(chatNotReadable: true, state: nil, steps: [], breakdown: .loading, reasons: [:],
                               chatRefusal: readPresentation?.refusal)
            }
            let rows = steps?.steps ?? []
            return Content(chatNotReadable: false, state: steps?.state, steps: rows, breakdown: context?.breakdown ?? .loading,
                           reasons: context?.reasonsUnavailable == false ? context?.reasons ?? [:] : [:],
                           contextSize: SessionDiagnosticsPresentation.contextSize(rows, fallback: steps?.latestPrompt),
                           hasEarlierSteps: steps?.hasEarlierSteps == true, earlierPageState: steps?.earlierPageState ?? .idle,
                           summarizer: summarizer.flatMap { SummarizerPresentation(value: $0).progress(in: .details) },
                           fallback: readPresentation?.fallback?.words(names: agents?.source.harnessMove.names),
                           breakdownReason: context?.reason)
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        updateSummarizerReading()
        if next.chatNotReadable {
            updateReading()
            if selectedTab == .context {
                readingAgent?.cancel()
                readingAgent = nil
            }
            observedSteps = nil
        } else if observedSteps != next.steps {
            observedSteps = next.steps
            context?.noteSteps(next.steps)
        }
        guard content != next else { return }
        content = next
        invalidateRows()
    }

    private var quietContent: AgentQuiet?
    private var quietNotices: [AgentQuiet.Kind: String]?
    private var quietMarks: [String: QuietMark]?

    private func openQuiet(_ kind: AgentQuiet.Kind) {
        guard presentedViewController == nil, view.window != nil, let source = agents?.source,
              !source.quietChangeInFlight else { return }
        present(AgentQuietSheet(kind: kind, name: route.agentName, creature: source.creature, state: source.row.quiet[kind],
                                category: view.traitCollection.preferredContentSizeCategory, now: now) { [weak source] change in
            Task { await source?.changeQuiet(change) }
        }, animated: true)
    }

    override func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {
        guard let content else { return }
        let side = AgentDetailsLayout.horizontalInset
        let inner = max(1, width - 2 * side)
        let scale = max(1, traitCollection.displayScale)
        var rows: [ChatSideRow] = []
        func gap(_ height: CGFloat) { rows.append(.init(id: "gap-\(rows.count)", height: height, makeView: { UIView() })) }
        func insert(_ id: String, height: CGFloat, make: @escaping () -> UIView) {
            rows.append(.init(id: id, height: height) {
                let wrapper = UIView()
                let child = make()
                child.frame = CGRect(x: side, y: 0, width: inner, height: height)
                wrapper.addSubview(child)
                return wrapper
            })
        }
        func notice(_ message: String) {
            let text = ChatSideText(text: message, font: .systemFont(ofSize: 15), color: AgentPagePalette.UIColors.inkSoft)
            insert("notice", height: 40 + text.size(inner).height) {
                let view = UIView()
                text.add(to: view, x: 0, y: 40, width: inner, alignment: .center)
                return view
            }
        }
        func box(_ id: String, _ box: MenuBox) {
            insert(id, height: box.size.height, make: box.make)
        }
        func drawing(_ row: AgentDetailsRow) {
            insert(row.id == .tabs ? "tabs" : "\(row.id)", height: row.bodyHeight + row.after) { [weak self] in
                guard let self else { return UIView() }
                let cell = AgentDetailsCell(frame: CGRect(x: 0, y: 0, width: inner, height: row.bodyHeight + row.after))
                cell.configure(row, tint: route.tint, scope: linkScope, now: now(), openNote: { _ in },
                               perform: { [weak self] in self?.perform($0) })
                return cell
            }
        }
        func section(_ title: String) {
            let text = ChatSideText(text: title.inCapitals, font: PaperText.font(12, weight: .bold, design: .rounded),
                                    color: AgentPagePalette.UIColors.inkSoft, tracking: 1.1)
            insert(title, height: text.size(inner - 4).height) {
                let view = UIView()
                text.add(to: view, x: 2, y: 0, width: inner - 4)
                return view
            }
            gap(8)
        }
        let title = ChatSideText(text: route.agentName, font: PaperText.font(24, weight: .semibold, design: .rounded))
        let headModel = (agentDetails?.runnerHead ?? agents?.source.details.runnerHead).flatMap { $0.appliedRunnerHeadModel ?? $0.runnerHeadModel }
        let modelLine = headModel.map { model in
            let id = ModelNames.id(model: model.model, provider: model.provider)
            return ModelNames.detailsLabel(model: model.model, provider: model.provider, answer: agents?.source.harnessMove.names.answer(for: id))
        }
        let model = modelLine.map { ChatSideText(text: $0, font: DiagnosticsRowStyle.meta, color: AgentPagePalette.UIColors.inkFaint, wraps: false) }
        let standby = content.fallback.map { ChatSideText(text: $0.line, font: DiagnosticsRowStyle.meta, color: PaperPalette.warning) }
        let titleHeight = title.size(inner - 4).height
        let planBottom = titleHeight + (model.map { $0.size(inner - 4).height + 4 } ?? 0)
        insert("header", height: planBottom + (standby.map { $0.size(inner - 4).height + 4 } ?? 0)) {
            let view = UIView()
            title.add(to: view, x: 2, y: 0, width: inner - 4)
            model?.add(to: view, x: 2, y: titleHeight + 4, width: inner - 4)
            standby?.add(to: view, x: 2, y: planBottom + 4, width: inner - 4)
            return view
        }
        gap(22)
        var tabRow = AgentDetailsRowPreparer.tabRow(tabs.map { ($0.title, nil, $0 == selectedTab, .detailsTab($0)) },
                                                    width: inner, scale: scale)
        tabRow.before = 0
        tabRow.after = 0
        drawing(tabRow)
        gap(22)

        let layout = DetailsTabRows(width: inner, category: category, scale: scale)
        if selectedTab != .context, agentReadFailed {
            let note = MenuBox.text(AgentDetailsPage.readFailureMessage, PaperText.font(.caption1, category: category),
                                    PaperPalette.inkSoft, width: inner)
            box("agent-details-failure", note)
            gap(12)
        }
        switch selectedTab {
        case .team:
            if openProject != nil, let project = renderedProject,
               teamProjectID == project.id, CatalogJSON.isNotBlank(project.id) {
                box("project", layout.project(DetailsTeam.text(project.name)) { [weak self] in
                    guard let self, let project = teamProject, teamProjectID == project.id else { return }
                    openProject?(.init(computerKey: route.computerKey, agentID: route.agentID, projectID: project.id,
                                       name: DetailsTeam.text(project.name), roots: project.roots ?? [], members: team?.project ?? []))
                })
                gap(16)
            }
            if let team, let agents {
                let known = Set(agents.fleet.map(\.id)).union([agents.source.agentID])
                var marks = quietMarks ?? Dictionary(agents.fleet.compactMap { row in
                    QuietMark(row.quiet).map { (row.id, $0) }
                }, uniquingKeysWith: { first, _ in first })
                marks[agents.source.agentID] = QuietMark(agents.source.row.quiet)
                for (id, row) in layout.team(team, computerName: teamComputer, face: agents.face, open: { [weak self] id in
                    guard known.contains(id), self?.openAlfonso != nil else { return nil }
                    return { [weak self] in self?.openAlfonso?(id) }
                }, projectAction: team.projectHeadID.flatMap { projectLastRow?($0) },
                   reportsAction: team.isWorkspaceHead ? reportsLastRow?(agents.source.agentID) : nil, marks: marks) {
                    box(id, row)
                }
            }
            list.replace(with: rows)
            return
        case .setup:
            if let move = layout.computerMove(computerMove, stop: { [weak self] in
                Task { await self?.agents?.source.computerMove.stop() }
            }) {
                box("computer-move", move)
                gap(22)
            }
            let computer = computerMove.computer.map { name in
                ComputerMoveRows(name: name, canMove: computerMove.canMove) { [weak self] in self?.openComputerMove() }
            }
            if let runsOn = layout.setup(setup, computer: computer, nextPlan: nextPlanValue, open: { [weak self] in self?.perform(.openHarnessMove) },
                                         openPlan: { [weak self] in self?.openNextPlan() }) {
                box("runs-on", runsOn)
            }
            if let madeOf = configurationCard(layout) { box("made-of", madeOf) }
            updateMoveLayout(width: inner, category: category, scale: scale)
            if !moveRows.isEmpty { gap(22) }
            for row in moveRows { drawing(row) }
            if let quietContent {
                if !rows.isEmpty { gap(22) }
                box("quiet", layout.quietCard(quietContent, name: route.agentName, refusals: quietNotices ?? [:]) { [weak self] in
                    self?.openQuiet($0)
                })
            }
            list.replace(with: rows)
            return
        case .context:
            break
        }
        if content.chatNotReadable {
            if let trouble = content.chatRefusal?.trouble(on: computerName) {
                box("notice", TroubleView.box(trouble, look: .line(.subheadline, AgentPagePalette.UIColors.inkSoft, isCentered: true),
                                              width: inner, category: category).inset(top: 40))
            } else {
                notice(ChatLoadProblem.chatNotReadable.sentence(computerName: nil))
            }
            list.replace(with: rows)
            #if DEBUG
            onRefusalRowsPlacedForTesting?()
            #endif
            return
        }
        if let fallback = content.fallback {
            let note = MenuBox.text(fallback.explanation, PaperText.font(.subheadline, category: category),
                                    PaperPalette.warning, width: inner - 28)
                .inset(x: 14, top: 12, bottom: 12, width: inner)
                .card(MenuFurnitureLayout.edge(0, radius: 16, fill: PaperPalette.amberWash, shadow: false))
            box("model-fallback", note)
            gap(20)
        }
        func contextCard() {
            section(String(localized: .SessionDiagnostics.contextHeading))
            let layout = SessionContextCard.Layout(breakdown: content.breakdown, providerTotal: content.contextSize?.tokens,
                                                   providerTotalIsEstimate: content.contextSize?.estimated == true, summarizer: content.summarizer,
                                                   reason: content.breakdownReason?.trouble(on: computerName))
            insert("breakdown", height: layout.height(width: inner)) {
                SessionContextCard(layout: layout)
            }
        }
        switch content.state {
        case nil:
            notice(String(localized: .SessionDiagnostics.contextNotPaired(computer: stepsComputer)))
        case .loading:
            insert("loading", height: 60 + DiagnosticsRowStyle.spinnerHeight) {
                let view = UIView()
                DiagnosticsRowStyle.loading(String(localized: .SessionDiagnostics.contextStepsReading), font: DiagnosticsRowStyle.meta, into: view, y: 60, width: inner, centered: true)
                return view
            }
        case let .unavailable(reason):
            contextCard()
            gap(22)
            notice(Self.unavailableText(reason, computer: stepsComputer))
        case .failed:
            contextCard()
            gap(22)
            notice(String(localized: .SessionDiagnostics.contextStepsNotRead))
        case .ready:
            contextCard()
            gap(22)
            section(String(localized: .SessionDiagnostics.contextCache))
            insert("summary", height: SessionCacheSummary.height) { SessionCacheSummary(steps: content.steps) }
            let noteFont = PaperText.font(.caption1, category: category)
            if let window = SessionDiagnosticsPresentation.cacheWindow(count: content.steps.count, hasEarlierSteps: content.hasEarlierSteps) {
                box("cache-window", MenuBox.text(window, noteFont, PaperPalette.inkSoft, width: inner, alignment: .center)
                    .inset(top: 6, width: inner, centered: true))
            }
            let tail: [ChatSideRow]
            switch content.earlierPageState {
            case .idle:
                tail = []
            case .loading, .failed:
                let loading = content.earlierPageState == .loading
                let note = MenuBox.text(loading ? String(localized: .SessionDiagnostics.contextEarlierReading) : String(localized: .SessionDiagnostics.contextEarlierNotRead),
                                        noteFont, PaperPalette.inkSoft, width: inner, alignment: .center)
                let retry = MenuBox.text(String(localized: .SessionDiagnostics.tryAgain), noteFont, PaperPalette.info, width: inner, alignment: .center)
                    .inset(top: 15, bottom: 15, width: inner, centered: true)
                    .action(String(localized: .SessionDiagnostics.tryAgain)) { [weak self] in self?.loadEarlier() }
                let footer = MenuBox.column(loading ? [note] : [note, retry], gap: 0, centered: true, width: inner).inset(top: 12)
                tail = [ChatSideRow(id: "earlier-steps", height: footer.size.height) {
                    let wrapper = UIView()
                    let child = footer.make()
                    child.frame = CGRect(x: side, y: 0, width: inner, height: footer.size.height)
                    wrapper.addSubview(child)
                    return wrapper
                }]
            }
            if !content.steps.isEmpty {
                gap(22)
                section(String(localized: .SessionDiagnostics.contextSteps))
                let ordered = SessionDiagnosticsPresentation.newestFirst(content.steps)
                let instant = now()
                let reasons = content.reasons
                let scale = ChatSideText.displayScale
                let hairline = DiagnosticsRowStyle.hairline
                placeMeasuredRows(before: rows, inputs: Array(ordered.enumerated()), after: tail,
                                  id: { Self.stepRowID($0.element) }, estimate: 76,
                                  measurement: .detached { item in
                    let layout = SessionStepRow.Layout(step: item.element, reason: item.element.viewVersion.flatMap { reasons[$0] }, now: instant)
                    let height = layout.height(width: inner, scale: scale) + (item.offset == 0 ? 0 : hairline)
                    return (layout, height)
                }, draw: { item, measured in
                    let (layout, height) = measured
                    return ChatSideRow(id: Self.stepRowID(item.element), height: height) {
                        let wrapper = UIView()
                        let child = SessionStepsCard.row(layout, first: item.offset == 0, last: item.offset == ordered.count - 1)
                        child.frame = CGRect(x: side, y: 0, width: inner, height: height)
                        wrapper.addSubview(child)
                        return wrapper
                    }
                })
                return
            }
            rows += tail
        }
        list.replace(with: rows)
    }

    private static func stepRowID(_ step: CacheStepRow) -> String {
        "step-\(step.harness.utf8.count):\(step.harness)\(step.stepRef)"
    }

    private func updateMoveLayout(width: CGFloat, category: UIContentSizeCategory, scale: CGFloat) {
        let layout = MoveLayout(content: setup, width: width, scale: scale, category: category.rawValue)
        guard layout != moveLayout else { return }
        moveLayout = layout
        preparingMove?.cancel()
        guard setup.move != nil else {
            moveRows = []
            #if DEBUG
            preparedHarnessMove = nil
            #endif
            return
        }
        let name = route.agentName
        let instant = now()
        preparingMove = Task { [weak self, rowPreparer] in
            let rows = await rowPreparer.prepareHarnessMove(layout.content, name: name, width: width,
                                                            textSize: layout.category, scale: scale, now: instant)
            guard !Task.isCancelled else { return }
            self?.moveRows = rows
            #if DEBUG
            self?.preparedHarnessMove = layout.content.move
            #endif
            self?.invalidateRows()
        }
    }

    static func unavailableText(_ reason: SessionCacheSteps.UnavailableReason, computer: String) -> String {
        switch reason {
        case .notPermitted: String(localized: .SessionDiagnostics.contextNotShared(computer: computer))
        case .cannotFilterBySession: String(localized: .SessionDiagnostics.contextCannotFilter(computer: computer))
        case .notOffered: String(localized: .SessionDiagnostics.contextNotKept(computer: computer))
        }
    }
}

/// Tabs draw with the Alfonso page's content cell but never open text links.
private struct NoDetailsLinks: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }
}
