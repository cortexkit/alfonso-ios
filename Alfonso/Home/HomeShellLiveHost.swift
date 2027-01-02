import UIKit
import OSLog
import AvatarKit
import SignedKit
import SubcChatAskSupport

/// Native owner of the live home shell. It preserves the representable's
/// coordinator, phone/iPad choice, selection restore, and teardown without a
/// SwiftUI controller between the shell and its navigation controller.
@MainActor
final class HomeShellLiveController {
    let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let sleep: @MainActor (Duration) async -> Void
    private let push: (AskRoute) -> Void
    private let pushConsent: (ElicitationRoute) -> Void
    private let openBoardNote: (BoardNoteZoomSource) -> Void
    private let pushRoom: (RoomRoute) -> Void
    private let pushTranscript: (WorkTranscriptRoute) -> Void
    private let pushGraph: (WorkGraphRoute) -> Void
    private let pushDetails: (DetailsRoute) -> Void
    private let pushPeerThread: (PeerThreadRoute) -> Void
    private let pushVoiceCall: (VoiceCallRoute) -> Void
    private let openMenuDestination: (MenuDrawerViewController.Destination) -> Void
    /// Where a button beside a sentence leads.
    private let openPlace: (TroublePlace) -> Void
    private let attentionList: AttentionModel
    private let computersList: ComputersModel
    private let permissionsFleet: PermissionsFleetContext
    private let userProfile: UserProfileStore?
    private let pushComputer: (ComputerRoute) -> Void
    private let pushComputerUpdates: () -> Void
    private let openAddComputer: () -> Void
    private let agentMessageLink: PendingLink<AgentMessageRoute>?
    private let agentCallLink: PendingLink<String>?
    private let revealCallHome: () -> Void
    private var sceneState: UIScene.ActivationState
    private weak var flowsPage: FlowsPage?
    private weak var quotasPage: QuotasPage?
    private var computerNameUpdates: Task<Void, Never>?

    isolated deinit { computerNameUpdates?.cancel() }

    private(set) lazy var coordinator = makeCoordinator()
    private(set) lazy var container = makeContainer()

    init(
        environment: AppEnvironment,
        activity: UserActivityMonitor,
        sceneState: UIScene.ActivationState,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        push: @escaping (AskRoute) -> Void,
        pushConsent: @escaping (ElicitationRoute) -> Void,
        openBoardNote: @escaping (BoardNoteZoomSource) -> Void,
        pushRoom: @escaping (RoomRoute) -> Void,
        pushTranscript: @escaping (WorkTranscriptRoute) -> Void,
        pushGraph: @escaping (WorkGraphRoute) -> Void,
        pushDetails: @escaping (DetailsRoute) -> Void,
        pushPeerThread: @escaping (PeerThreadRoute) -> Void,
        pushVoiceCall: @escaping (VoiceCallRoute) -> Void = { _ in },
        openMenuDestination: @escaping (MenuDrawerViewController.Destination) -> Void,
        openPlace: @escaping (TroublePlace) -> Void,
        attentionList: AttentionModel,
        computersList: ComputersModel,
        permissionsFleet: PermissionsFleetContext,
        userProfile: UserProfileStore? = nil,
        pushComputer: @escaping (ComputerRoute) -> Void,
        pushComputerUpdates: @escaping () -> Void = {},
        openAddComputer: @escaping () -> Void,
        agentMessageLink: PendingLink<AgentMessageRoute>?,
        agentCallLink: PendingLink<String>?,
        revealCallHome: @escaping () -> Void
    ) {
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        self.sleep = sleep
        self.push = push
        self.pushConsent = pushConsent
        self.openBoardNote = openBoardNote
        self.pushRoom = pushRoom
        self.pushTranscript = pushTranscript
        self.pushGraph = pushGraph
        self.pushDetails = pushDetails
        self.pushPeerThread = pushPeerThread
        self.pushVoiceCall = pushVoiceCall
        self.openMenuDestination = openMenuDestination
        self.openPlace = openPlace
        self.attentionList = attentionList
        self.computersList = computersList
        self.permissionsFleet = permissionsFleet
        self.userProfile = userProfile
        self.pushComputer = pushComputer
        self.pushComputerUpdates = pushComputerUpdates
        self.openAddComputer = openAddComputer
        self.agentMessageLink = agentMessageLink
        self.agentCallLink = agentCallLink
        self.revealCallHome = revealCallHome
    }

    private func makeCoordinator() -> HomeShellLiveCoordinator {
        let projects = environment.projects
        let coordinator = HomeShellLiveCoordinator(
            client: environment.managementClient,
            fleetClients: environment.computerClients.map(\.client),
            computerNames: environment.computerClients.map(\.computer.name),
            push: push,
            pushConsent: pushConsent,
            pushTranscript: pushTranscript,
            pushGraph: pushGraph,
            pushDetails: pushDetails,
            pushPeerThread: pushPeerThread,
            pushVoiceCall: pushVoiceCall,
            openBoardNote: openBoardNote,
            openMenuDestination: openMenuDestination,
            openPlace: openPlace,
            attention: { (projects.pendingAsks, projects.elicitations.pending) },
            unreadable: { (projects.unreadableAsks, projects.elicitations.unreadable) },
            asksStale: { projects.askEngine.staleAskLists },
            approvalsStale: { projects.elicitations.staleComputers },
            approvalFacts: { projects.elicitations.glanceFacts(computerNames: $0, directory: $1) },
            attentionList: attentionList,
            computersList: computersList,
            refreshAttention: { _ = await projects.refresh() },
            runAttentionWatches: {
                async let cards: Void = projects.elicitations.runWatches()
                async let asks: Void = projects.askEngine.runWatches()
                _ = await (cards, asks)
            },
            retryAttentionWatches: {
                projects.elicitations.retryWatches()
                projects.askEngine.retryWatches()
            },
            accountEmails: environment.accountEmails,
            toasts: environment.toasts,
            fleet: environment.fleet,
            fleetCache: .standard,
            filterStore: FleetFilterStore(defaults: AppStores.current.settings),
            shareTargets: environment.computerClients.isEmpty ? nil : .shared,
            sleep: sleep,
            activity: activity,
            failedTurnsSeen: AppStores.current.failedTurnsSeen,
            callableFonsos: AppStores.current.callableFonsos)
        coordinator.updateComputerDisplayNames(environment.computerDisplayNames)
        computerNameUpdates = Task { [weak coordinator, environment] in
            let changes = Observations { @MainActor in environment.computerDisplayNames }
            for await names in changes {
                guard !Task.isCancelled, let coordinator else { break }
                coordinator.updateComputerDisplayNames(names)
            }
        }
        permissionsFleet.publish([:])
        coordinator.permissionsFleet = permissionsFleet
        let mailAccount = environment.connections.accountVisit
        coordinator.mailFleet = { [weak environment] names, homes, complete in
            guard let environment, environment.connections.accountVisit === mailAccount else { return }
            environment.mails?.fleet(names, homes: homes, complete: complete)
            environment.botLinks?.fleet(homes)
        }
        coordinator.pages = environment.pages
        if let userProfile { coordinator.userProfile = userProfile }
        coordinator.wakeRoomTitle = { [weak environment] in environment?.heldRoomTitle($0) }
        coordinator.requestWakeRoomList = { [weak environment] in
            environment?.rooms.requestWakeRoomListIfNeeded(computerID: $0)
        }
        coordinator.pushWakeRoom = pushRoom
        coordinator.transcriptAskEngine = projects.askEngine
        environment.avatarStageAgentIDs = { [weak coordinator] in coordinator?.avatarStageAgentIDs ?? [] }
        ReviewServices.shared.findHolders { [weak coordinator] agent, refusedBy in
            await coordinator?.reviewHolder(of: agent, refusedBy: refusedBy)
        }
        return coordinator
    }

    private func makeContainer() -> HomeShellContainerViewController {
        let coordinator = coordinator
        let attentionList = attentionList
        let push = push
        let container = HomeShellContainerViewController(
            makePhone: { HomeViewController(pageProvider: coordinator) },
            makePad: {
                PadShellViewController(pageProvider: coordinator, attention: attentionList, openAsk: push)
            },
            configure: { [weak self] controller, selection in
                guard let self else { return }
                controller.onPresenceChatChanged = { [weak environment, weak coordinator] in
                    environment?.presence.setChat(agentID: $0)
                    coordinator?.setHarnessMoveChat($0)
                }
                controller.makeSectionPage = { [weak self, weak controller] section in
                    guard let self else { return nil }
                    switch section {
                    case .computers:
                        return ComputersController(model: computersList, attention: attentionList, open: pushComputer,
                                                   addComputer: environment.pages.account ? openAddComputer : nil,
                                                   versions: environment.computerVersions(for: computersList),
                                                   openUpdates: pushComputerUpdates)
                    case .flows:
                        if let userProfile, !userProfile.hasRead { userProfile.refresh() }
                        let page = FlowsPage(model: environment.flows, agents: coordinator.flowAgentChoices(), sceneState: sceneState,
                                             zoneID: { [weak userProfile] in userProfile?.flowsTimeZone })
                        page.configurationTarget = { [weak coordinator] id, computer in
                            coordinator?.configurationTarget(for: id, relativeTo: computer)
                        }
                        page.openPlace = { [weak self] in self?.openPlace($0) }
                        flowsPage = page
                        return page
                    case .quotas:
                        let page = QuotasPage(model: environment.quotas, sceneState: sceneState)
                        if environment.pages.menu.contains(.budgets) {
                            page.openBudgets = { [weak self] in self?.openMenuDestination(.budgets) }
                        }
                        page.openPlace = { [weak self] in self?.openPlace($0) }
                        quotasPage = page
                        return page
                    case .rooms:
                        return RoomsListController(
                            model: environment.rooms, sceneState: sceneState,
                            onAddActionChanged: { [weak controller] action in
                                guard controller?.section == .rooms else { return }
                                controller?.setSectionAddAction(action)
                            }, creationCandidates: { [weak coordinator] computer in
                                coordinator?.roomCreationCandidates(computer: computer) ?? []
                            }, openRoom: pushRoom)
                    case .alfonsos:
                        return nil
                    }
                }
                coordinator.attach(to: controller, restoring: selection)
            })
        container.navigationItem.title = String(localized: .Home.homeTitle)
        coordinator.setSceneState(sceneState)
        coordinator.watchAgentMessageLinks(agentMessageLink)
        coordinator.watchAgentCalls(agentCallLink, revealHome: revealCallHome)
        return container
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        flowsPage?.setSceneState(state)
        quotasPage?.setSceneState(state)
        coordinator.setSceneState(state)
    }

    func dismantle() {
        computerNameUpdates?.cancel()
        computerNameUpdates = nil
        container.shell?.onPresenceChatChanged?(nil)
        container.shell?.onPresenceChatChanged = nil
        coordinator.stopPolling()
        coordinator.stopWatches()
        coordinator.releaseToasts()
        coordinator.watchAgentMessageLinks(nil)
        coordinator.watchAgentCalls(nil)
        container.shell?.onVisibilityChanged = nil
    }
}

/// Owns the poll loop and the fold from wire snapshots to shell inputs.
@MainActor
final class HomeShellLiveCoordinator: HomePageProviding {
    let budgetNames = BudgetNames()
    private weak var watchedHarnessMoveChat: HarnessMoveModel?
    private var harnessMoveChatID: String?
    var permissionsFleet: PermissionsFleetContext?
    var mailFleet: (([SignedKit.MailPage.Fonso], [String: String], Bool) -> Void)?
    var userProfile = UserProfileStore(computers: { [] })
    var pages = AppPages.all
    lazy var chatLevelStores = ChatLevelWiring.Stores.shared
    /// Every paired computer's client, in the saved order.
    private let computers: [any ManagementClient]
    /// The computer running each agent, as an index into `computers`, from the
    /// latest fleet poll. An agent's board and chat are read from it.
    private var holders: [String: Int] = [:]
    private let projectVisits = NSMapTable<CatalogProjectModel, NSString>.weakToStrongObjects()
    private enum DirectoryChat: Sendable {
        case loading(Task<Void, Never>)
        case answered(DirectoryChatSession?)
    }
    private var directoryChats: [String: DirectoryChat] = [:]
    private struct FleetChatAddress: Equatable {
        let computer: Int
        let harness: String?
        let session: String?
    }
    private var fleetChats: [String: FleetChatAddress] = [:]
    private var adoptedFleetChats: [String: FleetChatAddress] = [:]
    private var fleetGenerations: [String: Int] = [:]
    private var fleetHeadLookups: [String: Task<Void, Never>] = [:]
    private var fleetHeadAnswers: [String: (generation: Int, head: DirectoryChatSession?)] = [:]
    private var moveChatHeads: [String: (address: FleetChatAddress, head: DirectoryChatSession)] = [:]
    private static let chatLog = Logger(subsystem: "io.cortexkit.alfonso", category: "home-chat")
    var logMultipleHeadChats: (Int) -> Void = { count in
        HomeShellLiveCoordinator.chatLog.warning("Entorhinal returned \(count) open head chats; using the first")
    }
    var directoryChatLookupCount: Int {
        directoryChats.values.count { if case .loading = $0 { true } else { false } }
    }
    private var sessionRoutes: [String: SessionRouteBinding] = [:]
    private var sessionRouteLookups: [String: Task<Void, Never>] = [:]
    private var movedLocationLookups: Set<String> = []
    /// Counts session-route lookups until their outcomes have been adopted.
    var sessionRouteLookupCount: Int { sessionRouteLookups.count }
    private let routeRegistry: SessionRouteRegistry
    private var mountedChatAgentID: String?
    private var justVerifiedMount: String?
    private var reverifyRoutesOnAdoption = false
    private let loader: AgentFleetAvatarLoader
    private var reachabilityTasks: [String: Task<Void, Never>] = [:]
    fileprivate var avatarStageAgentIDs: [String] { loader.heldAgentIDs }
    private let push: (AskRoute) -> Void
    private let pushConsent: (ElicitationRoute) -> Void
    private let pushTranscript: (WorkTranscriptRoute) -> Void
    private let pushGraph: (WorkGraphRoute) -> Void
    private let pushDetails: (DetailsRoute) -> Void
    private let pushPeerThread: (PeerThreadRoute) -> Void
    private let pushVoiceCall: (VoiceCallRoute) -> Void
    var pushWakeRoom: ((RoomRoute) -> Void)?
    weak var transcriptAskEngine: AskListViewModel?
    var wakeRoomTitle: ((String) -> String?)?
    var requestWakeRoomList: ((String?) -> Void)?
    /// Which links in chats open; see `ChatLinks`.
    private let chatLinks: ChatLinks
    private let openBoardNote: ((BoardNoteZoomSource) -> Void)?
    private let openMenuDestination: (MenuDrawerViewController.Destination) -> Void
    /// Where a button beside a sentence leads.
    private let openPlace: (TroublePlace) -> Void
    /// Keeps the email in the menu's footer current. Nil, as in tests and
    /// fixtures, leaves the footer to the email stored on the phone.
    private let accountEmails: AccountEmailRefresher?
    /// The app's notices, which this screen holds back while a drawer is
    /// open.
    private let toasts: ToastCenter?
    /// What waits on the reader: pending asks and consent cards.
    ///
    /// Read from the fleet model rather than fetched here. That model reads
    /// every paired computer's asks and consent cards and keeps both lists
    /// current for the lock screen anyway, so fetching them again here would
    /// double the traffic, and a second reader would have to merge the
    /// computers' lists in the same way.
    private let attention: @MainActor () -> (asks: [AskRequest], consents: [ElicitationRecord])
    /// The pending asks and consent cards this app couldn't read, from the
    /// same reads. Each still waits on the reader, so each is shown and
    /// counted like a readable one: in the bell's list, and an ask also on
    /// the page of the agent salvaged from it.
    private let unreadable: @MainActor () -> (asks: [UnreadableAskRow], consents: [UnreadableElicitationRow])
    /// The computers, as indexes into `computers`, whose asks list has failed
    /// `AskListViewModel.staleAfterFailedReads` reads in a row, each mapped to
    /// whether it was ever read successfully (`AskListViewModel.staleAskLists`,
    /// whose engine reads the same computers in the same order).
    private let asksStale: @MainActor () -> [Int: Bool]
    /// The computers, as indexes into `computers`, whose approval-card list
    /// has failed three reads in a row, each mapped to whether it was ever
    /// read (`ElicitationStore.staleComputers`, whose store reads the same
    /// computers in the same order).
    private let approvalsStale: @MainActor () -> [Int: Bool]
    private let approvalFacts: (@MainActor ([String], AgentCreatureDirectory) -> [Int: ApprovalGlance.Facts])?
    private let approvalGlances = ApprovalGlanceCache()
    /// What the title row's bell opens, refreshed on every poll.
    let attentionList: AttentionModel
    /// The paired computers and how each is doing, for the Computers page,
    /// refreshed on every poll.
    let computersList: ComputersModel
    /// Reads the asks and approval cards again, for the list's Try again.
    private let refreshAttention: @MainActor () async -> Void
    /// Keeps the approval cards' watches open while it runs, and lets a watch
    /// that went back to polling try again.
    private let runAttentionWatches: @MainActor () async -> Void
    private let retryAttentionWatches: @MainActor () -> Void
    /// When each computer, as an index into `computers`, last answered the
    /// agent-list poll, so an agent page whose computer stops can say since
    /// when.
    private var lastAnswered: [Int: Date] = [:]
    /// Keeps the bell in step with the attention list; see `attach`.
    private var attentionWatch: Task<Void, Never>?
    private var agentMessageLink: PendingLink<AgentMessageRoute>?
    private var agentMessageWatch: Task<Void, Never>?
    /// The message a tapped notification opened its chat for, while that chat
    /// still waits to learn which service reads it. Dropped when the reader
    /// leaves the chat.
    private var messageAwaitingRoute: AgentMessageRoute?
    private var agentCallLink: PendingLink<String>?
    private var agentCallWatch: Task<Void, Never>?
    private var agentCallStart: Task<Void, Never>?
    private var revealCallHome: (() -> Void)?
    private let callableFonsos: CallableFonsos?
    #if DEBUG
    var observesExternalLinksForTesting: Bool { agentMessageWatch != nil && agentCallWatch != nil }
    var hasExternalLinksForTesting: Bool { agentMessageLink != nil || agentCallLink != nil }
    var isPollingForTesting: Bool { pollTask != nil }
    func creatureMoodForTesting(_ agentID: String) -> Mood? { creatureMoods[agentID] }
    var isWatchingForTesting: Bool { watchTask != nil }
    #endif
    private var hasPolledFleet = false
    private var drawerCovers = false
    /// Keeps the agents' pages, the dock and the bell's list in step with the
    /// stores' asks and approval cards between fleet polls; see `attach`.
    private var attentionSources: Task<Void, Never>?
    /// Fleet adoptions running now (`adoptFleetRows`). `adoptAttention` skips
    /// its update while one runs, because that adoption reads the stores
    /// again once it has prepared the agents' creatures.
    private var fleetAdoptionsInProgress = 0
    /// Each agent's page data, refreshed on every fleet poll so a page is
    /// already current when the dock settles on its agent. Kept for every
    /// agent, like the agent pages built from it, because scrubbing the dock
    /// shows them all.
    private var pageSources: [String: AgentPageSource] = [:]
    private weak var controller: (any HomeShell)?
    private var hasAttached = false
    private var presentedFleet: [DockItem] = []
    private var restoringShell = false
    private var pollTask: Task<Void, Never>?
    private var pageCreatureTask: Task<Void, Never>?
    private var preparingPageCreatures: [AvatarRenderer.Request] = []
    private var pageCreatureAgents: Set<String> = []
    /// The home screen's watches: the agent list's, the asks', the approval
    /// cards' and the boards'. They stay open while the app is in the
    /// foreground, even while another screen covers the home screen or the
    /// app is briefly inactive, so their notices keep everything current
    /// behind it; only `pollTask` follows the home screen. Closing and
    /// reopening them on every cover would cost a subscribe and a full read
    /// each time.
    private var watchTask: Task<Void, Never>?
    private let sleep: @MainActor (Duration) async -> Void
    private let activity: UserActivityMonitor?
    private let now: @Sendable () -> Date
    private var isVisible = false
    /// Whether the scene is active. The home screen polls only then.
    private var isSceneActive = false
    /// Whether the scene is in the foreground, active or briefly inactive
    /// (Notification Center pulled down, the app switcher showing). The
    /// watches run for all of that time.
    private var isSceneForeground = false
    /// Which agents the dock shows, as the reader chose in the filter drawer.
    private(set) var filter = FleetFilter() {
        didSet { controller?.setFilterMark(filterMark) }
    }
    /// Whether a Fonso that the filter leaves out waits for the person, as of the last drawing of the strip.
    private var filterHidesWaiting = false
    private var filterMark: FilterMark { filter.isEmpty ? .none : filterHidesWaiting ? .hidesWaiting : .on }
    /// Where the filter is kept between launches; nil keeps it for this run
    /// only.
    private let filterStore: FleetFilterStore?
    /// Where the agents a share can go to are listed for the share sheet.
    /// Nil lists them nowhere, as in tests: like `fleetCache`, the live file
    /// is one for the whole app.
    private let shareTargets: ShareTargetsPublisher?
    /// Whether the filter has been checked against an agent list since it
    /// was loaded. A kept filter is checked once, against the first agent
    /// list, for values no agent carries any more.
    private var filterChecked: Bool
    private var drawers: HomeDrawerPresenter?
    private weak var filterDrawer: FilterDrawerViewController?

    /// The Fonsos of the strip from left to right, as it was drawn last (`JoinedLists.order`).
    private var committedOrder: [String] = []
    private var latestRows: [AgentFleetAvatarRow] = []
    private let avatarRenderer: AvatarRenderer
    private var dockFaces: [String: UIImage] = [:]
    private var composerFaces: [String: UIImage] = [:]
    private var neutralComposerFaces: [String: UIImage] = [:]
    private var creatureMoods: [String: Mood] = [:]
    private var creatureMoodCheck: Task<Void, Never>?
    private var sleepyWake: Task<Void, Never>?
    private var sleepyBoundary: Date?
    private var moodBoards: [String: AgentCreatureMood.BoardFacts] = [:]
    private var checkedMoodSnapshots: Set<String> = []
    private var pageMoodWatches: [String: Task<Void, Never>] = [:]
    /// Rows visited while indexing ready face images, not dictionary lookups.
    private(set) var faceIndexRowVisits = 0
    private var pictureAgents: [NotificationPictureWriter.Agent] = []
    private var permissionsInputs: [String]?
    private var sharedAgents: [ShareTargets.Agent]?
    private var directoryInputs: [DirectoryInput]?
    private struct DirectoryInput: Equatable {
        let id: String
        let name: String?
        let residence: AgentFleetResidence?
        let project: AgentFleetProject?
        let workspace: AgentFleetWorkspace?
        let computer: Int?
        let avatar: ResolvedAgentAvatar?
    }
    private var drawSequence = 0
    private var requestedRevision = -1
    private var requestedAttention: [Int] = []
    private var requestedDisplayScale: CGFloat?
    private var fleetRoutingAdoption: Task<Bool, Never>?
    private var fleetAdoption: Task<Void, Never>?
    /// Counts adoptions that got past their sequence check, not
    /// poll attempts; tests read it instead of timing.
    private(set) var fleetAdoptionCount = 0
    private var attentionIndex = AgentPagePresentation.AttentionIndex(rows: [], asks: [], consents: [])
    private var needsYouByAgent: [String: [AgentPagePresentation.NeedsYouItem]] = [:]
    private struct CreatureFaceInput: Equatable {
        let request: AvatarRenderer.Request?
        let scale: CGFloat
    }
    private var preparedFaces: [String: CreatureFaceInput] = [:]
    private let displayScale: (@MainActor () -> CGFloat)?
    private var latestAsks: [AskRequest] = []
    private var latestElicitations: [ElicitationRecord] = []
    private var chatApprovalFeeds: [Int: ChatApprovalFeed] = [:]
    private var latestUnreadableAsks: [UnreadableAskRow] = []
    private var latestUnreadableConsents: [UnreadableElicitationRow] = []
    /// Leaves each agent's picture for the notification extension.
    private let notificationPictures: NotificationPictureWriter
    /// Sends the messages typed in chats; told after each poll which computer
    /// runs each conversation.
    private let outbox: OutboxDriver
    private let compositions: ChatCompositionCache
    private let sentMessages: SentMessageStore
    private(set) var fleetStaleSources: Set<AgentFleetSnapshot.Source> = []
    /// Saved names for sharing and hiring; also the display fallback for fixtures without paired keys.
    private let computerNames: [String]
    private var pairedDisplayNames: ComputerDisplayNames
    private var lastHiringFacts: [Int: HiringWire.ProjectComputers] = [:]
    /// The computers whose agent list couldn't be read in the latest poll, as
    /// indexes into `computers`.
    private(set) var unreachableComputers: Set<Int> = [] {
        didSet { if unreachableComputers != oldValue { checkCreatureMoods() } }
    }
    /// Computers of which nothing is known yet, neither that they answer nor that they don't (`AgentFleetStore.unheard`).
    private var unheardComputers: Set<Int> = []
    /// The computers that answer but haven't confirmed this app, so their agent
    /// list isn't offered (`AgentFleetStore.unconfirmed`). Never one of
    /// `unreachableComputers`.
    private(set) var unconfirmedComputers: Set<Int> = [] {
        didSet { if unconfirmedComputers != oldValue { checkCreatureMoods() } }
    }
    /// Computers that are being brought back from a backup, as indexes into `computers`.
    private var computersComingBack: Set<Int> = []
    /// Computers that have ended the pairing with this phone, as indexes into
    /// `computers`. They answer nothing, so they are among
    /// `unreachableComputers`, too, once a read has failed.
    private(set) var unpairedComputers: Set<Int> = [] {
        didSet { if unpairedComputers != oldValue { checkCreatureMoods() } }
    }
    /// What the phone knows about why a computer can't be reached, by its index in `computers`.
    private var computerAbsences: [Int: ComputerAbsence] = [:]

    /// `fleetClients` holds every paired computer's client, which the agent
    /// list, boards and chats are read from; empty reads them from `client`
    /// alone. `computerNames` are those computers' names, in the same order.
    /// `fleetCache` keeps the last agent list between launches. It has no
    /// default because `.standard` is one file for the whole app: two
    /// coordinators given it, such as tests running side by side, would
    /// restore each other's agents. `filterStore` keeps the dock's filter
    /// between launches, and defaults to none for the same reason: a filter
    /// one test kept would narrow another test's dock.
    init(
        client: any ManagementClient,
        fleetClients: [any ManagementClient] = [],
        computerNames: [String] = [],
        push: @escaping (AskRoute) -> Void = { _ in },
        pushConsent: @escaping (ElicitationRoute) -> Void = { _ in },
        pushTranscript: @escaping (WorkTranscriptRoute) -> Void = { _ in },
        pushGraph: @escaping (WorkGraphRoute) -> Void = { _ in },
        pushDetails: @escaping (DetailsRoute) -> Void = { _ in },
        pushPeerThread: @escaping (PeerThreadRoute) -> Void = { _ in },
        pushVoiceCall: @escaping (VoiceCallRoute) -> Void = { _ in },
        openBoardNote: ((BoardNoteZoomSource) -> Void)? = nil,
        openMenuDestination: @escaping (MenuDrawerViewController.Destination) -> Void = { _ in },
        openPlace: @escaping (TroublePlace) -> Void = { _ in },
        attention: @escaping @MainActor () -> (asks: [AskRequest], consents: [ElicitationRecord])
            = { ([], []) },
        unreadable: @escaping @MainActor () -> (asks: [UnreadableAskRow], consents: [UnreadableElicitationRow])
            = { ([], []) },
        asksStale: @escaping @MainActor () -> [Int: Bool] = { [:] },
        approvalsStale: @escaping @MainActor () -> [Int: Bool] = { [:] },
        approvalFacts: (@MainActor ([String], AgentCreatureDirectory) -> [Int: ApprovalGlance.Facts])? = nil,
        attentionList: AttentionModel = AttentionModel(),
        computersList: ComputersModel = ComputersModel(),
        refreshAttention: @escaping @MainActor () async -> Void = {},
        runAttentionWatches: @escaping @MainActor () async -> Void = {},
        retryAttentionWatches: @escaping @MainActor () -> Void = {},
        accountEmails: AccountEmailRefresher? = nil,
        toasts: ToastCenter? = nil,
        boardSnapshots: BoardSnapshotStore = .shared,
        notificationPictures: NotificationPictureWriter = NotificationPictureWriter(),
        chatLinks: ChatLinks = .shared,
        outbox: OutboxDriver = AppStores.current.outbox,
        compositions: ChatCompositionCache = .shared,
        sentMessages: SentMessageStore = .shared,
        routeRegistry: SessionRouteRegistry = .shared,
        fleet: AgentFleetStore? = nil,
        fleetCache: AgentFleetDiskCache?,
        filterStore: FleetFilterStore? = nil,
        shareTargets: ShareTargetsPublisher? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        displayScale: (@MainActor () -> CGFloat)? = nil,
        readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        activity: UserActivityMonitor? = nil,
        boardNoticeGap: Duration = .seconds(HomeShellLiveCoordinator.backgroundBoardCheckInterval),
        shownBoardNoticeGap: Duration = BoardDetailViewModel.pollInterval,
        avatarRenderer: AvatarRenderer = .shared,
        failedTurnsSeen: FailedTurnsSeen? = nil,
        callableFonsos: CallableFonsos? = nil
    ) {
        self.callableFonsos = callableFonsos
        boardNoticeChecks = NoticeReadPacer(gap: boardNoticeGap)
        shownBoardNoticeReads = NoticeReadPacer(gap: shownBoardNoticeGap)
        self.filterStore = filterStore
        self.shareTargets = shareTargets
        filter = filterStore?.load() ?? FleetFilter()
        filterChecked = filter.isEmpty
        self.notificationPictures = notificationPictures
        self.avatarRenderer = avatarRenderer
        self.outbox = outbox
        self.compositions = compositions
        self.sentMessages = sentMessages
        self.routeRegistry = routeRegistry
        self.chatLinks = chatLinks
        // An ask link in a chat opens the ask's page the way the agent page's
        // notes do.
        chatLinks.openAsk = { push(AskRoute(requestID: $0)) }
        self.boardSnapshots = boardSnapshots
        let computers = fleetClients.isEmpty ? [client] : fleetClients
        self.computers = computers
        self.computerNames = computerNames
        pairedDisplayNames = .init(names: Dictionary(zip(computers, computerNames).compactMap { client, name in
            client.computerID.map { ($0, name) }
        }, uniquingKeysWith: { first, _ in first }))
        self.push = push
        self.pushConsent = pushConsent
        self.pushTranscript = pushTranscript
        self.pushGraph = pushGraph
        self.pushDetails = pushDetails
        self.pushPeerThread = pushPeerThread
        self.pushVoiceCall = pushVoiceCall
        self.openBoardNote = openBoardNote
        self.openMenuDestination = openMenuDestination
        self.openPlace = openPlace
        self.accountEmails = accountEmails
        self.toasts = toasts
        self.attention = attention
        self.approvalFacts = approvalFacts
        self.unreadable = unreadable
        self.asksStale = asksStale
        self.approvalsStale = approvalsStale
        self.attentionList = attentionList
        self.computersList = computersList
        self.refreshAttention = refreshAttention
        self.runAttentionWatches = runAttentionWatches
        self.retryAttentionWatches = retryAttentionWatches
        self.loader = AgentFleetAvatarLoader(clients: computers, genomeStore: .standard,
                                            fleetCache: fleetCache, fleet: fleet, now: now, readSleep: readSleep)
        loader.failedTurnsSeen = failedTurnsSeen
        self.sleep = sleep
        self.activity = activity
        self.now = now
        self.displayScale = displayScale
        MentionDisplay.openAgent = { [weak self] in self?.openAgentBoard($0) }
        loader.onChange = { [weak self] rows in
            guard let self else { return }
            // An error in the chat that is open is seen already. Leaving it out calls this again with the new rows.
            if let open = rows.first(where: { $0.agent.lastTurnFailure != nil && self.chatIsInFront(of: $0.id) }),
               loader.sawChat(of: open.id) { return }
            self.noteFleetChats(rows)
            self.requestFleetAdoption(rows)
        }
        loader.onStatusChange = { [weak self] in self?.refreshFleetStatus() }
        loader.joined.onRowEvent = { [weak self] event in
            // An adoption that is under way draws the strip at its end.
            guard let self, self.sortStrip(event), self.drawSequence > 0, self.fleetAdoptionsInProgress == 0 else { return }
            self.apply()
        }
        outbox.hands.place = { [weak self] id in await self?.sendingPlace(of: id) }
        outbox.hands.placeIsOld = { [weak self] id in
            Task {
                await self?.refreshSendingPlace(of: id)
                self?.outbox.mayHaveMoved(id)
            }
        }
        outbox.hands.wake = { [weak self] id, written in
            Task {
                guard let self, let row = self.loader.rows.first(where: { $0.id == id }) else { return }
                await self.pageSource(for: row.agent).wakeBeforeSending(messageFrom: written)
            }
        }
        outbox.hands.draft = { [weak self] id in
            guard let self, let row = latestRows.first(where: { $0.id == id }), let chat = chatSession(for: row.agent),
                  let computer = holders[id].flatMap({ self.computers[$0].computerID }) else { return nil }
            return .init(computer: computer, place: .chat, id: chat.session)
        }
        for fed in computers.compactMap({ $0 as? any PairedComputerClient }) {
            guard let key = fed.computerID, reachabilityTasks[key] == nil else { continue }
            reachabilityTasks[key] = Task { [weak self] in
                for await _ in await fed.reachabilityChanges() {
                    guard !Task.isCancelled, let self else { return }
                    if self.unreachableComputers != self.loader.unreachable
                        || self.unheardComputers != self.loader.unheard
                        || self.unconfirmedComputers != self.loader.unconfirmed
                        || self.unpairedComputers != self.readUnpaired()
                        || self.computerAbsences != self.readAbsences() {
                        self.refreshFleetStatus()
                        self.updateEmptyState()
                    }
                }
            }
        }
    }

    /// The client of the computer the fleet placed the agent on, or the first
    /// computer when the fleet didn't place it.
    private func client(for agentID: String) -> any ManagementClient {
        computers[holders[agentID] ?? 0]
    }

    func attach(to controller: any HomeShell, restoring selection: HomeShellSelection? = nil) {
        let firstAttach = !hasAttached
        hasAttached = true
        restoringShell = !firstAttach
        defer { restoringShell = false }
        if !firstAttach {
            drawers?.onCoverChange = nil
            releaseToasts()
        }
        self.controller = controller
        (controller as? HomeViewController)?.onDockTouched = { [weak self] isTouched in self?.sortStrip(.touched(on: isTouched)) }
        controller.onChatMounted = { [weak self] agentID in
            guard let self else { return }
            let alreadyMounted = self.restoringShell && self.mountedChatAgentID == agentID
            self.mountedChatAgentID = agentID
            self.requestSessionRoute(for: agentID, force: !alreadyMounted && self.justVerifiedMount != agentID)
        }
        if firstAttach, let rows = loader.restore() {
            revokeChangedProjectHolders(in: rows, holders: loader.holders, fresh: loader.staleSources.isEmpty)
            latestRows = rows
            holders = loader.holders
            fleetStaleSources = loader.staleSources
            refreshPageSources()
            apply()
        }
        if firstAttach {
            unpairedComputers = readUnpaired()
            computersList.update(computerStatuses(polled: false))
            updateEmptyState()
            boardSnapshots.pruneStale()
        } else {
            displayFleet(presentedFleet, focusedID: selection?.agentID, on: controller)
            if let selection { controller.restoreSelection(selection) }
            trimChatCache()
            controller.setAttention(count: attentionList.badgeCount, showsBell: attentionList.hasAnything)
        }
        controller.setFilterMark(filterMark)
        let drawers = HomeDrawerPresenter(host: controller)
        drawers.onCoverChange = { [weak self, weak controller] covered in
            controller?.setCovered(covered)
            self?.drawerCovers = covered
            self?.updateToastHold()
        }
        // The menu button and a swipe in from the left edge open the same menu.
        drawers.makeMenu = { [weak self] in self?.makeMenu() }
        // The filter button and a swipe in from the right edge open the same
        // filter. The swipe works only while the board page is showing,
        // because only there is the filter button shown: on the chat page the
        // same corner offers the conversation choices instead.
        drawers.makeFilter = { [weak self] in self?.makeFilter() }
        drawers.filterEdgeSwipeAllowed = { [weak controller] in controller?.boardPageShowing ?? false }
        self.drawers = drawers
        controller.onMenu = { [weak self] in
            guard let menu = self?.makeMenu() else { return }
            self?.drawers?.present(menu, from: .leading)
        }
        controller.onFilter = { [weak self] in self?.presentFilter() }
        controller.onBell = { [weak self] in self?.attentionList.open() }
        if let phone = controller as? HomeViewController {
            phone.onEmptyAction = { [weak self] in self?.takeEmptyAction($0) }
            phone.onChatDetails = { [weak self] agentID in
                // Resolve the focused agent's chat even while its side page waits
                // to mount, then use the chat's own destination.
                let chat = self?.chatController(for: agentID) as? AlfonChatViewController
                chat?.openAgentDetails?()
            }
            phone.callOffered = { [weak self] in
                CallAvailability.realIPhone && CallAvailability.productionEnabled && self?.offersCall(with: $0) == true
            }
            phone.onCall = { [weak self] in self?.call($0) }
        }
        if let pad = controller as? PadShellViewController {
            pad.onSettings = { [weak self] in self?.openMenuDestination(.settings) }
            pad.onEmptyAction = { [weak self] in self?.takeEmptyAction($0) }
        }
        controller.onChatLeft = { [weak self] agentID in
            if self?.messageAwaitingRoute?.agentID == agentID { self?.messageAwaitingRoute = nil }
        }
        controller.onVisibilityChanged = { [weak self] visible in
            self?.isVisible = visible
            self?.updateToastHold()
            self?.updatePolling()
            if visible { self?.openPendingAgentCall() }
        }
        // A section change is when a watch that went back to polling may try
        // again.
        controller.onSectionChanged = { [weak self] _ in
            self?.loader.retryWatches()
            self?.retryAttentionWatches()
            self?.boardWatches.retry()
        }

        guard firstAttach else { return }
        attentionList.onRetry = { [weak self] in self?.retryNow() }
        attentionList.onOpenAgent = { [weak self] agentID in self?.openAgentBoard(agentID) }
        attentionList.noticeAttachmentAgent = { [weak self] row in
            guard let self, let agentID = row.notice.attributedAgentID,
                  let holder = self.holders[agentID], self.computers.indices.contains(holder),
                  self.computers[holder].computerID == row.id.computer else { return nil }
            return self.latestRows.first { $0.id == agentID }?.agent
        }
        // The bell follows the list through every change: a poll, and the
        // reader hiding or muting a computer from the list.
        let list = attentionList
        attentionWatch = Task { [weak self] in
            for await state in Observations({ @MainActor in (list.badgeCount, list.hasAnything) }) {
                self?.controller?.setAttention(count: state.0, showsBell: state.1)
            }
        }
        // An ask or approval card leaves the agents' pages, the dock's badges
        // and the bell's list as soon as its store drops it, as when the
        // reader answers it, rather than at the next fleet poll.
        attentionSources?.cancel()
        attentionSources = Task { [weak self] in
            for await _ in Observations({ @MainActor [weak self] in self?.attentionMembership() ?? [] }) {
                await ScrollQuiet.wait()
                self?.adoptAttention()
            }
        }
        // Asked once when the home screen first appears, so the menu's first
        // open already has a current email.
        if let accountEmails {
            Task { _ = await accountEmails.refresh() }
        }
    }

    /// Lets go of the notices when this screen goes: a drawer open at that
    /// moment would otherwise hold them back for good.
    func releaseToasts() {
        toasts?.setHeld(false)
    }

    /// Reads the asks and approval cards again, then the agent list, which
    /// recomputes the attention list with the fresh reads.
    func retryNow() {
        Task { [weak self] in
            let transports = self?.computers.compactMap { $0 as? FedManagementClient } ?? []
            await withTaskGroup(of: Void.self) { group in
                for transport in transports { group.addTask { await transport.retryConnection() } }
            }
            await self?.refreshAttention()
            await self?.pollOnce()
        }
    }

    func makeMenu() -> UIViewController {
        let menu = MenuDrawerViewController(
            current: controller?.section ?? .alfonsos,
            account: pages.account ? accountEmails?.email ?? AccountEmailStore().email : nil, pages: pages.menu)
        // Always there: which computers can hire takes a while to find out, and the page says it.
        if pages.account {
            menu.offerHiring { [weak self, weak menu] in
                guard let menu else { return }
                self?.openHiringForm(from: menu)
            }
        }
        // Opened with the stored email; the account service's answer, when
        // it differs, replaces it in the open menu.
        if let accountEmails {
            Task { [weak menu] in
                let email = await accountEmails.refresh()
                menu?.setAccount(email)
            }
        }
        menu.onSelect = { [weak self] destination in
            guard let self else { return }
            guard let section = destination.section else {
                // Back from a pushed page returns to the menu without changing the home section.
                self.openMenuDestination(destination)
                return
            }
            // The screen switches under the menu, and the menu slides back
            // to uncover it.
            self.controller?.show(section)
            self.drawers?.dismiss(afterChange: true)
        }
        return menu
    }

    /// Shows one of the menu's pages at home, for a page that is pushed over it.
    func showBehindPushedPage(_ section: HomeSection) {
        controller?.show(section)
        // The pushed page can have opened from a drawer still visible at home.
        drawers?.dismiss(afterChange: true)
    }

    /// Nil when the computer didn't answer.
    private func hiringPlaces(on connection: HiringConnection) async -> [HiringPlace]? {
        async let members = connection.fleet()
        async let inventory = connection.inventory()
        guard let fleet = await members else { return nil }
        var people: [String: HiringPerson] = [:]
        var projects: [String: String] = [:]
        for row in latestRows {
            if let project = row.agent.project, let name = project.name { projects[project.id] = name }
            if let name = row.agent.displayName ?? row.agent.tag {
                people[row.id] = .init(id: row.id, name: name, image: creature(for: row.id, withoutGroundShadow: true))
            }
        }
        return await HiringPlace.assemble(fleet: fleet, inventory: inventory, people: people, projectNames: projects)
    }

    /// Opens the form at once. The places come into it as the computers answer.
    private func openHiringForm(from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let name: (Int) -> String = { [weak self] index in
            self.flatMap { Self.computerName(index, names: $0.computerNames) } ?? HiringWords.unnamedComputer
        }
        let offer: (HiringPlacesReading) -> HiringOffer? = { [weak self] reading in
            guard let self else { return nil }
            lastHiringFacts.merge(reading.facts) { $1 }
            let locations = hiringLocations(reading.facts)
            let firstComputer = reading.offers.first?.computer ?? reading.registering.min()
            let first = firstComputer.map { (name($0), reading.connections[$0]) }
            return .init(choices: .init(reading.offers, holders: holders, computerName: name), notes: reading.notes(name: name), first: first,
                         firstComputer: firstComputer, canMakePlaces: !reading.registering.isEmpty, isReadingPlaces: reading.isReading,
                         registrationComputers: { reading.registrationComputers(for: $0, preferred: $1, name: name) }) { offer in
                .init(place: offer.place, computerName: reading.facts.isEmpty ? name(offer.computer) : locations.name(of: offer.computer, at: offer.place),
                      connection: reading.connections[offer.computer], computer: offer.computer)
            }
        }
        weak var shown: HiringForm?
        let reading = HiringPlacesReading(connections: computers.map(HiringConnection.init),
                                          places: { [weak self] in await self?.hiringPlaces(on: $0) },
                                          onChange: { reading in offer(reading).map { shown?.show($0) } })
        guard let start = offer(reading) else { return }
        let form = HiringForm(offer: start, knownNames: latestRows.compactMap { $0.agent.displayName }) { [weak self] in
            Task { _ = await self?.pollOnce() }
        }
        form.reading = reading
        shown = form
        presenter.present(form, animated: true)
    }

    private func hiringLocations(_ replies: [Int: HiringWire.ProjectComputers]) -> HiringPlaceList.Locations {
        let paired = computers.indices.map { index in
            HiringPlaceList.Paired(id: computers[index].computerID, name: Self.computerName(index, names: computerNames))
        }
        return .init(paired: paired, machineIDs: ComputerMachineIDs.load(), replies: replies)
    }

    func offerDetailsHiring(on page: DetailsScreen, open: @escaping OpenHiringForm) async {
        guard let agentID = page.route.agentID, let index = holders[agentID],
              let computerID = computers[index].computerID else { return }
        let connection = HiringConnection(client: computers[index])
        guard await connection.offers() else { return }
        let places = await hiringPlaces(on: connection) ?? []
        guard holders[agentID] == index else { return }

        let openFromPage: (HiringRoute) -> Void = { [weak self, weak page, toasts] route in
            guard let page else { return }
            guard self?.holders[agentID] == index else {
                toasts?.show(HiringWords.formUnavailable)
                return
            }
            open(route, page)
        }
        page.projectLastRow = { [weak self, weak page] headID in
            guard self?.holders[agentID] == index, let projectID = page?.teamProjectID,
                  places.contains(where: { place in
                      guard case .project(let id, let head?) = place.kind else { return false }
                      return id == projectID && head.id == headID && place.enabled
                  }) else { return nil }
            return .init(title: String(localized: .Home.menuHire)) { openFromPage(.project(projectID: projectID, computerID: computerID)) }
        }
        page.reportsLastRow = { [weak self, weak page] headID in
            guard self?.holders[agentID] == index, let page, let workspaceID = page.teamWorkspaceID,
                  places.contains(where: { place in
                      guard case .workspace(let id, _) = place.kind else { return false }
                      return id == workspaceID && place.enabled
                  }) else { return nil }
            return .init(title: String(localized: .Home.hireUnder(name: page.teamAgentName))) {
                openFromPage(.workspace(workspaceID: workspaceID, computerID: computerID, reportsTo: headID))
            }
        }
    }

    func openHire(_ route: HiringRoute, from presenter: UIViewController, toastPlacement: ToastMessage.Placement = .top,
                  isCurrent: @escaping @MainActor () -> Bool = { true }) {
        let show: @MainActor (String) -> Void = { [toasts] text in toasts?.show(text, placement: toastPlacement) }
        guard let index = computers.firstIndex(where: { $0.computerID == route.computerID }) else {
            show(route.isProposal ? String(localized: .Home.hireProposalUnpaired)
                : String(localized: .Home.hireComputerUnpaired))
            return
        }
        let pairedName = Self.computerName(index, names: computerNames)
        let name = pairedName ?? String(localized: .Home.hireUnnamedComputer)
        let connection = HiringConnection(client: computers[index])
        Task { [weak self, weak presenter] in
            let offered = await connection.offers()
            guard isCurrent(), self != nil else { show(HiringWords.formUnavailable); return }
            guard offered else { show(String(localized: .Home.hireNotAllowed(computer: name))); return }
            let placement: HiringWire.Placement
            let proposal: HiringProposalPrefill?
            switch route {
            case .project(let id, _):
                placement = .init(projectID: id, hire: true)
                proposal = nil
            case .workspace(let id, _, let reportsTo):
                placement = .init(role: "workspace_head", workspaceID: id, reportsTo: reportsTo)
                proposal = nil
            case .proposal(let prefill, _):
                guard prefill.decision.action == "hire", let target = prefill.decision.placement,
                      target.role == "workspace_head" && target.workspaceId != nil
                        || target.role == nil && target.hire == true && target.projectId != nil else {
                    show(String(localized: .Home.hireProposalFixed))
                    return
                }
                placement = .init(target)
                proposal = prefill
            }
            guard let self else { show(HiringWords.formUnavailable); return }
            let available = await hiringPlaces(on: connection)
            guard isCurrent(), let presenter, presenter.viewIfLoaded?.window != nil,
                  presenter.presentedViewController == nil, !presenter.isBeingDismissed,
                  presenter.navigationController.map({ $0.topViewController === presenter
                    && $0.presentedViewController == nil && !$0.isBeingDismissed }) ?? true else {
                show(HiringWords.formUnavailable)
                return
            }
            guard let available else { show(HiringWords.formUnavailable); return }
            guard let place = available.first(where: { place in
                switch place.kind {
                case .project(let id, _): id == placement.projectID && placement.role == nil && placement.hire == true && place.head != nil
                case .workspace(let id, _): id == placement.workspaceID && placement.role == "workspace_head"
                case .new: false
                }
            }) else {
                let sentence = switch (placement.role == "workspace_head", route.isProposal) {
                case (true, true): String(localized: .Home.hireProposalWorkspaceGone(computer: name))
                case (false, true): String(localized: .Home.hireProposalProjectGone(computer: name))
                case (true, false): String(localized: .Home.hireWorkspaceGone(computer: name))
                case (false, false): String(localized: .Home.hireProjectGone(computer: name))
                }
                show(sentence)
                return
            }
            let computerName = pairedName ?? hiringLocations(lastHiringFacts).name(of: index, at: place)
            presentHire(place, computerName: computerName, on: connection, from: presenter,
                        reportsTo: placement.reportsTo, proposal: proposal)
        }
    }

    private func presentHire(_ place: HiringPlace, computerName: String, on connection: HiringConnection, from presenter: UIViewController,
                             reportsTo: String? = nil, proposal: HiringProposalPrefill? = nil) {
        let names = latestRows.compactMap { $0.agent.displayName }
        let form = HiringForm(place: place, computerName: computerName, connection: connection, knownNames: names,
                              reportsTo: reportsTo, proposal: proposal) { [weak self] in
            Task { _ = await self?.pollOnce() }
        }
        presenter.present(form, animated: true)
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        let foreground = state == .foregroundActive || state == .foregroundInactive
        if !isSceneForeground, foreground {
            let transports = computers.compactMap { $0 as? FedManagementClient }
            Task {
                for transport in transports { await transport.foregroundDidReturn() }
            }
            reverifyRoutesOnAdoption = true
            scheduleSessionRouteLookups(force: true)
            checkCreatureMoods()
            loader.joined.returnsToFront()
        } else if isSceneForeground, !foreground {
            sortStrip(.rows)
            loader.joined.leavesFront()
        }
        isSceneActive = state == .foregroundActive
        setHarnessMoveChat(harnessMoveChatID)
        isSceneForeground = foreground
        updatePolling()
        updateWatches()
    }

    /// Keeps the watches open while the app is in the foreground. Taking the
    /// home screen down stops them too (`stopWatches()`).
    private func updateWatches() {
        guard isSceneForeground else {
            stopWatches()
            return
        }
        guard watchTask == nil else { return }
        updateChatApprovals()
        let loader = loader
        let runAttentionWatches = runAttentionWatches
        let boardWatches = boardWatches
        let computerIndexes = Array(computers.indices)
        let makeBoardWatch = boardWatchMaker()
        watchTask = Task {
            async let fleet: Void = loader.runWatches()
            async let attention: Void = runAttentionWatches()
            async let boards: Void = boardWatches.run(computerIndexes, make: makeBoardWatch)
            _ = await (fleet, attention, boards)
        }
    }

    private func updatePolling() {
        guard isVisible && isSceneActive else {
            stopPolling()
            return
        }
        guard pollTask == nil else { return }
        let sleep = sleep
        let activity = activity
        pollTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            // Printed so a dial refused for an unrostered key is diagnosable
            // from the console: the roster ceremony needs this exact value,
            // and the key lives in the Keychain where nothing else prints it.
            let identity = try? await DeviceIdentity.staticPublicKeyHex()
            NSLog("home-shell device identity: %@", identity ?? "unavailable")
            while !Task.isCancelled {
                guard self != nil else { return }
                let reachable: Bool
                if self?.hasPolledFleet == false {
                    reachable = await self?.pollOnce() ?? false
                } else {
                    reachable = await ManagementReadPriority.withBackground { await self?.pollOnce() ?? false }
                }
                // Boards are read only after a fleet poll that reached the
                // computer. While it can't be reached, each read would wait
                // for a connection attempt to time out. Under another
                // section, nothing shows them.
                if reachable, self?.controller?.section == .alfonsos {
                    self?.launchBackgroundRefreshes()
                }
                guard !Task.isCancelled else { return }
                await ProjectsViewModel.waitForNextPoll(idleSeconds: { activity?.idleSeconds ?? 0 }, sleep: {
                    if let activity { await activity.waitForPoll($0, sleep: sleep) }
                    else { await sleep($0) }
                })
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        for task in boardsRefresh.values { task.cancel() }
        for task in chatsRefresh.values { task.cancel() }
    }

    func stopWatches() {
        watchTask?.cancel()
        watchTask = nil
        let feeds = chatApprovalFeeds.values
        chatApprovalFeeds.removeAll()
        for feed in feeds { feed.stop() }
        boardNoticeChecks.cancel()
        shownBoardNoticeReads.cancel()
    }

    deinit {
        for task in reachabilityTasks.values { task.cancel() }
        pollTask?.cancel()
        watchTask?.cancel()
        attentionWatch?.cancel()
        attentionSources?.cancel()
        creatureMoodCheck?.cancel()
        sleepyWake?.cancel()
        for task in pageMoodWatches.values { task.cancel() }
        for case .loading(let task) in directoryChats.values { task.cancel() }
    }

    /// Reads the fleet once, and says whether the computer answered.
    @discardableResult
    func pollOnce() async -> Bool {
        guard !Task.isCancelled else { return false }
        defer {
            if !Task.isCancelled {
                hasPolledFleet = true
                updateEmptyState()
                for feed in chatApprovalFeeds.values { feed.poll() }
                outbox.mayHaveMoved()
                openPendingAgentCall()
            }
        }
        do {
            let adoptionsBeforeRead = fleetAdoptionCount
            let rows = try await loader.fetch()
            requestFleetAdoption(rows)
            while let task = fleetAdoption {
                let sequence = drawSequence
                await task.value
                if sequence == drawSequence { break }
            }
            refreshFleetStatus()
            trimDepartedPages()
            if adoptionsBeforeRead == fleetAdoptionCount {
                updateNotificationPictures()
                checkCreatureMoods()
            }
            // Route rechecks become due while an otherwise unchanged fleet stays quiet.
            scheduleSessionRouteLookups(force: reverifyRoutesOnAdoption)
            reverifyRoutesOnAdoption = false
            controller?.fleetPolled()
            return true
        } catch {
            updateFleetStaleness()
            takeReach()
            updateProblems()
            controller?.fleetPolled()
            NSLog("home-shell fleet poll failed: %@", String(describing: error))
            return false
        }
    }

    private func refreshFleetStatus() {
        updateFleetStaleness()
        takeReach()
        attentionList.unreadNoticeCount = loader.unreadNoticeCount
        updateProblems()
        publishPermissionsFleet()
    }

    private func takeReach() {
        unreachableComputers = loader.unreachable
        unheardComputers = loader.unheard
        unconfirmedComputers = loader.unconfirmed
        computersComingBack = loader.comingBack
        unpairedComputers = readUnpaired()
        computerAbsences = readAbsences()
    }

    /// What each computer's dials found out about why it can't be reached.
    private func readAbsences() -> [Int: ComputerAbsence] {
        let new = ComputersAwaitingContinue.load()
        return Dictionary(uniqueKeysWithValues: computers.enumerated().compactMap { index, computer in
            (computer as? any PairedComputerClient).map {
                (index, computer.computerID.map(new.contains) == true ? .awaitsContinue : $0.reachabilitySnapshot.absence)
            }
        })
    }

    /// The computers that have ended the pairing, as indexes into `computers`.
    private func readUnpaired() -> Set<Int> {
        let ended = EndedPairings.computers()
        return Set(computers.indices.filter { computers[$0].computerID.map(ended.contains) == true })
    }

    private func updateFleetStaleness() {
        // Status arrives before the new routes, which can wait for a scroll to
        // finish. A fresh reply must not briefly authorize the previous holder.
        var stale = loader.staleSources
        if holders != loader.holders { stale.insert(.location) }
        revokeChangedProjectHolders(in: latestRows, holders: holders, fresh: stale.isEmpty)
        fleetStaleSources = stale
    }

    private func updateNotificationPictures() {
        notificationPictures.update(pictureAgents, creature: { [self] in neutralComposerFaces[$0] })
    }

    private func noteFleetChats(_ rows: [AgentFleetAvatarRow]) {
        var addresses: [String: FleetChatAddress] = [:]
        for row in rows {
            guard let holder = loader.holders[row.id] else { continue }
            addresses[row.id] = FleetChatAddress(computer: holder, harness: row.agent.residence?.harness,
                                                 session: row.agent.residence?.session)
        }
        let previous = fleetChats
        fleetChats = addresses
        for id in Set(addresses.keys).union(previous.keys) where addresses[id] != previous[id] {
            fleetGenerations[id, default: 0] += 1
            fleetHeadLookups.removeValue(forKey: id)?.cancel()
            fleetHeadAnswers[id] = nil
            outbox.mayHaveMoved(id)
        }
    }

    /// Where a Fonso is, for what waits to be sent to it. Nil as long as this launch doesn't know it for sure.
    private func sendingPlace(of id: String) async -> SendingRules.Place? {
        let row = loader.rows.first { $0.id == id }
        if row?.agent.isMoving == true { return .moving }
        guard row != nil, fleetChats[id] != nil else {
            switch loader.absence(of: id) {
            case .archived: return .archived
            case .onUnpairedComputer: return .outOfReach
            case nil:
                let allHaveAnswered = hasPolledFleet && loader.unavailableForBackgroundReads.isEmpty && loader.staleSources.isEmpty
                return row == nil && allHaveAnswered ? .unknown : nil
            }
        }
        if fleetHeadAnswers[id]?.head == nil { await refreshFleetHead(for: id) }
        return await verifiedChat(of: id).map { .at(chat: $0) }
    }

    /// The chat in which a Fonso takes messages, once its computer has said so in this launch.
    private func verifiedChat(of id: String) async -> SendingRules.Address? {
        guard let address = fleetChats[id], let head = fleetHeadAnswers[id]?.head else { return nil }
        // The current open chat can be found before Home has applied the new
        // fleet address and started verifying its route. Wait for routing, not drawing.
        while adoptedFleetChats[id] != address
            || sessionRoutes[id]?.matches(computer: address.computer, harness: head.harness, session: head.session) != true {
            guard let adoption = fleetRoutingAdoption else { return nil }
            let sequence = drawSequence
            await adoption.value
            guard !Task.isCancelled, fleetChats[id] == address else { return nil }
            if drawSequence == sequence { break }
        }
        if let binding = sessionRoutes[id], adoptedFleetChats[id] == address,
           binding.matches(computer: address.computer, harness: head.harness, session: head.session),
           !binding.confirmedThisLaunch || binding.route == nil {
            // The chat needn't be open for this.
            if binding.lookupStartedAt == nil { requestSessionRoute(for: id) }
            await sessionRouteLookups[id]?.value
        }
        guard !Task.isCancelled, fleetChats[id] == address, adoptedFleetChats[id] == address,
              let binding = sessionRoutes[id], binding.confirmedThisLaunch, binding.route != nil,
              binding.lifetime.isActive, let head = fleetHeadAnswers[id]?.head,
              binding.matches(computer: address.computer, harness: head.harness, session: head.session),
              let computer = computers[binding.computer].computerID else { return nil }
        return .init(computer: computer, harness: head.harness, session: binding.session)
    }

    /// Asks again where a Fonso is, because its computer has said that it isn't where the list has it.
    private func refreshSendingPlace(of id: String) async {
        if let head = fleetHeadAnswers[id]?.head, let address = fleetChats[id] {
            if adoptedFleetChats[id] != address { return }
            if let binding = sessionRoutes[id], binding.matches(computer: address.computer, harness: head.harness, session: head.session),
               !binding.confirmedThisLaunch || binding.route == nil {
                requestSessionRoute(for: id, force: true)
                await sessionRouteLookups[id]?.value
                return
            }
        }
        await loader.refreshLocation()
        await refreshFleetHead(for: id)
    }

    /// The id of the computer that holds `agentID`, for notes that `computer`
    /// refused because the review isn't there. Nil when no computer is known to
    /// hold it.
    ///
    /// The last poll can be from before a move, so it isn't enough to name
    /// `computer` itself, or no computer: then every directory is asked again.
    func reviewHolder(of agentID: String, refusedBy computer: String) async -> String? {
        if let known = provedHolder(of: agentID), known != computer { return known }
        await loader.refreshLocation()
        return provedHolder(of: agentID)
    }

    /// The computer whose own directory says it holds the agent. For an agent
    /// that no directory claims, such as one that never moved, it is where the
    /// fleet placed it, as long as every computer's last read succeeded.
    private func provedHolder(of agentID: String) -> String? {
        let holder = loader.freshlyClaimedHolder(for: agentID)
            ?? (loader.staleSources.isEmpty ? loader.holders[agentID] : nil)
        return holder.flatMap { computers.indices.contains($0) ? computers[$0].computerID : nil }
    }

    private func refreshFleetHead(for id: String) async {
        if let existing = fleetHeadLookups[id] { await existing.value; return }
        guard let address = fleetChats[id] else { return }
        let generation = fleetGenerations[id, default: 0]
        let client = computers[address.computer]
        let task = Task { [weak self] in
            let heads = try? await DirectoryChatSession.readHeads(for: id, over: client)
            guard let self, !Task.isCancelled, self.fleetGenerations[id] == generation else { return }
            self.fleetHeadLookups[id] = nil
            let head = heads?.first
            let previouslyMatched = self.fleetHeadAnswers[id]?.head.map { $0.session == head?.session && $0.harness == head?.harness }
            self.fleetHeadAnswers[id] = (generation, head)
            if head != nil, previouslyMatched != true {
                self.requestFleetAdoption(self.loader.rows, force: true)
            }
        }
        fleetHeadLookups[id] = task
        await task.value
    }

    /// `force` adopts again even when the fleet, attention and scale are
    /// unchanged: a mood changed, or a moved agent's chat head was just read.
    private func requestFleetAdoption(_ rows: [AgentFleetAvatarRow], force: Bool = false) {
        let membership = attentionMembership()
        let scale = creatureScale
        guard force || requestedRevision != loader.presentationRevision || requestedAttention != membership
                || requestedDisplayScale != scale else { return }
        requestedRevision = loader.presentationRevision
        requestedAttention = membership
        requestedDisplayScale = scale
        drawSequence += 1
        let sequence = drawSequence
        let routing = Task { [weak self] in await self?.adoptFleetRouting(rows, sequence: sequence) ?? false }
        fleetRoutingAdoption = routing
        fleetAdoption = Task { [weak self] in
            guard await routing.value, let self else { return }
            defer { self.fleetAdoptionsInProgress -= 1 }
            await self.drawFleetRows(rows, sequence: sequence)
        }
    }

    private func adoptFleetRouting(_ rows: [AgentFleetAvatarRow], sequence: Int) async -> Bool {
        // Taking the agent list redraws the dock, the agents' pages and the
        // bell's list, 20 to 30 ms of the main thread, which made a scrub of
        // the dock stutter when the list arrived during it. It waits for the
        // scroll to stop (`ScrollQuiet`).
        await ScrollQuiet.wait()
        guard !Task.isCancelled, drawSequence == sequence else { return false }
        fleetAdoptionCount += 1
        fleetAdoptionsInProgress += 1
        let nowHolders = loader.holders
        revokeChangedProjectHolders(in: rows, holders: nowHolders, fresh: loader.staleSources.isEmpty)
        fleetStaleSources = loader.staleSources
        takeReach()
        let previousRows = Dictionary(latestRows.map { ($0.id, $0.agent) }, uniquingKeysWith: { first, _ in first })
        let present = Set(rows.map(\.id))
        departedPages.formUnion(previousRows.keys.filter { !present.contains($0) })
        departedPages.subtract(present)
        // Directory answers and pending reads belong to the old holder until
        // adoption proves it changed. A returning holder must answer again.
        for id in Array(directoryChats.keys) where holders[id] != nowHolders[id] {
            switch directoryChats.removeValue(forKey: id) {
            case .loading(let task): task.cancel()
            case .answered(.some(_)) where previousRows[id]?.residence?.session == nil:
                sessionRoutes.removeValue(forKey: id)?.lifetime.invalidate()
                sessionRouteLookups.removeValue(forKey: id)?.cancel()
                if !present.contains(id) {
                    chatCache.removeValue(forKey: id)
                    chatCacheOrder.removeAll { $0 == id }
                }
            default: break
            }
        }
        for row in rows where row.agent.residence?.session != nil {
            if case .loading(let task) = directoryChats[row.id] {
                directoryChats[row.id] = nil
                task.cancel()
            }
        }
        let adoptedAddresses = fleetChats
        moveChatHeads = moveChatHeads.filter { adoptedAddresses[$0.key] == $0.value.address }
        for (id, answer) in fleetHeadAnswers {
            if let head = answer.head, let address = adoptedAddresses[id], answer.generation == fleetGenerations[id] {
                moveChatHeads[id] = (address, head)
            }
        }
        let changedRoutes = prepareSessionRoutes(rows, holders: nowHolders)
        let residences = Dictionary(rows.map { ($0.id, $0.agent.residence) }, uniquingKeysWith: { first, _ in first })
        for (id, previous) in previousRows {
            let residence = residences[id] ?? nil
            guard !present.contains(id) || holders[id] != nowHolders[id]
                    || previous.residence?.session != residence?.session
                    || previous.residence?.harness != residence?.harness else { continue }
            moodBoards[id] = nil
            if !present.contains(id) { checkedMoodSnapshots.remove(id) }
            else { checkedMoodSnapshots.insert(id) }
        }
        latestRows = rows
        for row in rows {
            let chat = chatCache[row.id] as? AlfonChatViewController
            chat?.setReferenceProject(row.agent.projectInformation)
            chat?.setChatStartStatus(row.agent.chatStartStatus)
            chat?.callAvatar = row.displayAvatar
        }
        attentionList.unreadNoticeCount = loader.unreadNoticeCount
        attentionList.noticeNames = Dictionary(rows.map { ($0.id, $0.agent.displayName ?? $0.id) },
                                               uniquingKeysWith: { first, _ in first })
        attentionList.noticeFaces = Dictionary(rows.compactMap { row in
            face(for: row.id, needsFocus: false).map { (row.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        takeWaitingRequests()
        // A cached chat belongs to one computer, route, harness and session. Restoring
        // an older row must not pin a live agent to its previous conversation.
        let moved = rows.filter { row in
            let id = row.id
            guard let previous = previousRows[id] else {
                return chatCache[id] is EmptyChatPane && (row.agent.residence?.session != nil || nowHolders[id] != nil)
            }
            return holders[id] != nowHolders[id]
                || previous.residence?.harness != row.agent.residence?.harness
                || previous.residence?.session != row.agent.residence?.session
                || changedRoutes.contains(id)
        }.map(\.id)
        holders = nowHolders
        publishPermissionsFleet()
        for agentID in moved {
            // Keep the refused chat on screen while the computer the agent moved
            // to proves, through its directory, which service can read it. If no
            // paired computer holds the agent after the move, show the empty pane instead.
            if let chat = chatCache[agentID] as? AlfonChatViewController, chat.readsHaveMoved {
                // Location answers are published as they arrive. No holder yet
                // does not mean none of the paired computers can serve the chat.
                if nowHolders[agentID] == nil, movedLocationLookups.contains(agentID) { continue }
                if let holder = nowHolders[agentID], let binding = sessionRoutes[agentID], binding.computer == holder,
                   binding.session == chat.session, !binding.confirmedThisLaunch {
                    if loader.freshlyClaimedHolder(for: agentID) == holder {
                        chat.showMovedRead(to: Self.computerName(holder, names: computerNames))
                    }
                    continue
                }
            }
            // A page that only says why there is no chat stays, and says it anew.
            if let pane = chatCache[agentID] as? EmptyChatPane, nowHolders[agentID] == nil,
               let row = rows.first(where: { $0.id == agentID })?.agent, chatSession(for: row) == nil {
                pane.content = emptyChatContent(for: row, now: now())
                continue
            }
            rebuildChatAfterMove(for: agentID)
        }
        if computers.count > 1 {
            for row in rows where chatCache[row.id] == nil
                && (previousRows[row.id] == nil || moved.contains(row.id)) { carryUnsentWords(of: row) }
        }
        let previousAddresses = adoptedFleetChats
        adoptedFleetChats = adoptedAddresses
        for id in Set(adoptedAddresses.keys).union(previousAddresses.keys) where adoptedAddresses[id] != previousAddresses[id]
            || changedRoutes.contains(id) {
            outbox.mayHaveMoved(id)
            if moveChatHeads[id] != nil { requestSessionRoute(for: id) }
        }
        publishShareAgents(rows, holders: nowHolders)
        updateProblems()
        controller?.fleetPolled()
        // Each page is pointed at the computer now running its agent before
        // the wait below. A newer fleet update can start during that wait and
        // this one then stops at the guard after it; the newer one updates the
        // pages only once it gets there, which can be after this poll has
        // returned, so a moved agent's board would be read from its old
        // computer meanwhile. Faces follow once their images are ready.
        refreshPageSources(withFaces: false)
        return true
    }

    private func drawFleetRows(_ rows: [AgentFleetAvatarRow], sequence: Int) async {
        guard !Task.isCancelled, drawSequence == sequence else { return }
        await loadMoodSnapshots()
        guard !Task.isCancelled, drawSequence == sequence else { return }
        if requestedAttention != attentionMembership() { takeWaitingRequests() }
        let time = now()
        creatureMoods = currentCreatureMoods(at: time)
        scheduleSleepyWake(moods: creatureMoods, now: time)
        let scale = creatureScale
        let faces = Dictionary(rows.map { row in
            let request = Self.creatureRequest(for: row, consumer: .dock, scale: scale, mood: creatureMoods[row.id] ?? .neutral)
            return (row.id, CreatureFaceInput(request: request, scale: scale))
        }, uniquingKeysWith: { first, _ in first })
        let changedInputs = faces.filter { preparedFaces[$0.key] != $0.value }
        let changedFaces = changedInputs.compactMapValues(\.request)
        let facesChanged = preparedFaces != faces
        for row in rows {
            let mood = creatureMoods[row.id] ?? .neutral
            (chatCache[row.id] as? AlfonChatViewController)?.callMood = mood
            if let avatar = row.displayAvatar { CallCoordinator.updateOpenCallAvatar(avatar, mood: mood) }
        }

        // The directory state above is current even while decoration is drawn.
        // Prepare local creature images before laying out the strip so its face
        // lookups find ready pixels rather than drawing on the main thread.
        if !changedFaces.isEmpty {
            let composers = changedFaces.mapValues { Self.composerRequest(from: $0) }
            let neutralComposers = changedFaces.compactMap { id, request -> AvatarRenderer.Request? in
                let previous = preparedFaces[id]
                guard request.mood != .neutral, previous?.request?.avatar != request.avatar || previous?.scale != scale
                else { return nil }
                return Self.composerRequest(from: request, mood: .neutral)
            }
            await avatarRenderer.prepare(Array(changedFaces.values) + Array(composers.values) + neutralComposers)
            for id in chatCache.keys {
                guard let request = composers[id], let image = avatarRenderer.cachedImage(request) else { continue }
                await ComposerCreatureFits.shared.prepareAndWait(image)
            }
            await ScrollQuiet.wait()
        }
        guard !Task.isCancelled, drawSequence == sequence else { return }
        if facesChanged {
            cacheFaces(changedInputs, keeping: Set(faces.keys))
            attentionList.noticeFaces = dockFaces
            filterDrawer?.setFaceImages(dockFaces)
        }
        refreshComposerFaces()
        // The stores may have changed during the wait, as when the reader
        // answers an ask, and `adoptAttention` leaves such a change to this
        // adoption while it runs.
        let attentionChanged = requestedAttention != attentionMembership()
        if attentionChanged { takeWaitingRequests() }
        listUnplacedRequests()
        if facesChanged || attentionChanged { refreshPageSources(withFaces: facesChanged) }
        preparedFaces = faces
        if facesChanged { publishPermissionsFleet() }
        // Built after the creature images above are prepared, so each group's
        // face is a ready image rather than one drawn here on the main thread.
        listAskGroups()
        apply()
        trimDepartedPages()
        // An adoption from a watch notice can bring a moved agent's new route
        // between polls; look it up now rather than at the next poll. The
        // poll's own call still runs the periodic recheck.
        scheduleSessionRouteLookups()
        pictureAgents = rows.compactMap { row in
            row.displayAvatar.map { avatar in
                NotificationPictureWriter.Agent(agentID: row.agent.agentId, avatar: avatar,
                    tint: avatarRenderer.tint(for: avatar, creature: neutralComposerFaces[row.id]))
            }
        }
        updateNotificationPictures()
        // Room posts and notices identify authors by harness/session or agent id.
        // Both resolve the name and the prepared creature through this directory.
        let directory = rows.map { row in
            DirectoryInput(id: row.id, name: row.agent.displayName, residence: row.agent.residence,
                           project: row.agent.project, workspace: row.agent.workspace, computer: holders[row.id],
                           avatar: row.displayAvatar)
        }
        if directory != directoryInputs || facesChanged {
            budgetNames.agents = Dictionary(rows.compactMap { row in
                BudgetNames.displayName(row.agent.displayName, id: row.id).map { name in
                    (row.id, BudgetNames.Agent(name: name, creature: face(for: row.id, needsFocus: false)))
                }
            }, uniquingKeysWith: { first, _ in first })
            budgetNames.staffedProjects = Dictionary(rows.compactMap { row in
                guard let project = row.agent.project, let name = BudgetNames.displayName(project.name, id: project.id)
                else { return nil }
                let workspace = row.agent.workspace.flatMap { BudgetNames.displayName($0.name, id: $0.id) }
                return (project.id, BudgetNames.Project(name: name, workspace: workspace))
            }, uniquingKeysWith: { first, later in first.workspace == nil ? later : first })
            budgetNames.workspaces = Dictionary(rows.compactMap { row in
                row.agent.workspace.flatMap { workspace in
                    BudgetNames.displayName(workspace.name, id: workspace.id).map { (workspace.id, $0) }
                }
            }, uniquingKeysWith: { first, _ in first })
            directoryInputs = directory
            defer { outbox.wordsMayHaveChanged() }
            AgentCreatureDirectory.shared.update(rows.compactMap { row in
                guard let residence = row.agent.residence, let session = residence.session else { return nil }
                let creature = face(for: row.agent.agentId, needsFocus: false)
                return AgentCreatureDirectory.Agent(
                    agentID: row.agent.agentId, name: row.agent.displayName ?? row.agent.agentId,
                    harness: residence.harness, session: session,
                    creature: creature,
                    tint: avatarRenderer.tint(for: row.displayAvatar, creature: creature),
                    projectInformation: row.agent.projectInformation,
                    computerName: Self.computerName(holders[row.agent.agentId] ?? 0, names: computerNames))
            }, others: rows.compactMap { row in
                guard row.agent.residence?.session == nil, let name = row.agent.displayName, !name.isEmpty else { return nil }
                let creature = face(for: row.agent.agentId, needsFocus: false)
                return AgentCreatureDirectory.Entry(
                    agentID: row.agent.agentId, name: name, creature: creature,
                    tint: creature == nil ? .neutral : avatarRenderer.tint(for: row.displayAvatar, creature: creature),
                    projectInformation: row.agent.projectInformation,
                    computerName: Self.computerName(holders[row.agent.agentId] ?? 0, names: computerNames))
            }, projects: Dictionary(rows.compactMap { row in
                row.agent.projectInformation.map { (row.agent.agentId, $0) }
            }, uniquingKeysWith: { first, _ in first }), workspaceNames: budgetNames.workspaces)
            // A request names its Fonso, and the names are known only now.
            updateApprovalLabels()
            if placeRequests() { refreshPageSources(withFaces: false) }
        }
        checkCreatureMoods()
    }

    /// Translate the adopted indexes immediately: Settings compares stable
    /// peer keys, never positions in a potentially reordered computer list.
    private func publishPermissionsFleet() {
        if let mailFleet {
            let names = latestRows.map { SignedKit.MailPage.Fonso(id: $0.id, name: $0.agent.displayName ?? String(localized: .Home.permUnknownFonso)) }
            let homes = Dictionary(names.compactMap { fonso in
                configurationTarget(for: fonso.id, relativeTo: nil)?.0.management.computerID.map { (fonso.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            let complete = fleetStaleSources.isEmpty && !computers.isEmpty && computers.indices.allSatisfy { loader.computerStates[$0] == .answered }
            mailFleet(names, homes, complete)
        }
        guard permissionsFleet != nil else { return }
        let inputs = latestRows.flatMap { row in
            [row.id, row.agent.displayName ?? String(localized: .Home.permUnknownFonso),
             fleetStaleSources.isEmpty ? String(holders[row.id] ?? -1) : "stale",
             dockFaces[row.id].map { String(describing: ObjectIdentifier($0)) } ?? ""]
        }
        guard inputs != permissionsInputs else { return }
        permissionsInputs = inputs
        permissionsFleet?.publish(Dictionary(latestRows.map { row in
            let computerID = fleetStaleSources.isEmpty
                ? holders[row.id].flatMap { computers.indices.contains($0) ? computers[$0].computerID : nil }
                : nil
            return (row.id, PermissionsFleetContext.Agent(
                name: row.agent.displayName ?? String(localized: .Home.permUnknownFonso), computerID: computerID,
                creature: face(for: row.id, needsFocus: false)))
        }, uniquingKeysWith: { first, _ in first }))
    }

    private func prepareSessionRoutes(
        _ rows: [AgentFleetAvatarRow], holders: [String: Int]
    ) -> Set<String> {
        var changed = Set<String>()
        for row in rows {
            guard let residence = chatSession(for: row.agent),
                  let computer = holders[row.id], computers.indices.contains(computer) else { continue }
            if prepareSessionRoute(for: row.id, harness: residence.harness,
                                   session: residence.session, computer: computer).changed {
                changed.insert(row.id)
            }
        }
        return changed
    }

    private func prepareSessionRoute(
        for id: String, harness: String, session: String, computer: Int
    ) -> (binding: SessionRouteBinding, changed: Bool) {
        let previous = sessionRoutes[id]
        if let previous, previous.matches(computer: computer, harness: harness, session: session),
           previous.lifetime.isActive { return (previous, false) }
        previous?.lifetime.invalidate()
        sessionRouteLookups.removeValue(forKey: id)?.cancel()
        let pending = routeRegistry.binding(
            computer: computer, computerID: computers[computer].computerID, harness: harness, session: session)
        sessionRoutes[id] = pending
        routeRegistry.publish(pending, computerID: computers[computer].computerID)
        return (pending, true)
    }

    private func refreshMovedLocation(for id: String) {
        guard movedLocationLookups.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { movedLocationLookups.remove(id) }
            await loader.refreshLocation()
            outbox.mayHaveMoved(id)
            while let adoption = fleetAdoption {
                let sequence = drawSequence
                await adoption.value
                if sequence == drawSequence { break }
            }
            if holders[id] == nil, (chatCache[id] as? AlfonChatViewController)?.readsHaveMoved == true {
                rebuildChatAfterMove(for: id)
            }
            guard let holder = loader.freshlyClaimedHolder(for: id),
                  sessionRoutes[id]?.computer == holder else { return }
            requestSessionRoute(for: id, force: true)
            await sessionRouteLookups[id]?.value
        }
    }

    private func scheduleSessionRouteLookups(force: Bool = false) {
        let rows = Dictionary(latestRows.map { ($0.id, $0.agent) }, uniquingKeysWith: { first, _ in first })
        let hidden = Self.chatsToRead(
            dockOrder: committedOrder.filter { rows[$0]?.residence?.session != nil },
            focusedID: controller?.focusedAgentID, readAt: chatReadAt, now: now(),
            reach: Self.backgroundChatReach, interval: Self.backgroundChatInterval, count: Self.backgroundChatsPerPoll)
        var needed = Set(chatCache.keys).union(hidden)
        if let mountedChatAgentID { needed.insert(mountedChatAgentID) }
        ManagementReadPriority.withBackground {
            for id in needed { requestSessionRoute(for: id, force: force) }
        }
    }

    private func requestSessionRoute(for id: String, force: Bool = false) {
        guard sessionRouteLookups[id] == nil, let binding = sessionRoutes[id],
              !binding.lifetime.readRefusedAfterMove,
              !loader.unavailableForBackgroundReads.contains(binding.computer) else { return }
        if !force, binding.confirmedThisLaunch, let started = binding.lookupStartedAt,
           now().timeIntervalSince(started) < 60 { return }
        let client = computers[binding.computer]
        binding.lookupStartedAt = now()
        // Directory calls never hold up fleet adoption. The captured binding
        // also prevents a lookup for an old conversation from changing its replacement.
        sessionRouteLookups[id] = Task { [weak self] in
            let result = await SessionRouteResolver.lookup(
                client: client, agentID: id, harness: binding.harness, session: binding.session)
            await ScrollQuiet.wait()
            guard let self, !Task.isCancelled, self.sessionRoutes[id] === binding else { return }
            self.sessionRouteLookups[id] = nil
            guard !binding.lifetime.readRefusedAfterMove, !binding.lifetime.chatNotReadable else { return }
            let updated = binding.refreshed(with: result)
            self.routeRegistry.publish(updated, computerID: client.computerID)
            self.publishShareAgents(self.latestRows, holders: self.holders)
            if updated === binding {
                (self.chatCache[id] as? AlfonChatViewController)?.confirmSessionRunner(updated.magicContextRunner)
            }
            let retainedMovedChat = (self.chatCache[id] as? AlfonChatViewController)?.readsHaveMoved == true
            guard updated !== binding || (retainedMovedChat && updated.confirmedThisLaunch && updated.route != nil)
            else { if updated.route != nil { self.outbox.mayHaveMoved(id) }; return }
            self.sessionRoutes[id] = updated
            self.justVerifiedMount = id
            self.rebuildChatAfterMove(for: id)
            self.justVerifiedMount = nil
            self.outbox.mayHaveMoved(id)
        }
    }

    private func sessionReader(for id: String, binding: SessionRouteBinding,
                               over client: any ManagementClient) -> SessionRouteClient {
        binding.reader(over: client, allowsStop: true, onReadMoved: { [weak self, weak binding] in
            guard let self, let binding, self.sessionRoutes[id] === binding else { return }
            (self.chatCache[id] as? AlfonChatViewController)?.showMovedRead()
            self.refreshMovedLocation(for: id)
        }) { [weak self, weak binding] in
            guard let self, let binding, self.sessionRoutes[id] === binding else { return }
            self.requestSessionRoute(for: id, force: true)
            await self.sessionRouteLookups[id]?.value
        }
    }

    private func rebuildChatAfterMove(for agentID: String) {
        let wasLoaded = chatCache[agentID]?.isViewLoaded == true
        let outgoing = chatCache[agentID] as? AlfonChatViewController
        let wasEditing = outgoing?.composerIsFocused == true
        // Ending the edit first saves a word the keyboard was still
        // correcting, so the new chat's draft has it.
        if wasEditing { outgoing?.composerField.resignFirstResponder() }
        outgoing?.invalidateSessionRoute()
        chatCache.removeValue(forKey: agentID)
        chatCacheOrder.removeAll { $0 == agentID }
        chatReadAt[agentID] = nil
        controller?.rebuildChat(for: agentID)
        // Load a previously loaded chat's replacement even off screen, so it
        // resumes transcript reads through the newly resolved service.
        if wasLoaded, chatCache[agentID] == nil {
            chatController(for: agentID).loadViewIfNeeded()
        }
        // Taking the field over in the same pass keeps the keyboard up.
        if wasEditing, let chat = chatCache[agentID] as? AlfonChatViewController,
           chat.viewIfLoaded?.window != nil, chat.composerField.isEditable {
            chat.composerField.becomeFirstResponder()
        }
        scrollToAwaitedMessage()
        openPendingAgentMessage()
    }

    /// The agents the Flows page's filter offers: every agent in the list, by
    /// name, with the computer running it, so a filter on one agent reads only
    /// that computer.
    func flowAgentChoices() -> [FlowsAgentChoice] {
        latestRows.map { row in
            let holder = holders[row.agent.agentId]
            return FlowsAgentChoice(
                id: row.agent.agentId, name: row.agent.displayName ?? row.agent.agentId,
                computerID: holder.flatMap { computers.indices.contains($0) ? computers[$0].computerID : nil })
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Only agents that run on the chosen computer and are found in the agent directory can be invited.
    func roomCreationCandidates(computer: Int) -> [RoomsViewModel.InviteCandidate] {
        latestRows.compactMap { row in
            guard holders[row.agent.agentId] == computer, row.agent.residence?.session != nil,
                  let entry = AgentCreatureDirectory.shared.entry(agentID: row.agent.agentId)
            else { return nil }
            return RoomsViewModel.InviteCandidate(agentID: entry.agentID, name: entry.name,
                author: RoomAuthor(name: entry.name, creature: entry.creature, tint: entry.tint, isSelf: false))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Takes the asks and approval cards the stores hold now.
    private func takeWaitingRequests() {
        let waiting = attention()
        let notReadable = unreadable()
        latestAsks = waiting.asks
        // An ask link in a chat opens only while its ask waits on the reader.
        chatLinks.setWaitingAsks(Set(waiting.asks.map(\.requestID)))
        latestElicitations = waiting.consents
        updateChatApprovals()
        latestUnreadableAsks = notReadable.asks
        latestUnreadableConsents = notReadable.consents
        requestedAttention = attentionMembership()
        attentionIndex = AgentPagePresentation.AttentionIndex(
            rows: latestRows.map(\.agent), asks: latestAsks, consents: latestElicitations,
            unreadableAsks: latestUnreadableAsks, unreadableConsents: latestUnreadableConsents)
        placeRequests()
    }

    /// Writes the notes on the Fonsos' pages. Returns whether one has changed.
    @discardableResult private func placeRequests() -> Bool {
        let names = approvalComputerNames, directory = AgentCreatureDirectory.shared
        let approvals = AgentPagePresentation.pageApprovals(
            consents: latestElicitations, unreadable: latestUnreadableConsents,
            directory: directory, members: .init(memberIDs: computers.map(\.vaultMemberID)),
            computerNames: names, facts: approvalFacts?(names, directory), cache: approvalGlances)
        let placed = Dictionary(HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent)).compactMap { row in
            attentionIndex.needsYou(agentID: row.agentId, approvals: approvals).map { (row.agentId, $0) }
        }, uniquingKeysWith: { first, _ in first })
        guard needsYouByAgent != placed else { return false }
        needsYouByAgent = placed
        return true
    }

    private var approvalComputerNames: [String] {
        computers.allSatisfy { $0.computerID == nil } ? computerNames : computers.indices.map { displayName(at: $0) ?? "" }
    }

    /// Lists every approval card in the bell's approvals section, and, under
    /// "Other requests", the asks no agent's page shows. The other asks are
    /// listed under their agents (`listAskGroups`).
    private func listUnplacedRequests() {
        updateApprovalLabels()
        attentionList.otherAsks = AgentPagePresentation.otherAsks(
            asks: attentionIndex.unplacedAsks, unreadable: attentionIndex.unplacedUnreadableAsks)
    }

    private func updateApprovalLabels() {
        let names = approvalComputerNames, directory = AgentCreatureDirectory.shared
        attentionList.approvals = AgentPagePresentation.attentionApprovals(
            consents: latestElicitations, unreadable: latestUnreadableConsents,
            directory: directory, members: .init(memberIDs: computers.map(\.vaultMemberID)),
            computerNames: names, facts: approvalFacts?(names, directory), cache: approvalGlances)
    }

    /// Lists, in the bell's list, each agent's asks under that agent, with
    /// its face. Built from asks alone: the agent's approval cards are in the
    /// approvals section above (`listUnplacedRequests`). A face is looked up
    /// in the creature images the fleet adoption prepared.
    private func listAskGroups() {
        let groups = HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent)).compactMap { row -> AgentPagePresentation.NeedsYouGroup? in
            let items = (needsYouByAgent[row.agentId] ?? []).filter { item in
                switch item.source {
                case .ask: return true
                case let .unreadable(key): return key.hasPrefix("ask:")
                case .consent: return false
                }
            }
            guard !items.isEmpty else { return nil }
            return .init(agentID: row.agentId, name: row.displayName ?? String(localized: .Home.fonso), items: items)
        }
        attentionList.askGroups = AgentPagePresentation.ordered(groups, .oldestFirst)
        attentionList.faces = Dictionary(attentionList.askGroups.compactMap { group in
            face(for: group.agentID, needsFocus: false).map { (group.agentID, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Fingerprints the fields displayed by the Needs you lists and dock badges,
    /// including request owners. A card or unreadable row can change its words
    /// or owner without changing its id.
    private func attentionMembership() -> [Int] {
        let waiting = attention()
        let notReadable = unreadable()
        func digest(_ body: (inout Hasher) -> Void) -> Int {
            var hasher = Hasher()
            body(&hasher)
            return hasher.finalize()
        }
        func combineCard(_ card: Data?, into hasher: inout Hasher) {
            hasher.combine(card?.count)
            // A card can change what the rules say without changing its Swift fields, for example when it gains a translation.
            card?.withUnsafeBytes { hasher.combine(bytes: $0) }
        }
        return waiting.asks.map { ask in digest {
            $0.combine(0); $0.combine(ask.requestID); $0.combine(ask.revision); $0.combine(ask.round)
            $0.combine(ask.askerAgentID); $0.combine(ask.headAgentId); $0.combine(ask.askerSessionID)
            $0.combine(ask.question); $0.combine(ask.options?.map(\.label)); $0.combine(ask.askedAt)
            $0.combine(ask.blocking); $0.combine(ask.reversibility)
            $0.combine(ask.appParkMark)
            $0.combine(ReviewServices.shared.news.lines(for: ask).row?.text)
        } } + waiting.consents.map { card in digest {
            $0.combine(1); $0.combine(card.id); $0.combine(card.title); $0.combine(card.prompt); $0.combine(card.options.map(\.label))
            $0.combine(card.isPending); $0.combine(card.blockUntilMs); $0.combine(card.materialDamage)
            $0.combine(card.createdAtMs); $0.combine(card.subject.headAgentID); $0.combine(card.subject.agentID)
            $0.combine(card.subject.label); $0.combine(card.subject.viaWorker)
            $0.combine(card.requesterName); $0.combine(card.appliesTo)
            combineCard(card.served?.json, into: &$0)
        } } + notReadable.asks.map { row in digest {
            $0.combine(2); $0.combine(row.id); $0.combine(row.headAgentID)
            $0.combine(row.askerSessionID); $0.combine(row.question)
        } } + notReadable.consents.map { row in digest {
            $0.combine(3); $0.combine(row.id); $0.combine(row.headAgentID); $0.combine(row.prompt); $0.combine(row.expiresAtMs)
            combineCard(row.card, into: &$0)
        } }
    }

    /// Brings the agents' pages, the dock's badges and the bell's list up to
    /// date with the asks and approval cards the stores hold now, between
    /// fleet polls. It waits for the first fleet adoption, which places the
    /// agents: before it, every ask would be listed under "Other requests".
    /// It also does nothing while an adoption runs, because one may not have
    /// prepared a new agent's creature yet, and drawing it here would cost the
    /// main thread. That adoption reads the stores again once it has
    /// (`adoptFleetRows`).
    private func adoptAttention() {
        guard drawSequence > 0, fleetAdoptionsInProgress == 0 else { return }
        takeWaitingRequests()
        listUnplacedRequests()
        refreshPageSources(withFaces: false)
        listAskGroups()
        apply()
        checkCreatureMoods()
    }

    private var boardsRefresh: [Int: Task<Void, Never>] = [:]
    private var chatsRefresh: [Int: Task<Void, Never>] = [:]
    var backgroundReadCount: Int { boardsRefresh.count + chatsRefresh.count }

    /// Optional decoration runs outside the polling task. A slow board or chat
    /// cannot delay another fleet read, and each background pass has one owner.
    func launchBackgroundRefreshes() {
        for computer in computers.indices {
            if boardsRefresh[computer] == nil {
                boardsRefresh[computer] = Task { [weak self] in
                    await ManagementReadPriority.withBackground {
                        await self?.refreshBoardsInBackground(now: self?.now() ?? Date(), computer: computer)
                    }
                    self?.boardsRefresh[computer] = nil
                }
            }
            if chatsRefresh[computer] == nil {
                chatsRefresh[computer] = Task { [weak self] in
                    await ManagementReadPriority.withBackground { await self?.refreshChatsInBackground(computer: computer) }
                    self?.chatsRefresh[computer] = nil
                }
            }
        }
    }

    // MARK: chats in the background

    /// When the background refresh last read each agent's chat, by agent id.
    private var chatReadAt: [String: Date] = [:]
    /// How many places along the dock, the strip of agents' creatures, a chat
    /// may be from the agent the strip is centred on and still be kept fresh.
    static let backgroundChatReach = 2
    /// How many chats each fleet poll reads, and how long each waits between
    /// reads.
    static let backgroundChatsPerPoll = 2
    static let backgroundChatInterval: TimeInterval = 15

    /// Keeps the chats of the agents beside the one the dock rests on fresh,
    /// so the chat the reader moves to next opens on current messages. A chat
    /// built this session is refreshed in place; for any other, the copy kept
    /// on the phone is. Only conversations that can ask the computer for just
    /// what is new are read, so each read costs a few hundred bytes when
    /// nothing changed. The chat of the agent the dock rests on is built and
    /// reads itself.
    private func refreshChatsInBackground(computer: Int? = nil) async {
        let rows = Dictionary(
            latestRows.map { ($0.agent.agentId, $0.agent) }, uniquingKeysWith: { first, _ in first })
        let chosen = Self.chatsToRead(
            dockOrder: committedOrder.filter { rows[$0]?.residence?.session != nil },
            focusedID: controller?.focusedAgentID, readAt: chatReadAt, now: now(),
            reach: Self.backgroundChatReach, interval: Self.backgroundChatInterval,
            count: Self.backgroundChatsPerPoll)
        for agentID in chosen {
            guard !Task.isCancelled else { return }
            guard computer.map({ $0 == (holders[agentID] ?? 0) }) ?? true else { continue }
            guard !loader.unavailableForBackgroundReads.contains(holders[agentID] ?? 0),
                  let residence = rows[agentID]?.residence, let session = residence.session
            else { continue }
            requestSessionRoute(for: agentID)
            guard let binding = sessionRoutes[agentID], binding.route != nil, !binding.lifetime.chatNotReadable else { continue }
            chatReadAt[agentID] = now()
            if let chat = chatCache[agentID] as? AlfonChatViewController {
                await chat.refreshWhileHidden()
                continue
            }
            // A chat never opened on this phone has nothing to bring up to date.
            await ChatListReader.catchUp(
                client: sessionReader(for: agentID, binding: binding, over: client(for: agentID)), session: session,
                harness: residence.harness, copies: AppStores.current.chatCopies)
        }
    }

    /// The chats to read next: those within `reach` of the agent the dock
    /// rests on, nearest first, that haven't been read for `interval`.
    static func chatsToRead(
        dockOrder: [String], focusedID: String?, readAt: [String: Date], now: Date,
        reach: Int, interval: TimeInterval, count: Int
    ) -> [String] {
        guard let focusedID, let focusIndex = dockOrder.firstIndex(of: focusedID) else { return [] }
        let nearby = dockOrder.indices
            .filter { $0 != focusIndex && abs($0 - focusIndex) <= reach }
            // Equally near chats go in dock order, left first.
            .sorted { (abs($0 - focusIndex), $0) < (abs($1 - focusIndex), $1) }
            .map { dockOrder[$0] }
        let due = nearby.filter { id in
            readAt[id].map { now.timeIntervalSince($0) >= interval } ?? true
        }
        return Array(due.prefix(count))
    }

    // MARK: boards in the background

    /// Keeps a copy of each board read on the phone, so an agent's page can
    /// show its last board before the computer answers, even after a launch.
    private let boardSnapshots: BoardSnapshotStore
    /// The revision the computer last reported for each board, by agent,
    /// from the batched check or from a full read since.
    private var servedBoardRevisions: [String: BoardRevision] = [:]
    /// The revision the phone holds for each agent that has no page yet:
    /// read once from the copy kept on the phone, then kept current
    /// by the background reads.
    private var heldBoardRevisions: [String: BoardRevision] = [:]
    /// Agents whose stored copy has been looked up for its version.
    private var storedVersionsLookedUp: Set<String> = []
    /// When the batched version check last ran.
    private var lastBoardCheck: [Int: Date] = [:]
    /// How often, in seconds, every board's version is checked. The computer
    /// takes about 200 ms to check 37 boards, so this costs it about 1.3% of
    /// one core while the app is open.
    static let backgroundBoardCheckInterval: TimeInterval = 15
    /// How many changed boards each fleet poll reads in full.
    static let backgroundBoardsPerPoll = 3
    /// Each computer's board versions watch (`board.versions_watch`), run with
    /// the home screen's other watches. While a computer's watch is open, its
    /// notices read the board on screen (`readShownBoard(on:)`) and start the
    /// checks of its boards' versions (`boardsChanged(on:)`), so the
    /// fifteen-second check leaves that computer out, and its agents' pages
    /// leave their own poll to the watch
    /// (`BoardDetailViewModel.leavesPollToWatch`).
    private let boardWatches = ComputerWatchLoops()
    /// Paces the checks of every board's version that board notices start
    /// (`NoticeReadPacer`), so the watch never makes one more often than the
    /// background check does without one, every fifteen seconds. A busy
    /// computer's prefrontal sends a board notice every few seconds, and each check
    /// batches the agent IDs on that computer.
    private let boardNoticeChecks: NoticeReadPacer
    /// Paces the reads that board notices start of the board on screen to at
    /// most one every three seconds: no more often than the board's page
    /// reads it itself while no watch is open.
    private let shownBoardNoticeReads: NoticeReadPacer
    /// Computers whose version check, started by a notice from their board
    /// watch, is running, and those whose watch sent another notice while it
    /// ran. A notice that arrives during a check is owed one more check, which
    /// starts when the running one ends, so the last check always starts after
    /// the last change a notice reported.
    private var boardChecksRunning: Set<Int> = []
    private var boardChecksOwed: Set<Int> = []
    /// Computers whose last version check, started by a notice from their board
    /// watch, didn't answer or couldn't run. A watch reports each change only
    /// once, so until one of that computer's checks answers, the background
    /// pass checks it and its agents' pages poll, as if its watch weren't open.
    private var boardChecksDue: Set<Int> = []
    /// Version checks are numbered as they start. A check's answer is taken
    /// only if no later check of the same boards was taken first
    /// (`takenBoardCheck`), and `servedByCheck` names the check that last set
    /// each agent's served revision, so a full read that ran meanwhile
    /// leaves that newer version in place.
    private var boardChecksStarted = 0
    private var takenBoardCheck: [Int: Int] = [:]
    private var servedByCheck: [String: Int] = [:]
    /// The boards that a background pass reads now, by agent: whether another
    /// pass has asked for the board meanwhile.
    private var boardsBeingRead: [String: Bool] = [:]

    /// One docked agent's board, by owner identity.
    private struct DockedBoard {
        let agentID: String
        let harness: String
        let session: String
        /// The computer running the agent, as an index into `computers`,
        /// which the board is read from.
        let computer: Int
    }

    /// Keeps every agent's board current and kept on the phone, so the page
    /// the reader scrubs to shows the latest board, and so does the next
    /// launch. Every `backgroundBoardCheckInterval`, one `board.versions` call
    /// (batched if needed) per computer asks for the version of each board
    /// it runs. Only a board whose revision differs from the one the
    /// phone holds is read in full, from the computer running its agent, a
    /// few per poll, nearest the agent the dock rests on first; that agent's
    /// page reads its own board while it is on screen. The boards of a
    /// computer that doesn't offer `board.versions` are read only by their
    /// own pages.
    func refreshBoardsInBackground(now: Date = Date(), computer: Int? = nil) async {
        let docked = dockedBoards(on: computer)
        // A pass skipped while a computer is pending must not postpone its
        // first real version check once it answers.
        guard !docked.isEmpty else { return }
        // A computer whose board watch is open is checked when a notice says
        // its boards changed.
        let toCheck = docked.filter { !boardWatchCovers($0.computer) }
        let checkKey = computer ?? -1
        if !toCheck.isEmpty,
           lastBoardCheck[checkKey].map({ now.timeIntervalSince($0) >= Self.backgroundBoardCheckInterval })
            ?? true {
            lastBoardCheck[checkKey] = now
            let coverage = boardWatches.coverage
            let failed = await checkBoardVersions(of: toCheck)
            let checkedComputers = Set(toCheck.map(\.computer)).subtracting(failed)
            for computer in checkedComputers {
                boardWatches.coverage.answered(computer, through: coverage.pendingHint(computer))
                boardChecksDue.remove(computer)
            }
            // The shown board normally polls on its own. Pass it the checked
            // revision if a matching version would hide a change in session.
            if let (model, revision) = checkedShownBoard(in: toCheck.filter({ checkedComputers.contains($0.computer) })),
               model.needsFullRead(for: revision) {
                await model.refresh(checkedRevision: revision)
            }
        }
        let changed = Set(docked.filter(needsRead).map(\.agentID))
        let chosen = Self.boardsToRead(
            dockOrder: docked.map(\.agentID), focusedID: controller?.focusedAgentID,
            changed: changed, count: Self.backgroundBoardsPerPoll, includesFocused: true)
        let boardsByID = Dictionary(docked.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        for id in chosen {
            guard !Task.isCancelled else { return }
            guard let board = boardsByID[id], needsRead(board) else { continue }
            await readBoardOnce(board)
        }
    }

    /// Whether the computer has another version of the board than the phone.
    private func needsRead(_ board: DockedBoard) -> Bool {
        guard let served = servedBoardRevisions[board.agentID] else { return false }
        // A mounted page can read its own board. The iPad grid still has
        // a highlighted agent, but no page owns that agent's read.
        return pageBoard(for: board)?.isPolling != true && heldRevision(of: board) != served
    }

    /// Two passes can run at the same time, one of the poll and one that a
    /// notice started. A board that one of them reads isn't read by the other;
    /// if it has changed meanwhile, the first one reads it again.
    private func readBoardOnce(_ board: DockedBoard) async {
        guard boardsBeingRead[board.agentID] == nil else {
            boardsBeingRead[board.agentID] = true
            return
        }
        boardsBeingRead[board.agentID] = false
        await readBoard(board)
        if boardsBeingRead.removeValue(forKey: board.agentID) == true, needsRead(board) { await readBoardOnce(board) }
    }

    /// The docked agents' boards, limited to `computer` when one is given.
    /// Computers whose boards can't be read in the background at the moment
    /// are left out.
    private func dockedBoards(on computer: Int? = nil) -> [DockedBoard] {
        let rows = Dictionary(
            latestRows.map { ($0.agent.agentId, $0.agent) }, uniquingKeysWith: { first, _ in first })
        return committedOrder.compactMap { agentID -> DockedBoard? in
            guard computer.map({ $0 == (holders[agentID] ?? 0) }) ?? true else { return nil }
            guard !loader.unavailableForBackgroundReads.contains(holders[agentID] ?? 0),
                  let residence = rows[agentID]?.residence, let session = residence.session
            else { return nil }
            return DockedBoard(
                agentID: agentID, harness: residence.harness, session: session,
                computer: holders[agentID] ?? 0)
        }
    }

    /// Whether `computer`'s board watch keeps its boards current: the watch
    /// is open, and the last version check that one of its notices started has
    /// answered. Then the fifteen-second check leaves the computer out, and its
    /// agents' pages don't poll.
    private func boardWatchCovers(_ computer: Int) -> Bool {
        boardWatches.isOpen(computer) && !boardChecksDue.contains(computer)
            && (!boardWatches.coverage.needsRead(computer) || boardNoticeChecks.isWaiting(computer) ||
                boardChecksRunning.contains(computer))
    }

    /// The version of `agentID`'s board that its computer's board watch
    /// vouches for: the version the last check of that computer's boards
    /// served. The watch vouches only while it keeps those boards current and
    /// no notice has come in since that check started, whether it waits out
    /// its pacing gap or is answered by a check still running. Otherwise a
    /// change may have come after the check, so nothing is vouched for and
    /// the board's page reads it.
    private func watchVouchedBoardRevision(agentID: String) -> BoardRevision? {
        let computer = holders[agentID] ?? 0
        guard boardWatchCovers(computer),
              !boardChecksRunning.contains(computer),
              !boardNoticeChecks.isWaiting(computer),
              pageSources[agentID]?.board != nil
        else { return nil }
        return servedBoardRevisions[agentID]
    }

    /// Builds one computer's board versions watch. Its notices are hints, like
    /// those of the home screen's other watches: whatever versions a notice
    /// lists, it reads the board on screen if that computer runs it
    /// (`readShownBoard(on:)`) and starts a check of that computer's boards
    /// (`boardsChanged(on:)`), each paced to the poll it stands in for.
    private func boardWatchMaker() -> @MainActor (Int, @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let computers = computers
        let now = now
        return { [weak self] index, openChanged in
            WatchLoop(client: computers[index], request: {
                (FedOperation.boardVersionsWatch.rawValue, [:])
            }, apply: { [weak self] body in
                let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: body)
            guard notice.isKnown else {
                throw ManagementCallError(message: "board versions watch sent a \(notice.kind) notice")
            }
            self?.boardWatches.coverage.noticed(index)
                self?.shownBoardNoticeReads.noticed(index) { [weak self] in
                    self?.readShownBoard(on: index)
                }
                self?.boardNoticeChecks.noticed(index) { [weak self] in
                    self?.boardsChanged(on: index)
                }
            }, openChanged: openChanged, now: { now() })
        }
    }

    /// A notice from `computer`'s board watch, for the board on screen: if
    /// that computer runs it and its page is showing it, it is read, naming
    /// the version shown, so an unchanged board costs a few bytes. The page
    /// leaves its own poll to the watch, so this keeps it as fresh as that
    /// poll would, without waiting for the next check of every board.
    private func readShownBoard(on computer: Int) {
        guard let focused = controller?.focusedAgentID,
              let board = dockedBoards(on: computer).first(where: { $0.agentID == focused }),
              let model = pageBoard(for: board), model.isPolling
        else { return }
        Task { await model.refresh() }
    }

    /// A notice from `computer`'s board watch. Its boards' versions are
    /// checked again, one check at a time, so the last check starts after the
    /// last change a notice reported (`checkBoards(on:)`).
    private func boardsChanged(on computer: Int) {
        guard boardChecksRunning.insert(computer).inserted else {
            boardChecksOwed.insert(computer)
            return
        }
        Task { [weak self] in
            repeat {
                self?.boardChecksOwed.remove(computer)
                await self?.checkBoards(on: computer)
            } while self?.boardChecksOwed.contains(computer) == true
            self?.boardChecksRunning.remove(computer)
        }
    }

    /// Checks `computer`'s boards' versions, then reads the board on screen if
    /// it is that computer's and changed: its page leaves its reads to the
    /// watch. The background pass reads the other changed boards, a few at a
    /// time.
    private func checkBoards(on computer: Int) async {
        let docked = dockedBoards(on: computer)
        let hint = boardWatches.coverage.pendingHint(computer)
        guard !docked.isEmpty, !(await checkBoardVersions(of: docked)).contains(computer) else {
            boardChecksDue.insert(computer)
            return
        }
        boardWatches.coverage.answered(computer, through: hint)
        boardChecksDue.remove(computer)
        if let (model, revision) = checkedShownBoard(in: docked), model.heldRevision != revision {
            await model.refresh(checkedRevision: revision)
        }
    }

    private func checkedShownBoard(in docked: [DockedBoard]) -> (BoardDetailViewModel, BoardRevision)? {
        guard let focused = controller?.focusedAgentID,
              let board = docked.first(where: { $0.agentID == focused && $0.computer == (holders[focused] ?? 0) }),
              let model = pageBoard(for: board), model.isPolling,
              let served = servedBoardRevisions[board.agentID]
        else { return nil }
        return (model, served)
    }

    /// Asks for the version of every docked board, batched per computer.
    /// The first time a board is checked, the revision of its stored
    /// copy is looked up too, so a board unchanged since the last launch isn't
    /// read. Returns the computers whose check didn't answer.
    @discardableResult
    private func checkBoardVersions(of docked: [DockedBoard]) async -> Set<Int> {
        var failed = Set<Int>()
        let groups = Dictionary(grouping: docked, by: \.computer)
        for (computer, boards) in groups {
            let client = computers[computer]
            guard await client.isOperationAvailable(FedOperation.boardVersions.rawValue) else { continue }
            let agentIDs = boards.map(\.agentID)
            let unseen = agentIDs.filter { !storedVersionsLookedUp.contains($0) }
            if !unseen.isEmpty {
                let stored = await boardSnapshots.storedRevisions(agentIDs: unseen)
                for agentID in unseen where storedVersionsLookedUp.insert(agentID).inserted {
                    if heldBoardRevisions[agentID] == nil { heldBoardRevisions[agentID] = stored[agentID] }
                }
            }
            boardChecksStarted += 1
            let check = boardChecksStarted
            guard let versions = try? await client.boardVersions(agentIDs: agentIDs) else {
                failed.insert(computer)
                continue
            }
            // The computer answered, so a board watch that found no usable
            // session may open now.
            boardWatches.computerAnswered(computer)
            // A check of the same computer that started after this
            // one, and whose answer was already taken, knows versions at least
            // as new as this one's, so this older answer is dropped.
            guard check > takenBoardCheck[computer, default: 0] else { continue }
            takenBoardCheck[computer] = check
            for agentID in agentIDs where (holders[agentID] ?? 0) == computer {
                servedByCheck[agentID] = check
                if case let .current(revision)? = versions[agentID] {
                    servedBoardRevisions[agentID] = revision
                } else {
                    // A refused board would be refused a full read too, so it
                    // isn't read until a check reports a version for it.
                    servedBoardRevisions[agentID] = nil
                }
            }
        }
        return failed
    }

    /// The revision of the board the phone holds for an agent: its page's, if
    /// the page was made this session, else the one the background reads keep.
    private func heldRevision(of board: DockedBoard) -> BoardRevision? {
        if let model = pageBoard(for: board) { return model.heldRevision }
        return heldBoardRevisions[board.agentID]
    }

    /// The board model of the agent's page, if the page was made this session
    /// and its board is `board`.
    private func pageBoard(for board: DockedBoard) -> BoardDetailViewModel? {
        guard let model = pageSources[board.agentID]?.board,
               model.summary?.session == board.session, model.summary?.harness == board.harness
        else { return nil }
        return model
    }

    /// The changed boards to read next, nearest the dock's focus first. The
    /// focused agent is skipped: its page reads its own board while it is on
    /// screen.
    static func boardsToRead(
        dockOrder: [String], focusedID: String?, changed: Set<String>, count: Int, includesFocused: Bool = false
    ) -> [String] {
        let focusIndex = focusedID.flatMap { dockOrder.firstIndex(of: $0) } ?? 0
        return Array(dockOrder.enumerated()
            .filter { (includesFocused || $0.element != focusedID) && changed.contains($0.element) }
            // Equally near boards go in dock order, left first.
            .sorted {
                (abs($0.offset - focusIndex), $0.offset) < (abs($1.offset - focusIndex), $1.offset)
            }
            .map(\.element)
            .prefix(count))
    }

    /// Reads one agent's board in full. If the agent's page was built this
    /// session, the page takes the board, shows it, and saves the copy on the
    /// phone itself, unless the page started a read of its own meanwhile,
    /// which may be newer. Otherwise only the copy is saved, and the page
    /// shows it when it is built. After a failed read, the board waits for the
    /// next version check.
    private func readBoard(_ board: DockedBoard) async {
        let page = pageBoard(for: board)
        let pageReadsBefore = page?.readsStarted
        let agentID = board.agentID
        let servedBefore = servedByCheck[agentID]
        guard case let .board(state, reply, version)? = try? await computers[board.computer]
            .boardStateRead(agentID: agentID)
        else {
            if (holders[agentID] ?? 0) == board.computer, servedByCheck[agentID] == servedBefore {
                servedBoardRevisions[agentID] = nil
            }
            return
        }
        guard (holders[agentID] ?? 0) == board.computer else { return }
        let revision = version.map { BoardRevision(session: state.sessionID, version: $0) }
        heldBoardRevisions[agentID] = revision
        // The version just read is the newest one known, so the board isn't
        // read again until a check reports a newer one. A check that answered
        // while this read ran may know a newer version, and that one stays.
        if servedByCheck[agentID] == servedBefore { servedBoardRevisions[agentID] = revision }
        // A page shows the board, so it takes it once no scroll moves, as its
        // own reads do (`ScrollQuiet`).
        await ScrollQuiet.wait()
        guard (holders[agentID] ?? 0) == board.computer else { return }
        if let model = pageBoard(for: board) {
            if let page, let pageReadsBefore, model === page {
                model.adopt(state, reply: reply, version: version, ifNoReadSince: pageReadsBefore)
            }
        } else {
            guard latestRows.contains(where: { row in
                row.id == agentID && row.agent.residence?.session == board.session && row.agent.residence?.harness == board.harness
            }) else { return }
            boardSnapshots.save(reply, agentID: agentID)
            recordMoodBoard(.init(lanes: state.laneBlocks), for: agentID)
        }
    }

    /// Tells the rules for the strip's order what has happened, and before that which Fonso is in the middle now, because they place the others
    /// around it. True if the strip has to be drawn anew.
    @discardableResult
    private func sortStrip(_ event: OneList.DockEvent) -> Bool {
        let row = loader.joined
        let shown = filter.isEmpty ? nil
            : filter.apply(to: HomeFleetAssembler.filterRows(from: latestRows.map(\.agent))).map(\.agentID)
        if let focused = controller?.focusedAgentID, focused != row.chosen { row.sortRow(.chosen(fonso: focused), shown: shown) }
        return row.sortRow(event, shown: shown)
    }

    private func apply(_ event: OneList.DockEvent = .rows) {
        guard let controller else { return }
        checkKeptFilter()
        sortStrip(event)
        let row = loader.joined
        let assembly = HomeFleetAssembler.assemble(
            rows: latestRows.map(\.agent),
            pendingAsks: latestAsks,
            elicitations: latestElicitations,
            unreadableAsks: latestUnreadableAsks,
            unreadableConsents: latestUnreadableConsents,
            attentionIndex: attentionIndex,
            order: row.order,
            filter: filter,
            isArchived: { [loader] in loader.absence(of: $0) == .archived },
            face: { [self] row in face(for: row.agentId, needsFocus: false) })
        let items = assembly.dockItems
        filterHidesWaiting = assembly.hidesWaiting
        controller.setFilterMark(filterMark)
        committedOrder = items.map(\.agentID)
        // One that the rules leave out of the row, such as one that rests in the archive, can still be in front of the person.
        let focused = controller.focusedAgentID.flatMap { !row.order.contains($0) && committedOrder.contains($0) ? $0 : nil }
        displayFleet(items, focusedID: focused ?? row.chosen, on: controller)
        schedulePageCreatures()
        openPendingAgentMessage()
        openPendingAgentCall()
    }

    private func displayFleet(_ items: [DockItem], focusedID: String?, on controller: any HomeShell) {
        let time = now()
        let items = dockItemsWithChatStartLines(items, now: time)
        presentedFleet = items
        updateEmptyState()
        if let pad = controller as? PadShellViewController {
            let visibleIDs = Set(items.map(\.agentID))
            pad.chrome.summaries = Dictionary(uniqueKeysWithValues:
                HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent)).compactMap { row in
                    guard visibleIDs.contains(row.agentId) else { return nil }
                    return (row.agentId, PadAgentSummary(
                        state: AgentPagePresentation.stateLine(for: row, now: time, reach: reach(for: row.agentId)),
                        isWorking: AgentPagePresentation.stateLine(for: row, now: time, showingChatStart: false).tone == .working,
                        status: AgentPagePresentation.statusText(
                            row: row, board: pageSources[row.agentId]?.board?.board)))
                })
        }
        controller.setFleet(items, focusedID: focusedID, mainAgentID: committedOrder.first)
    }

    private func dockItemsWithChatStartLines(_ items: [DockItem], now: Date) -> [DockItem] {
        let lines = Dictionary(latestRows.compactMap { row -> (String, String)? in
            guard row.agent.chatStartStatus != nil || row.agent.saysStoppedByError || row.agent.paused != nil else { return nil }
            let state = AgentPagePresentation.stateLine(for: row.agent, now: now, reach: reach(for: row.id))
            return (row.id, state.text)
        }, uniquingKeysWith: { first, _ in first })
        return items.map { item in
            var item = item
            item.chatStartLine = lines[item.agentID]
            return item
        }
    }

    /// A drawer holds notices back, but not from a page opened over it, such
    /// as Settings over the menu: what the reader does there has its notices.
    private func updateToastHold() {
        toasts?.setHeld(drawerCovers && isVisible)
    }

    /// Says why Home is empty while it has no Fonso to show.
    private func updateEmptyState() {
        let state: HomeEmptyState? = if !presentedFleet.isEmpty {
            nil
        } else if !latestRows.isEmpty {
            filter.isEmpty ? nil : .filterMatchesNone
        } else {
            HomeEmptyState(computers: computerStatuses(polled: hasPolledFleet))
        }
        (controller as? HomeViewController)?.emptyState = state
        if let pad = controller as? PadShellViewController, pad.chrome.emptyState != state { pad.chrome.emptyState = state }
    }

    private func takeEmptyAction(_ action: HomeEmptyState.Action) {
        switch action {
        case .showAll: chooseFilter(FleetFilter())
        case .openComputers: controller?.show(.computers)
        }
    }

    /// Works out the computer problems from the latest poll for the attention
    /// list, records when each computer last answered, and tells each agent's
    /// page whether its computer answers.
    private func updateProblems() {
        updateChatApprovals()
        // Read here as well, because the rows kept from the last launch come before the first poll.
        unheardComputers = loader.unheard
        let current = now()
        for index in computers.indices where !unreachableComputers.contains(index) && !unheardComputers.contains(index) {
            lastAnswered[index] = current
        }
        updateProblemLabels(now: current)
        computersList.update(computerStatuses(polled: true))
        for (agentID, source) in pageSources {
            source.setReach(reach(for: agentID))
            updateComputerMove(source)
        }
        if let controller, presentedFleet.contains(where: { $0.chatStartLine != nil }),
           dockItemsWithChatStartLines(presentedFleet, now: current) != presentedFleet {
            displayFleet(presentedFleet, focusedID: controller.focusedAgentID, on: controller)
        }
        for (agentID, controller) in chatCache {
            guard let pane = controller as? EmptyChatPane else { continue }
            let row = latestRows.first { $0.id == agentID }
            pane.content = row.map { emptyChatContent(for: $0.agent, now: current) } ?? .chat
        }
    }

    func updateComputerDisplayNames(_ names: ComputerDisplayNames) {
        guard pairedDisplayNames != names else { return }
        pairedDisplayNames = names
        guard hasAttached else { return }
        let relabeled = attentionList.problems.map { problem in
            guard let name = names.label(for: problem.computerKey) else { return problem }
            return ComputerProblem(computerKey: problem.computerKey, computerName: name, kind: problem.kind,
                                   since: problem.since, holdsFonsos: problem.holdsFonsos)
        }
        if relabeled != attentionList.problems { attentionList.update(problems: relabeled) }
        computersList.relabel(names)
        updateApprovalLabels()
        if placeRequests() { refreshPageSources(withFaces: false) }
        for (agentID, source) in pageSources {
            source.setComputerName(pageComputerName(for: agentID))
            source.setHolderName(holderName(for: agentID))
            source.linkScope.computerName = holders[agentID].flatMap { displayName(at: $0) }
            updateComputerMove(source)
        }
    }

    private func updateProblemLabels(now: Date) {
        attentionList.update(problems: ComputerProblem.problems(
            computers: computers.indices.map { (computers[$0].computerID, displayName(at: $0) ?? "") },
            unreachable: unreachableComputers, unconfirmed: unconfirmedComputers, unpaired: unpairedComputers,
            awaitsContinue: Set(computerAbsences.filter { $0.value == .awaitsContinue }.keys),
            asksStale: asksStale(), approvalsStale: approvalsStale(), holders: holders,
            previous: attentionList.problems, now: now))
    }

    /// The Computers page's statuses from what the polls have found so far.
    /// Before the first poll (`polled` false), each computer is still being
    /// checked.
    private func computerStatuses(polled: Bool) -> [ComputerStatus] {
        ComputerStatus.statuses(
            computers: computers.indices.map { (computers[$0].computerID, Self.computerName($0, names: computerNames) ?? "") },
            polled: polled, unheard: unheardComputers, unreachable: unreachableComputers, unconfirmed: unconfirmedComputers, comingBack: computersComingBack,
            unpaired: unpairedComputers, lastAnswered: lastAnswered, holders: holders, absences: computerAbsences,
            displayNames: pairedDisplayNames)
    }

    /// Whether the computer running an agent answers and has confirmed this app, for its page. An agent
    /// no computer is known to run counts as answering, so its page shows the
    /// agent's own state rather than a computer's silence.
    private func reach(for agentID: String) -> AgentPagePresentation.ComputerReach {
        guard let holder = holders[agentID] else { return .answering }
        if unpairedComputers.contains(holder) { return .unpaired }
        if unconfirmedComputers.contains(holder) { return .unconfirmed }
        guard unreachableComputers.contains(holder) else { return .answering }
        return .silent(lastAnswered: lastAnswered[holder])
    }

    /// Tells the page's move to another computer which computers there are and where the agent is known to live.
    private func updateComputerMove(_ source: AgentPageSource) {
        let machineIDs = ComputerMachineIDs.load()
        source.computerMove.update(name: source.row.displayName ?? source.agentID, fleet: ComputerMoveFleet(
            computers: computers.indices.map { index in
                let isConnected = lastAnswered[index] == nil && !unreachableComputers.contains(index)
                    ? nil : !unreachableComputers.contains(index)
                return .init(client: computers[index], member: computers[index].computerID.flatMap { machineIDs[$0] },
                             name: displayName(at: index), isConnected: isConnected,
                             lastHeard: isConnected == false ? lastAnswered[index] : nil)
            },
            holder: holders[source.agentID], confirmedMember: loader.confirmedMember(of: source.agentID),
            leaving: source.row.computerMove))
    }

    private func holderName(for agentID: String) -> String? {
        guard let holder = holders[agentID] else { return nil }
        return displayName(at: holder) ?? String(localized: .Home.hireUnnamedComputer)
    }

    private func displayName(at index: Int) -> String? {
        guard computers.indices.contains(index) else { return nil }
        if let key = computers[index].computerID { return pairedDisplayNames.label(for: key) }
        return Self.computerName(index, names: computerNames)
    }

    /// A paired computer's name, or nil when it has none.
    static func computerName(_ index: Int, names: [String]) -> String? {
        guard names.indices.contains(index) else { return nil }
        let name = names[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The name an agent's page shows for the computer running it: only with
    /// two or more computers paired, since with one there is nothing to tell
    /// apart, and only when that computer is known and named.
    private func pageComputerName(for agentID: String) -> String? {
        guard computers.count > 1, let holder = holders[agentID] else { return nil }
        return displayName(at: holder)
    }

    private func face(for agentID: String, needsFocus: Bool) -> UIImage? {
        creature(for: agentID, withoutGroundShadow: false)
    }

    /// The agent's creature for the composer's identity slot, drawn without
    /// its ground shadow: the capsule beside it floats, with no ground for a
    /// shadow to fall on.
    private func composerFace(for agentID: String) -> UIImage? {
        creature(for: agentID, withoutGroundShadow: true)
    }

    private func creature(for agentID: String, withoutGroundShadow: Bool) -> UIImage? {
        withoutGroundShadow ? composerFaces[agentID] : dockFaces[agentID]
    }

    private func currentCreatureMoods(at time: Date) -> [String: Mood] {
        Dictionary(latestRows.map { row in
            (row.id, AgentCreatureMood.resolve(
                activity: row.agent.activityNow, activityAtMs: row.agent.activityAtMs,
                needsYou: needsYouByAgent[row.id] != nil, board: moodBoards[row.id], now: time,
                computerAnswers: reach(for: row.id) == .answering))
        }, uniquingKeysWith: { first, _ in first })
    }

    func agentPageRobotInput(for agentID: String) -> AgentPageRobotInput? {
        guard let row = latestRows.first(where: { $0.id == agentID }), let avatar = row.displayAvatar else { return nil }
        return AgentPageRobotInput(avatar: avatar, mood: creatureMoods[agentID] ?? .neutral,
                                   activity: row.agent.activityNow,
                                   requests: Set(needsYouByAgent[agentID, default: []].map(\.id)))
    }

    /// Board changes, attention changes and the clock use the same path as
    /// fleet changes. Let any running fleet adoption finish before redrawing.
    private func checkCreatureMoods() {
        guard creatureMoodCheck == nil, !latestRows.isEmpty else { return }
        creatureMoodCheck = Task { [weak self] in
            while let adoption = self?.fleetAdoption {
                let sequence = self?.drawSequence
                await adoption.value
                if sequence == self?.drawSequence { break }
            }
            guard !Task.isCancelled, let self else { return }
            self.creatureMoodCheck = nil
            let time = self.now()
            let moods = self.currentCreatureMoods(at: time)
            self.scheduleSleepyWake(moods: moods, now: time)
            if moods != self.creatureMoods {
                self.requestFleetAdoption(self.latestRows, force: true)
            }
        }
    }

    private func scheduleSleepyWake(moods: [String: Mood], now time: Date) {
        let boundary = latestRows.compactMap { row -> Date? in
            guard moods[row.id] == .neutral || moods[row.id] == .blocked,
                  let at = row.agent.activityAtMs else { return nil }
            return AgentCreatureMood.sleepBoundary(activityAtMs: at)
        }.min()
        guard boundary != sleepyBoundary else { return }
        sleepyWake?.cancel()
        sleepyWake = nil
        sleepyBoundary = boundary
        guard let boundary else { return }
        // Sleepy starts strictly after the boundary, not at equality.
        let delay = max(0.001, boundary.timeIntervalSince(time) + 0.001)
        sleepyWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.sleepyBoundary = nil
            self.sleepyWake = nil
            self.checkCreatureMoods()
        }
    }

    /// A snapshot the phone already read can contribute lane facts, even if
    /// the versions check finds nothing new to fetch this session.
    private func loadMoodSnapshots() async {
        let unread = latestRows.compactMap { row -> (String, String?)? in
            guard !checkedMoodSnapshots.contains(row.id) else { return nil }
            return (row.id, row.agent.residence?.session)
        }
        guard !unread.isEmpty else { return }
        let snapshots = boardSnapshots
        let sequence = drawSequence
        let stored = await Task.detached(priority: .utility) {
            unread.compactMap { id, session -> (String, AgentCreatureMood.BoardFacts)? in
                guard let data = snapshots.load(agentID: id),
                      let board = try? BoardStateDecoding.presentation(from: data),
                      session == nil || board.sessionID == nil || board.sessionID == session else { return nil }
                return (id, AgentCreatureMood.BoardFacts(lanes: board.laneBlocks))
            }
        }.value
        guard drawSequence == sequence else { return }
        for (id, facts) in stored where !checkedMoodSnapshots.contains(id) { moodBoards[id] = facts }
        checkedMoodSnapshots.formUnion(unread.map(\.0))
    }

    private func recordMoodBoard(_ facts: AgentCreatureMood.BoardFacts?, for id: String) {
        checkedMoodSnapshots.insert(id)
        guard moodBoards[id] != facts else { return }
        moodBoards[id] = facts
        checkCreatureMoods()
    }

    private func watchMoodBoard(_ source: AgentPageSource, id: String) {
        pageMoodWatches[id] = Task { [weak self, weak source] in
            for await (facts, missing) in Observations({ @MainActor [weak source] in
                let model = source?.board
                return (model?.board.map { AgentCreatureMood.BoardFacts(lanes: $0.laneBlocks) }, model?.status == .missing)
            }) {
                guard !Task.isCancelled, let self, let source, self.pageSources[id] === source else { return }
                if facts != nil || missing { self.recordMoodBoard(facts, for: id) }
            }
        }
    }

    /// Swap only the ready images. A failed raster must not make a creature
    /// that is already on screen flash a placeholder.
    private func cacheFaces(_ changes: [String: CreatureFaceInput], keeping ids: Set<String>) {
        dockFaces = dockFaces.filter { ids.contains($0.key) }
        composerFaces = composerFaces.filter { ids.contains($0.key) }
        neutralComposerFaces = neutralComposerFaces.filter { ids.contains($0.key) }
        for (id, input) in changes {
            faceIndexRowVisits += 1
            // A fleet row without a drawable avatar still takes a dock slot.
            guard let request = input.request else {
                dockFaces[id] = nil
                composerFaces[id] = nil
                neutralComposerFaces[id] = nil
                continue
            }
            if let image = avatarRenderer.cachedImage(request) { dockFaces[id] = image }
            if let image = avatarRenderer.cachedImage(Self.composerRequest(from: request)) {
                composerFaces[id] = image
            }
            if preparedFaces[id]?.request?.avatar != request.avatar || preparedFaces[id]?.scale != request.scale {
                neutralComposerFaces[id] = avatarRenderer.cachedImage(Self.composerRequest(from: request, mood: .neutral))
            }
        }
    }

    private static func composerRequest(from dock: AvatarRenderer.Request, mood: Mood? = nil) -> AvatarRenderer.Request {
        AvatarRenderer.Request(avatar: dock.avatar, size: dock.size, scale: dock.scale,
                               mood: mood ?? dock.mood, withoutGroundShadow: true)
    }

    @MainActor enum CreatureConsumer {
        case dock, composer, board, details

        var pointSize: CGFloat {
            switch self {
            case .dock, .composer: AlfonsoDockView.restingDiameter
            case .board: AgentBoardPageController.creaturePointSize
            case .details: AgentDetailsPageController.creaturePointSize
            }
        }
    }

    /// All sizes share the dock's avatar and mood rules; only the composer
    /// removes the ground shadow. Working-state motion belongs to the views.
    static func creatureRequest(
        for row: AgentFleetAvatarRow, consumer: CreatureConsumer, scale: CGFloat, mood: Mood
    ) -> AvatarRenderer.Request? {
        guard let resolved = row.displayAvatar else { return nil }
        let diameter = consumer.pointSize
        return AvatarRenderer.Request(
            avatar: resolved,
            size: CGSize(width: diameter, height: diameter),
            scale: scale,
            mood: mood,
            withoutGroundShadow: consumer == .composer)
    }

    private var creatureScale: CGFloat { displayScale?() ?? controller?.view.window?.screen.scale ?? 3 }

    /// The pager mounts one agent's pages. Also warm the nearby creatures,
    /// which can appear during the next dock gesture.
    static func pageCreatureAgentIDs(dockOrder: [String], focusedID: String?) -> Set<String> {
        guard let focusedID, let center = dockOrder.firstIndex(of: focusedID) else { return [] }
        return Set(dockOrder[max(0, center - 1)...min(dockOrder.count - 1, center + 1)])
    }

    static func pageCreatureRequests(
        rows: [AgentFleetAvatarRow], dockOrder: [String], focusedID: String?, scale: CGFloat, moods: [String: Mood]
    ) -> [AvatarRenderer.Request] {
        let nearby = pageCreatureAgentIDs(dockOrder: dockOrder, focusedID: focusedID)
        return rows.filter { nearby.contains($0.id) }.flatMap { row in
            [CreatureConsumer.board, .details].compactMap {
                creatureRequest(for: row, consumer: $0, scale: scale, mood: moods[row.id] ?? .neutral)
            }
        }
    }

    private func schedulePageCreatures() {
        let focusedID = controller?.focusedAgentID
        for id in Self.pageCreatureAgentIDs(dockOrder: committedOrder, focusedID: focusedID) {
            if let face = composerFace(for: id) { ComposerCreatureFits.shared.prepare(face) }
        }
        let requests = Self.pageCreatureRequests(
            rows: latestRows, dockOrder: committedOrder,
            focusedID: focusedID, scale: creatureScale, moods: creatureMoods)
        guard requests != preparingPageCreatures else { return }
        let missing = pageCreatureTask == nil ? requests.filter { !preparingPageCreatures.contains($0) } : requests
        pageCreatureTask?.cancel()
        preparingPageCreatures = requests
        refreshPageCreatures()
        pageCreatureTask = Task { [weak self, avatarRenderer] in
            await avatarRenderer.prepare(missing)
            await ScrollQuiet.wait()
            guard !Task.isCancelled, let self else { return }
            self.refreshPageCreatures()
            self.pageCreatureTask = nil
        }
    }

    /// Off-screen sources release their large images as focus moves. The LRU
    /// may keep those pixels, but cached page controllers cannot pin them all.
    private func refreshPageCreatures() {
        let nearby = Self.pageCreatureAgentIDs(
            dockOrder: committedOrder, focusedID: controller?.focusedAgentID)
        for id in pageCreatureAgents.union(nearby) {
            guard let source = pageSources[id] else { continue }
            let row = latestRows.first { $0.id == id }
            func image(_ consumer: CreatureConsumer) -> UIImage? {
                guard nearby.contains(id), let row,
                      let request = Self.creatureRequest(for: row, consumer: consumer, scale: creatureScale,
                                                         mood: creatureMoods[id] ?? .neutral)
                else { return nil }
                return avatarRenderer.cachedImage(request)
            }
            source.setPageCreatures(board: image(.board), details: image(.details),
                                    keepMissing: nearby.contains(id) && row?.displayAvatar != nil)
            if !nearby.contains(id) {
                // Detached pages don't react to source changes until they return.
                (boardCache[id] as? AgentBoardPageController)?.releasePageCreature()
                (detailsCache[id] as? AgentDetailsPageController)?.releasePageCreature()
            }
        }
        pageCreatureAgents = nearby
    }

    private func presentFilter() {
        drawers?.present(makeFilter(), from: .trailing)
    }

    private func makeFilter() -> UIViewController {
        // Keyed without assuming unique ids: the rows are the daemon's reply as
        // received, and an agent listed twice must not crash the drawer.
        let faces = Dictionary(latestRows.compactMap { row in
            face(for: row.agent.agentId, needsFocus: false).map { (row.agent.agentId, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let rows = HomeFleetAssembler.filterRows(from: HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent)))
        let drawer = FilterDrawerViewController(filter: filter, rows: rows, faces: faces)
        filterDrawer = drawer
        drawer.onChange = { [weak self] newFilter in self?.chooseFilter(newFilter) }
        return drawer
    }

    /// Shows an agent's board for a tap on its heading in the bell's list,
    /// and closes the list over it. An agent the dock's filter hides is shown
    /// by clearing the filter, since the reader asked for that agent.
    func openAgentBoard(_ agentID: String) {
        attentionList.isPresented = false
        if !committedOrder.contains(agentID), !filter.isEmpty,
           latestRows.contains(where: { $0.agent.agentId == agentID }) {
            chooseFilter(FleetFilter())
        }
        controller?.openBoard(agentID)
    }

    func openAlfonsoPage(_ agentID: String) {
        guard latestRows.contains(where: { $0.id == agentID }) else { return }
        if !committedOrder.contains(agentID), !filter.isEmpty { chooseFilter(FleetFilter()) }
        controller?.openDetails(agentID)
    }

    private func openAgentShells(_ agentID: String, taskID: String? = nil) {
        guard let row = latestRows.first(where: { $0.agent.agentId == agentID }) else { return }
        let source = pageSource(for: row.agent)
        guard source.shells.offer == .offered else { return }
        if let taskID, !source.shells.queueOpeningTask(taskID) { return }
        AgentHistoryPreferences.shared.tab = .shells
        controller?.openDetails(agentID)
    }

    func watchAgentMessageLinks(_ link: PendingLink<AgentMessageRoute>?) {
        agentMessageWatch?.cancel()
        agentMessageLink = link
        agentMessageWatch = link.map { link in
            Task { [weak self] in
                for await _ in Observations({ @MainActor in link.value }) {
                    self?.openPendingAgentMessage()
                }
            }
        }
    }

    func watchAgentCalls(_ link: PendingLink<String>?, revealHome: (() -> Void)? = nil) {
        agentCallWatch?.cancel()
        agentCallStart?.cancel()
        agentCallLink = link
        revealCallHome = revealHome
        agentCallWatch = link.map { link in
            Task { [weak self] in
                for await _ in Observations({ @MainActor in link.value }) {
                    self?.openPendingAgentCall()
                }
            }
        }
    }

    private func openPendingAgentCall() {
        guard let link = agentCallLink, let agentID = link.value, let controller else { return }
        guard latestRows.contains(where: { $0.id == agentID }) else {
            // A cold launch may receive the activity before the fleet arrives.
            // Never keep an unknown callback queued after the initial read.
            if hasPolledFleet { link.value = nil }
            return
        }
        if !isVisible {
            revealCallHome?()
            return
        }
        if !committedOrder.contains(agentID), !filter.isEmpty {
            chooseFilter(FleetFilter())
            return
        }
        guard committedOrder.contains(agentID) else { return }
        revealCallHome?()
        drawers?.dismiss()
        link.value = nil
        agentCallStart?.cancel()
        _ = controller.openChat(agentID)
        agentCallStart = Task { [weak self] in
            await self?.startOpenedAgentCall(agentID)
        }
    }

    /// Whether the call button stands beside this Fonso's name. Until its computer has answered, the last answer counts.
    func offersCall(with agentID: String) -> Bool {
        if let pane = chatCache[agentID] as? EmptyChatPane, pane.content != .chat { return false }
        let chat = chatCache[agentID] as? AlfonChatViewController
        if let chat, !chat.takesFromPhone || chat.isReadOnly { return false }
        return callableFonsos?.offers(agentID, answer: chat?.computerTakesCalls) ?? (chat?.computerTakesCalls == true)
    }

    /// Calls a Fonso from the button beside its name. The button can stand there before the computer has said that it still takes calls, and
    /// then the call begins with that answer.
    func call(_ agentID: String) {
        _ = chatController(for: agentID)
        agentCallStart?.cancel()
        agentCallStart = Task { [weak self] in await self?.startOpenedAgentCall(agentID) }
    }

    var startActivityCall: (AlfonChatViewController) -> Void = { $0.startVoiceCall() }

    private func startOpenedAgentCall(_ agentID: String) async {
        // Right after a start, an agent can be listed before it's known which
        // computer has it, and its chat comes only after that.
        if !(chatCache[agentID] is AlfonChatViewController) {
            await loader.refreshLocation()
            _ = await fleetRoutingAdoption?.value
        }
        // A cold open can still be finding this chat and its route. Wait for
        // those reads once, rather than starting a call on a later fleet retry.
        if case .loading(let read) = directoryChats[agentID] { await read.value }
        if let read = sessionRouteLookups[agentID] { await read.value }
        guard !Task.isCancelled, isVisible, controller?.focusedAgentID == agentID,
              let chat = chatCache[agentID] as? AlfonChatViewController else { return }
        // Let the call button's own availability check finish before using it.
        if !chat.offersVoiceCall {
            chat.refreshCallOffer()
            await chat.callOfferTask?.value
        }
        guard !Task.isCancelled, isVisible, controller?.focusedAgentID == agentID,
              chatCache[agentID] === chat else { return }
        startActivityCall(chat)
    }

    private func openPendingAgentMessage() {
        guard let link = agentMessageLink, let route = link.value else { return }
        if let key = route.verifiedComputerID,
           !PairedComputerList.load().contains(where: { $0.id == key && $0.isComplete }) {
            link.value = nil
            return
        }
        guard let controller, latestRows.contains(where: { $0.agent.agentId == route.agentID }) else { return }
        if !committedOrder.contains(route.agentID), !filter.isEmpty {
            // Applying the filter retries the pending link with the agent in the dock.
            chooseFilter(FleetFilter())
            return
        }
        guard committedOrder.contains(route.agentID) else { return }
        // A tap opens its chat once. The link is done with here, so no later
        // fleet update can bring the reader back to a chat they left.
        link.value = nil
        drawers?.dismiss()
        messageAwaitingRoute = nil
        if let chat = controller.openChat(route.agentID), !chat.routeIsRetrying {
            chat.openAgentMessage(route)
        } else if controller.focusedAgentID == route.agentID {
            messageAwaitingRoute = route
        }
    }

    /// Scrolls to the message a tap named, once the chat it opened has been
    /// rebuilt with a service that can read it.
    private func scrollToAwaitedMessage() {
        guard let route = messageAwaitingRoute,
              let chat = chatCache[route.agentID] as? AlfonChatViewController, !chat.routeIsRetrying else { return }
        messageAwaitingRoute = nil
        chat.openAgentMessage(route)
    }

    /// The reader's choice in the filter drawer: kept for later launches,
    /// and applied to the dock at once.
    func chooseFilter(_ newFilter: FleetFilter) {
        filter = newFilter
        filterChecked = true
        filterStore?.save(newFilter)
        apply(.filter)
    }

    /// Checks a filter kept from an earlier launch against the first agent
    /// list, once: a value no agent carries any more is dropped, and the
    /// filter is kept again without it. Values that leave while the app
    /// runs stay chosen, as they always have.
    private func checkKeptFilter() {
        guard !filterChecked, !latestRows.isEmpty else { return }
        filterChecked = true
        let kept = filter.keepingValuesCarried(by: HomeFleetAssembler.filterRows(from: latestRows.map(\.agent)))
        guard kept != filter else { return }
        filter = kept
        filterStore?.save(kept)
    }

    // MARK: pages

    /// Keeps the boards of agents still in the fleet built, so swiping across
    /// the dock shows them at once.
    private var boardCache: [String: UIViewController] = [:]
    private var boardCacheOrder: [String] = []
    private var warmBoards: [String: AgentBoardPreparation] = [:]
    /// Keep details ready while the dock moves between agents.
    private var detailsCache: [String: UIViewController] = [:]
    private var detailsCacheOrder: [String] = []
    private var departedPages = Set<String>()
    /// Chats are heavy (transcript machinery, cache restore, composer), and
    /// constructing one fresh on every focus change put that cost inside the
    /// dock's deceleration frames — felt as swipe stutter. Recently visited
    /// agents keep their live controllers under a small bound.
    private var chatCache: [String: UIViewController] = [:]
    private var chatCacheOrder: [String] = []
    private static let chatCacheLimit = 5
    /// The computer and session of the last chat built for each agent. What
    /// the reader hadn't sent yet is kept by both, so it has to follow when a
    /// runner switch changes the session or the agent changes computers.
    private var lastBuiltChats: [String: (computer: Int, session: String)] = [:]

    /// A page may still be owned by a shell during a focus or size transition.
    /// Revisit only departures awaiting detachment, never evict still-mounted views.
    private func trimDepartedPages() {
        guard !departedPages.isEmpty, !fleetStaleSources.contains(.identity) else { return }
        for id in Array(departedPages) {
            guard boardCache[id]?.parent == nil, detailsCache[id]?.parent == nil,
                  chatCache[id]?.parent == nil else { continue }
            boardCache[id] = nil
            boardCacheOrder.removeAll { $0 == id }
            warmBoards[id] = nil
            detailsCache[id] = nil
            detailsCacheOrder.removeAll { $0 == id }
            pageSources[id] = nil
            pageMoodWatches.removeValue(forKey: id)?.cancel()
            departedPages.remove(id)
        }
    }

    /// The page data for one agent, made on first use from the latest poll.
    private func pageSource(for row: AgentFleetRow) -> AgentPageSource {
        if let held = pageSources[row.agentId] { return held }
        let source = AgentPageSource(
            row: row, client: client(for: row.agentId), snapshots: boardSnapshots,
            computerName: pageComputerName(for: row.agentId), activity: activity)
        let agentID = row.agentId
        source.writeQuiet = { [weak self] change in
            guard let self else { throw AgentQuietWriteProblem.noHolder }
            if let holder = self.holders[agentID], self.unconfirmedComputers.contains(holder) {
                throw AgentQuietWriteProblem.appNotConfirmed(computer: self.displayName(at: holder))
            }
            return try await self.loader.changeQuiet(change, for: agentID)
        }
        source.leavesBoardPollToWatch = { [weak self] in
            guard let self else { return false }
            return self.boardWatchCovers(self.holders[agentID] ?? 0)
        }
        source.watchVouchedBoardRevision = { [weak self] in
            self?.watchVouchedBoardRevision(agentID: agentID)
        }
        let appearance = avatarRenderer.preparedFace(latestRows.first { $0.id == agentID }.flatMap {
            Self.creatureRequest(for: $0, consumer: .dock, scale: creatureScale, mood: creatureMoods[agentID] ?? .neutral)
        })
        source.update(row: row, needsYou: needsYou(for: row),
                      creature: appearance?.image, tint: appearance?.tint)
        source.updateParkedAsks(attentionIndex.parkedAsks)
        if pageCreatureAgents.contains(agentID) {
            func cached(_ consumer: CreatureConsumer) -> UIImage? {
                preparingPageCreatures.first { $0.avatar.agentId == agentID && $0.size.width == consumer.pointSize }
                    .flatMap(avatarRenderer.cachedImage)
            }
            source.setPageCreatures(board: cached(.board), details: cached(.details))
        }
        source.setReach(reach(for: row.agentId))
        source.setHolderName(holderName(for: row.agentId))
        source.linkScope.computerName = holders[row.agentId].flatMap { displayName(at: $0) }
        source.computerMove.checkPlace = { [weak self] in
            guard let self else { return }
            let loader = self.loader
            Task { [weak self, weak source] in
                await loader.refreshLocation()
                if let self, let source { self.updateComputerMove(source) }
            }
        }
        updateComputerMove(source)
        pageSources[row.agentId] = source
        watchMoodBoard(source, id: agentID)
        return source
    }

    func detailsAgents(for agentID: String) -> DetailsAgents? {
        guard let row = latestRows.first(where: { $0.id == agentID }) else { return nil }
        let rows = HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent))
        let source = pageSource(for: row.agent)
        return DetailsAgents(source: source, fleet: rows,
                            face: { AgentCreatureDirectory.shared.entry(agentID: $0)?.creature },
                            read: { [weak self] id in
            guard let self else { throw CancellationError() }
            let client = self.client(for: id)
            guard await client.isOperationAvailable(FedOperation.agentDetails.rawValue) else { return nil }
            try Task.checkCancellation()
            return try await client.agentDetails(agentId: id, limit: 1)
        })
    }

    /// The project can change without a change of computer. Observe the same
    /// fleet row as Details, even when navigation has rebuilt that screen.
    func currentProjectID(for agentID: String) -> String? {
        guard let row = latestRows.first(where: { $0.id == agentID }) else { return nil }
        return pageSource(for: row.agent).row.project?.id
    }

    func observeProjectHolder(of agentID: String, visit: CatalogProjectModel) {
        projectVisits.setObject(agentID as NSString, forKey: visit)
    }

    private struct ProjectHolderIdentity: Equatable {
        let computer: Data
        let client: ObjectIdentifier
        let project: Data
    }

    private func revokeChangedProjectHolders(in rows: [AgentFleetAvatarRow], holders nextHolders: [String: Int], fresh: Bool) {
        guard projectVisits.count > 0 else { return }
        let wasFresh = fleetStaleSources.isEmpty
        guard wasFresh || fresh else { return }
        func identity(_ agent: String, in rows: [AgentFleetAvatarRow], holders: [String: Int], fresh: Bool) -> ProjectHolderIdentity? {
            guard fresh, let index = holders[agent], computers.indices.contains(index),
                  let client = computers[index] as? FedManagementClient, let key = client.computerID,
                  let project = rows.first(where: { $0.id == agent })?.agent.project?.id else { return nil }
            return ProjectHolderIdentity(computer: Data(key.utf8), client: ObjectIdentifier(client), project: Data(project.utf8))
        }
        // Check only open Project visits, and revoke before either the row or
        // its holder changes. Display names do not participate in this proof.
        for case let visit as CatalogProjectModel in projectVisits.keyEnumerator() {
            guard let agent = projectVisits.object(forKey: visit) as String? else { continue }
            if identity(agent, in: latestRows, holders: holders, fresh: wasFresh)
                != identity(agent, in: rows, holders: nextHolders, fresh: fresh) {
                visit.projectHolderWillChange()
            }
        }
    }

    func configurationTarget(for agentID: String, relativeTo computerID: String?) -> (ConfigurationClient, ConfigurationModel.Agent)? {
        // Use an identified holder; the first paired computer may not hold this Alfonso.
        guard let index = holders[agentID], computers.indices.contains(index),
              let row = latestRows.first(where: { $0.id == agentID })?.agent else { return nil }
        let client = computers[index]
        let name = row.displayName ?? "the Fonso"
        let computer = Self.computerName(index, names: computerNames)
        let target = ConfigurationModel.Agent(id: agentID, name: name, persona: nil, computer: computer,
                                              elsewhere: computerID != nil && client.computerID != computerID,
                                              projectID: row.project?.id,
                                              residenceEpoch: loader.confirmedResidenceEpoch(for: agentID, on: index),
                                              others: Dictionary(latestRows.compactMap { row in
                                                  row.agent.displayName.map { (row.id, $0) }
                                              }, uniquingKeysWith: { first, _ in first }))
        return (ConfigurationClient(management: client), target)
    }

    /// Chat observes the same move model that drives the details card.
    func harnessMove(for agentID: String) -> HarnessMoveModel? {
        guard let row = latestRows.first(where: { $0.id == agentID }) else { return nil }
        return pageSource(for: row.agent).harnessMove
    }

    func setHarnessMoveChat(_ agentID: String?) {
        harnessMoveChatID = agentID
        let next = isSceneActive ? agentID.flatMap { harnessMove(for: $0) } : nil
        guard next !== watchedHarnessMoveChat else { return }
        watchedHarnessMoveChat?.setChatVisible(false)
        watchedHarnessMoveChat = next
        next?.setChatVisible(true)
    }

    /// Hands one poll's agent rows, open asks and approval cards to each held
    /// page whose agent is still in the fleet.
    /// Without `withFaces`, each page keeps the creature it has: drawing one
    /// whose image isn't prepared yet would cost the main thread.
    private func refreshPageSources(withFaces: Bool = true) {
        guard !pageSources.isEmpty else { return }
        let quietMarks = Dictionary(latestRows.compactMap { row in
            QuietMark(row.agent.quiet).map { (row.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let faceRows = withFaces
            ? Dictionary(latestRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        for row in HomeFleetAssembler.uniqueByAgent(latestRows.map(\.agent)) {
            guard let source = pageSources[row.agentId] else { continue }
            source.setTeamQuietMarks(quietMarks)
            let appearance = withFaces ? avatarRenderer.preparedFace(faceRows[row.agentId].flatMap {
                Self.creatureRequest(for: $0, consumer: .dock, scale: creatureScale, mood: creatureMoods[row.agentId] ?? .neutral)
            }) : nil
            source.update(
                row: row, needsYou: needsYou(for: row),
                creature: appearance?.image, tint: appearance?.tint, client: client(for: row.agentId))
            source.updateParkedAsks(attentionIndex.parkedAsks)
            pageSources[row.agentId]?.setComputerName(pageComputerName(for: row.agentId))
            pageSources[row.agentId]?.linkScope.computerName = holders[row.agentId].flatMap { displayName(at: $0) }
            pageSources[row.agentId]?.setReach(reach(for: row.agentId))
            pageSources[row.agentId]?.setHolderName(holderName(for: row.agentId))
            updateComputerMove(source)
        }
        if withFaces { refreshPageCreatures() }
    }

    private func needsYou(for row: AgentFleetRow) -> [AgentPagePresentation.NeedsYouItem]? {
        needsYouByAgent[row.agentId]
    }

    func boardController(for agentID: String) -> UIViewController {
        schedulePageCreatures()
        boardCacheOrder.removeAll { $0 == agentID }
        boardCacheOrder.append(agentID)
        let board = boardCache[agentID] ?? buildBoardController(for: agentID)
        boardCache[agentID] = board
        trimBoardCache(keeping: agentID)
        return board
    }

    func boardDidDetach() { trimBoardCache() }

    private func trimBoardCache(keeping mountingAgent: String? = nil) {
        let focused = controller?.focusedAgentID
        while boardCacheOrder.count > Self.chatCacheLimit,
              let eviction = boardCacheOrder.firstIndex(where: { id in
                  id != focused && id != mountingAgent && boardCache[id]?.parent == nil
              }) {
            boardCache[boardCacheOrder.remove(at: eviction)] = nil
        }
    }

    func prepareBoards(near agentIDs: [String], rowWidth: CGFloat, category: UIContentSizeCategory) {
        let near = Set(agentIDs)
        warmBoards = warmBoards.filter { near.contains($0.key) }
        for id in agentIDs where boardCache[id] == nil {
            guard let row = latestRows.first(where: { $0.id == id }) else { continue }
            let preparation = warmBoards[id] ?? AgentBoardPreparation()
            warmBoards[id] = preparation
            let source = pageSource(for: row.agent)
            let input = source.boardInput(width: rowWidth, category: category, defaults: AppStores.current.settings,
                                          agentName: { [weak self] in self?.boardAgentName($0) })
            _ = preparation.prepare(input, now: now())
        }
    }

    private func boardAgentName(_ agentID: String) -> String? {
        latestRows.first { $0.id == agentID }?.agent.displayName
    }

    func detailsController(for agentID: String) -> UIViewController {
        schedulePageCreatures()
        detailsCacheOrder.removeAll { $0 == agentID }
        detailsCacheOrder.append(agentID)
        let details = detailsCache[agentID] ?? buildDetailsController(for: agentID)
        detailsCache[agentID] = details
        trimDetailsCache(keeping: agentID)
        return details
    }

    func detailsDidDetach() { trimDetailsCache() }

    private func trimDetailsCache(keeping mountingAgent: String? = nil) {
        let focused = controller?.focusedAgentID
        while detailsCacheOrder.count > Self.chatCacheLimit,
              let eviction = detailsCacheOrder.firstIndex(where: { id in
                  id != focused && id != mountingAgent && detailsCache[id]?.parent == nil
              }) {
            detailsCache[detailsCacheOrder.remove(at: eviction)] = nil
        }
    }

    /// Reads the same page data as the agent's board, so both show the same
    /// poll.
    private func buildDetailsController(for agentID: String) -> UIViewController {
        guard let row = latestRows.first(where: { $0.agent.agentId == agentID })
        else { return placeholder(String(localized: .Home.details)) }
        let push = self.push
        let pushConsent = self.pushConsent
        let source = pageSource(for: row.agent)
        let closeSheet = { [weak self] in
            (self?.controller as? PadShellViewController)?.dismissDetails()
        }
        let openWork = workOpener(agentID: agentID, source: source)
        return AgentDetailsPageController(
            source: source,
            openAsk: { requestID in
                closeSheet()
                push(AskRoute(requestID: requestID))
            },
            openConsent: { id in
                closeSheet()
                pushConsent(ElicitationRoute(elicitationID: id))
            },
            openTranscript: { entry in
                openWork(entry).map { open in { closeSheet(); open() } }
            },
            loadSessionDetails: workDetailsLoader(agentID: agentID),
            openBoardNote: openBoardNote.map { open in { note in closeSheet(); open(note) } },
            openClosedAsk: { requestID, computerID in
                closeSheet()
                push(AskRoute(requestID: requestID, computerID: computerID))
            })
    }

    /// What opens one piece of an agent's delegated work, from its details
    /// page or from a shell its worker ran, or nil where the phone can't.
    private func workOpener(
        agentID: String, source: AgentPageSource
    ) -> (AgentWorkEntry) -> (() -> Void)? {
        let pushTranscript = self.pushTranscript
        let pushGraph = self.pushGraph
        return { [weak self, weak source] entry in
            guard let self, let source else { return nil }
            // A consult or campaign is many sessions, so it opens as the
            // chart of how it ran, whose steps open their own transcripts.
            if WorkGraphRoute.opens(entry) {
                let route = WorkGraphRoute(
                    computerKey: self.client(for: agentID).computerID, workID: entry.id,
                    title: AgentHistoryPresentation.title(of: entry), tint: source.tint,
                    ownerName: source.row.displayName, ownerID: agentID)
                return { pushGraph(route) }
            }
            guard let route = self.transcriptRoute(for: entry, agentID: agentID) else { return nil }
            return { pushTranscript(route) }
        }
    }

    /// The route to a piece of work's transcript, read from the computer
    /// running the agent now, or nil when the phone can't open it: work with
    /// no recorded session, a session on a runner Occipital doesn't serve to
    /// the phone yet, or a computer whose client can't send reads to
    /// Occipital.
    private func transcriptRoute(for entry: AgentWorkEntry, agentID: String) -> WorkTranscriptRoute? {
        guard WorkTranscriptRoute.opens(entry), let session = entry.session,
              ModuleRoutedClient.sessionReader(over: client(for: agentID)) != nil
        else { return nil }
        return WorkTranscriptRoute.workerSession(
            session, computerKey: client(for: agentID).computerID, title: AgentHistoryPresentation.title(of: entry))
    }

    private func workDetailsLoader(agentID: String) -> (AgentWorkEntry) -> WorkSessionDetailsLoader? {
        { [weak self] entry in
            guard let self, self.transcriptRoute(for: entry, agentID: agentID) != nil,
                  let session = entry.session,
                  let reader = ModuleRoutedClient.sessionReader(over: self.client(for: agentID))
            else { return nil }
            return { try await session.details(using: reader) }
        }
    }

    private func wireWakeWorkItems(in chat: AlfonChatViewController, source: AgentPageSource) {
        let openTranscript = workOpener(agentID: source.agentID, source: source)
        let loadDetails = workDetailsLoader(agentID: source.agentID)
        let dismissAndOpen: (@escaping () -> Void) -> Void = { [weak chat] action in
            chat?.dismiss(animated: true, completion: action)
        }
        let opener = WakeWorkItemOpener(model: source.details, show: { [weak chat, weak source] entry in
            guard let chat, let source, chat.isInView, chat.viewIfLoaded?.window != nil,
                  chat.presentedViewController == nil else { return }
            let card = AgentWorkCard(entryID: entry.id, entryKind: entry.kind, model: source.details, tint: source.tint,
                                     loadSessionDetails: loadDetails, openTranscript: { entry in
                openTranscript(entry).map { action in { dismissAndOpen(action) } }
            }, names: source.workerNames)
            chat.present(card, animated: true)
        }, toast: { [weak chat, weak toasts] text in
            if chat?.isInView == true { toasts?.show(text) }
        })
        chat.linkScope.openWakeWorkItem = opener.open
        chat.onShortNote = { [weak chat, weak toasts] text in
            if chat?.isInView == true { toasts?.show(text) }
        }
    }

    func chatController(for agentID: String) -> UIViewController {
        defer { requestSessionRoute(for: agentID) }
        if let held = chatCache[agentID] {
            chatCacheOrder.removeAll { $0 == agentID }
            chatCacheOrder.append(agentID)
            return held
        }
        let built = buildChatController(for: agentID)
        chatCache[agentID] = built
        chatCacheOrder.append(agentID)
        trimChatCache()
        if let chat = built as? AlfonChatViewController {
            chat.openChatApproval = { [weak self, weak chat] approval in
                guard let self, let chat else { return }
                self.openChatApproval(approval, for: agentID, in: chat)
            }
            chat.setChatApprovals(approvalRows(for: agentID, in: chat))
            chat.onShown = { [weak self] in self?.loader.sawChat(of: agentID) }
        }
        return built
    }

    private func chatIsInFront(of agentID: String) -> Bool {
        (chatCache[agentID] as? AlfonChatViewController)?.isInFront == true
    }

    /// Only Home has both halves of the join: the card's serving computer and
    /// the current main chat. A worker transcript never owns these links.
    private func updateChatApprovals() {
        guard isSceneForeground, !latestElicitations.isEmpty || !chatApprovalFeeds.isEmpty else { return }
        let stale = approvalsStale()
        let needed = Set(latestElicitations.compactMap { card -> Int? in
            let index = card.computer
            guard card.isPending, card.spendingMedia != nil, computers.indices.contains(index),
                  card.expiresAtMs.map({ Double($0) > now().timeIntervalSince1970 * 1000 }) ?? true,
                  computers[index].computerID != nil, !unreachableComputers.contains(index),
                  !unconfirmedComputers.contains(index), stale[index] != true
            else { return nil }
            return index
        })
        guard !needed.isEmpty || !chatApprovalFeeds.isEmpty else { return }
        for index in Set(chatApprovalFeeds.keys).subtracting(needed) {
            chatApprovalFeeds.removeValue(forKey: index)?.stop()
        }
        for index in needed where chatApprovalFeeds[index] == nil {
            let feed = ChatApprovalFeed(client: computers[index]) { [weak self] in self?.drawChatApprovals() }
            chatApprovalFeeds[index] = feed
            feed.start()
        }
        drawChatApprovals()
    }

    private func drawChatApprovals() {
        for (agentID, page) in chatCache {
            guard let chat = page as? AlfonChatViewController else { continue }
            chat.setChatApprovals(approvalRows(for: agentID, in: chat))
        }
    }

    private func approvalRows(for agentID: String, in chat: AlfonChatViewController) -> [ChatApproval] {
        guard let index = holders[agentID], let feed = chatApprovalFeeds[index],
              let key = computers[index].computerID, chat.client.computerID == key,
              !unreachableComputers.contains(index), !unconfirmedComputers.contains(index),
              approvalsStale()[index] != true,
              chat.routeIsActive, !chat.readsHaveMoved, !chat.chatNotReadable,
              let agent = latestRows.first(where: { $0.id == agentID })?.agent,
              let current = chatSession(for: agent), current.harness == chat.harness, current.session == chat.session
        else { return [] }
        return ChatApproval.matched(feed.rows, pending: attention().consents,
            computer: index, computerID: key, agentID: agentID, name: agent.displayName ?? String(localized: .Home.fonso),
            chat: .init(harness: current.harness, session: current.session), now: now())
    }

    private func openChatApproval(_ approval: ChatApproval, for agentID: String, in chat: AlfonChatViewController) {
        guard let index = holders[agentID], let feed = chatApprovalFeeds[index],
              approvalRows(for: agentID, in: chat).contains(approval) else { return }
        chat.approvalOpen?.cancel()
        chat.approvalOpen = Task { [weak self, weak chat] in
            guard await feed.stillWaiting(approval), !Task.isCancelled,
                  let self, let chat, chat.isInView, chat.chatPageAppeared, self.isSceneActive,
                  self.chatCache[agentID] === chat, self.chatApprovalFeeds[index] === feed,
                  self.approvalRows(for: agentID, in: chat).contains(approval) else { return }
            self.pushConsent(ElicitationRoute(elicitationID: approval.row.cardId, verifiedComputerID: approval.computerID))
        }
    }

    /// The displayed pane owns its gear state; an empty pane has no agent id yet.
    func chatLevelWiring(for agentID: String) -> ChatLevelWiring? {
        let pane = chatCache[agentID]
        return (pane as? AlfonChatViewController)?.levelWiring ?? (pane as? EmptyChatPane)?.levelWiring
    }

    private func trimChatCache() {
        let limit = controller is PadShellViewController ? PadShellViewController.retainedChatCount : Self.chatCacheLimit
        while chatCacheOrder.count > limit {
            let evicted = chatCacheOrder.removeFirst()
            chatCache.removeValue(forKey: evicted)
        }
    }

    private func buildBoardController(for agentID: String) -> UIViewController {
        guard let row = latestRows.first(where: { $0.agent.agentId == agentID })
        else { return placeholder(String(localized: .Home.boardTab)) }
        let push = self.push
        let pushConsent = self.pushConsent
        let source = pageSource(for: row.agent)
        // An agent that is not running still gets its page, which says it is
        // not running and still lists its asks and consent cards.
        let host = AgentBoardPageController(
            source: source, preparation: warmBoards.removeValue(forKey: agentID) ?? AgentBoardPreparation(),
            openAsk: { requestID in push(AskRoute(requestID: requestID)) },
            openConsent: { id in pushConsent(ElicitationRoute(elicitationID: id)) },
            agentName: { [weak self] in self?.boardAgentName($0) },
            agentFace: { [weak self] in self?.face(for: $0, needsFocus: false) },
            openBoardNote: openBoardNote)
        // A confirmed file or artifact link on the board opens in the reader
        // over the page.
        source.openDocument = { [weak host] document, scope, link in
            guard let host else { return }
            ChatDocumentReaderController.open(document, scope: scope, from: link, over: host)
        }
        return host
    }

    /// A chat drawn before its creature is ready can take the first image as
    /// well as later poses. An unchanged image leaves the composer avatar alone.
    private func refreshComposerFaces() {
        for (agentID, page) in chatCache {
            guard let chat = page as? AlfonChatViewController, let face = composerFace(for: agentID),
                  chat.composerIdentityAvatar !== face else { continue }
            chat.composerIdentityAvatar = face
        }
    }

    /// Lists the agents a share can go to for the share sheet: each one with
    /// a session, at the session and computer its chat page opens
    /// (`buildChatController`), in the agent list's order.
    private func publishShareAgents(_ rows: [AgentFleetAvatarRow], holders: [String: Int]) {
        guard let shareTargets else { return }
        let agents = rows.compactMap { row -> ShareTargets.Agent? in
            guard let residence = row.agent.residence, let session = residence.session,
                  let holder = holders[row.agent.agentId],
                  let computer = computers[holder].computerID
            else { return nil }
            return ShareTargets.Agent(
                agentId: row.agent.agentId, name: row.agent.displayName ?? row.agent.agentId,
                computer: computer,
                computerName: Self.computerName(holder, names: computerNames) ?? "",
                session: session, harness: residence.harness,
                route: routeRegistry.shareRoute(computerID: computer, session: session, harness: residence.harness))
        }
        guard agents != sharedAgents else { return }
        sharedAgents = agents
        shareTargets.publishAgents(agents, namesComputers: computers.count > 1)
    }

    private func chatSession(for row: AgentFleetRow) -> (harness: String, session: String)? {
        if let discovered = moveChatHeads[row.agentId], discovered.address == fleetChats[row.agentId] {
            return (discovered.head.harness, discovered.head.session)
        }
        if let residence = row.residence, let session = residence.session {
            return (residence.harness, session)
        }
        guard case .answered(let head?) = directoryChats[row.agentId] else { return nil }
        return (head.harness, head.session)
    }

    private func requestDirectoryChat(for agentID: String) {
        guard directoryChats[agentID] == nil, let holder = holders[agentID],
              computers.indices.contains(holder) else { return }
        let client = computers[holder]
        directoryChats[agentID] = .loading(Task { [weak self] in
            let heads = try? await DirectoryChatSession.readHeads(for: agentID, over: client)
            guard let self, !Task.isCancelled else { return }
            guard let heads else {
                // A refused or failed call is not a directory answer. Try again
                // only if Home has another reason to rebuild the pane.
                self.directoryChats[agentID] = nil
                return
            }
            let head = heads.first
            self.directoryChats[agentID] = .answered(head)
            self.outbox.mayHaveMoved(agentID)
            if heads.count > 1 { self.logMultipleHeadChats(heads.count) }
            guard let head else { return }
            self.prepareSessionRoute(for: agentID, harness: head.harness, session: head.session, computer: holder)
            self.rebuildChatAfterMove(for: agentID)
        })
    }

    /// The chat whose unsent message belongs in the one being built for the
    /// same Fonso: its last one on this computer, or the same session on the
    /// computer it moved from. Another session elsewhere is another
    /// conversation, and keeps its own.
    private func previousChat(of agentID: String, session: String, holder: Int) -> ChatCompositionCache.Place? {
        if let last = lastBuiltChats[agentID], last.computer == holder || last.session == session {
            return (last.session, computers[last.computer].computerID)
        }
        // The Fonso may have moved while the app was closed. A saved draft
        // then still names the session and computer it was written for.
        let here = computers[holder].computerID
        if let saved = compositions.lastSession(ofAgent: agentID, on: here) { return (saved, here) }
        let elsewhere = computers.map(\.computerID).first {
            $0 != here && compositions.lastSession(ofAgent: agentID, on: $0) == session
        }
        return elsewhere.map { (session, $0) }
    }

    /// What a Fonso's chat hasn't sent yet goes along when the Fonso moves to
    /// another computer, even if the chat isn't open. Waiting until it opens
    /// would lose the words when the old computer is removed before that.
    private func carryUnsentWords(of row: AgentFleetAvatarRow) {
        guard let holder = holders[row.id], computers.indices.contains(holder),
              let session = chatSession(for: row.agent)?.session,
              let previous = previousChat(of: row.id, session: session, holder: holder) else { return }
        let computerID = computers[holder].computerID
        guard previous.computer != computerID || previous.session != session else { return }
        compositions.moveComposition(from: previous, to: (session, computerID))
        compositions.noteAgent(row.id, for: session, on: computerID)
    }

    private func buildChatController(for agentID: String) -> UIViewController {
        guard let row = latestRows.first(where: { $0.agent.agentId == agentID }) else {
            return EmptyChatPane(levelWiring: makeChatLevelWiring(agentID: nil))
        }
        guard let residence = chatSession(for: row.agent) else {
            requestDirectoryChat(for: agentID)
            let pane = EmptyChatPane(levelWiring: makeChatLevelWiring(agentID: nil))
            pane.openPlace = openPlace
            pane.content = emptyChatContent(for: row.agent, now: now())
            return pane
        }
        let session = residence.session
        if let holder = holders[agentID] {
            let computerID = computers[holder].computerID
            if let previous = previousChat(of: agentID, session: session, holder: holder) {
                compositions.moveComposition(from: previous, to: (session, computerID))
            }
            compositions.noteAgent(agentID, for: session, on: computerID)
            lastBuiltChats[agentID] = (holder, session)
        }
        // The directory proves the service before any session operation. A
        // still-unresolved binding can show its saved copy without calling prefrontal.
        let client = self.client(for: agentID)
        let previous = prepareSessionRoute(for: agentID, harness: residence.harness,
                                           session: session, computer: holders[agentID] ?? 0).binding
        let binding: SessionRouteBinding
        if previous.lifetime.chatNotReadable {
            binding = previous.reopenedChat()
            sessionRouteLookups.removeValue(forKey: agentID)?.cancel()
            sessionRoutes[agentID] = binding
            routeRegistry.publish(binding, computerID: client.computerID)
        } else {
            binding = previous
        }
        let controller = AlfonChatViewController(
            agentLabel: row.agent.displayName ?? String(localized: .Home.fonso),
            session: session,
            fonso: agentID,
            client: sessionReader(for: agentID, binding: binding, over: client),
            harness: residence.harness,
            levelWiring: makeChatLevelWiring(agentID: agentID),
            computerName: holders[agentID].flatMap { Self.computerName($0, names: computerNames) },
            store: sentMessages,
            outbox: outbox,
            compositions: compositions,
            sessionRoute: binding.route, sessionRunner: binding.magicContextRunner, routeLifetime: binding.lifetime,
            routeLookupPending: !binding.confirmedThisLaunch)
        controller.takesFromPhone = pages.phone
        controller.openComputerMove = { [weak self] in
            self?.latestRows.first { $0.id == agentID }?.agent.computerMove
        }
        // The creature takes the paperclip's slot: the composer's identity
        // control is the agent the conversation belongs to.
        controller.composerIdentityAvatar = composerFace(for: agentID)
        // A tap on that creature opens the agent's creature panel: its model,
        // context and attachment tiles.
        controller.creaturePanelAgentID = agentID
        controller.callAvatar = row.displayAvatar
        controller.callMood = creatureMoods[agentID] ?? .neutral
        // Notes on a file this chat links to go to this agent.
        controller.linkScope.reviewTarget = ReviewTarget(
            agentID: agentID, agentName: row.agent.displayName ?? agentID)
        // An HTML page this chat links to is bundled under this session.
        controller.linkScope.pageSession = PageSession(harness: residence.harness, session: session)
        controller.setReferenceProject(row.agent.projectInformation)
        controller.setChatStartStatus(row.agent.chatStartStatus)
        let details = DetailsRoute(
            computerKey: client.computerID, harness: residence.harness, session: session,
            agentName: row.agent.displayName ?? agentID, tint: pageSource(for: row.agent).tint, agentID: agentID)
        let pushDetails = self.pushDetails
        let openDetails: (DetailsTab?) -> Void = { tab in
            var route = details
            route.runner = binding.magicContextRunner
            route.requestedTab = tab
            pushDetails(route)
        }
        controller.openPlace = openPlace
        controller.openAgentDetails = { openDetails(nil) }
        controller.openAgentContext = { openDetails(.context) }
        controller.pushPeerThread = pushPeerThread
        controller.pushVoiceCall = pushVoiceCall
        let source = pageSource(for: row.agent)
        controller.harnessMove = source.harnessMove
        controller.nextPlan = source.nextPlan
        controller.toolShellsAction = { [weak self] in self?.openAgentShells(agentID) }
        controller.toolShellsModel = source.shells
        controller.toolShellTaskAction = { [weak self] taskID in self?.openAgentShells(agentID, taskID: taskID) }
        controller.linkScope.wakeRoomTitle = wakeRoomTitle
        if let requestWakeRoomList {
            let computerID = client.computerID
            controller.linkScope.requestWakeRoomList = { requestWakeRoomList(computerID) }
        }
        controller.linkScope.openWakeRoom = pushWakeRoom
        controller.linkScope.transcriptAskEngine = transcriptAskEngine
        let push = push
        controller.linkScope.openTranscriptAsk = { push(AskRoute(requestID: $0)) }
        wireWakeWorkItems(in: controller, source: source)
        if binding.lifetime.readRefusedAfterMove { controller.showMovedRead() }
        return controller
    }

    private func makeChatLevelWiring(agentID: String?) -> ChatLevelWiring {
        ChatLevelWiring(agentID: agentID, profile: userProfile, stores: chatLevelStores)
    }

    private func emptyChatContent(for row: AgentFleetRow, now: Date) -> EmptyChatPane.Content {
        if let status = row.chatStartStatus {
            let key = holders[row.agentId].flatMap { computers.indices.contains($0) ? computers[$0].computerID : nil }
            return .start(ChatStartWords(status, on: .init(name: holderName(for: row.agentId), key: key)))
        }
        let state = AgentPagePresentation.stateLine(for: row, now: now, reach: reach(for: row.agentId),
                                                   holderName: holderName(for: row.agentId))
        return .unavailable(state.text)
    }

    private func placeholder(_ title: String) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .title3)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        label.textAlignment = .center
        label.frame = controller.view.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(label)
        return controller
    }
}

private struct DirectoryChatSession: Decodable, Sendable {
    let harness: String
    let session: String
    let role: String?

    private struct Reply: Decodable {
        let sessions: [DirectoryChatSession]
    }

    static func readHeads(for agentID: String, over client: any ManagementClient) async throws -> [Self] {
        let data = try await client.call(method: FedOperation.agentSessions.rawValue,
                                         params: ["agent_id": agentID, "open": true, "limit": 20])
        // The listing orders newest registrations first. The separate
        // agent.session_for_harness lookup still proves the route before use.
        return try JSONDecoder().decode(Reply.self, from: data).sessions.filter { $0.role == nil }
    }
}

final class EmptyChatPane: UIViewController {
    let levelWiring: ChatLevelWiring

    init(levelWiring: ChatLevelWiring) {
        self.levelWiring = levelWiring
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    enum Content: Equatable {
        case chat
        case unavailable(String)
        case start(ChatStartWords)
    }

    /// Opens a place of the app that a reason names.
    var openPlace: ((TroublePlace) -> Void)?

    var content: Content = .chat {
        didSet { if isViewLoaded, oldValue != content { refreshLabels() } }
    }

    private let titleLabel = UILabel()
    private let stateLabel = UILabel()
    private var startNotice: ChatStartNoticeView?

    override func loadView() {
        let paper = UIView()
        paper.backgroundColor = AgentPagePalette.UIColors.paper
        titleLabel.font = .preferredFont(forTextStyle: .title3)
        let meta = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        stateLabel.font = meta.fontDescriptor.withDesign(.rounded)
            .map { UIFont(descriptor: $0, size: 0) } ?? meta
        stateLabel.numberOfLines = 0
        stateLabel.isAccessibilityElement = false
        for label in [titleLabel, stateLabel] {
            label.textColor = AgentPagePalette.UIColors.inkSoft
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            paper.addSubview(label)
        }
        NSLayoutConstraint.activate([
            titleLabel.centerYAnchor.constraint(equalTo: paper.centerYAnchor),
            stateLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor),
        ] + [titleLabel, stateLabel].flatMap { label in
            [label.leadingAnchor.constraint(equalTo: paper.leadingAnchor, constant: 16),
             label.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -16)]
        })
        view = paper
        refreshLabels()
    }

    private func refreshLabels() {
        let title: String
        let body: String?
        switch content {
        case .chat:
            title = String(localized: .Home.emptyChatTitle)
            body = nil
        case let .unavailable(state):
            title = String(localized: .Home.emptyChatNone)
            body = state
        case let .start(words):
            titleLabel.isHidden = true
            stateLabel.isHidden = true
            startNotice = ChatStartNoticeView.show(words, in: view, reusing: startNotice) { [weak self] in self?.openPlace?($0) }
            return
        }
        startNotice?.isHidden = true
        titleLabel.isHidden = false
        titleLabel.text = title
        titleLabel.accessibilityLabel = body.map { "\(title). \($0)" } ?? title
        stateLabel.text = body
        stateLabel.isHidden = body == nil
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
