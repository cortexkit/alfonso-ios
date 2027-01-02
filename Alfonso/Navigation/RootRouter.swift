import SubcFed
import SubcChatAskSupport
import SignedKit
import UIKit

/// Every destination the root container can open. The associated route types
/// keep ids and their originating computer distinct at compile time.
enum RootRoute: Hashable {
    case ask(AskRoute)
    case elicitation(ElicitationRoute)
    case budgets(BudgetsRoute)
    case budgetMediaCheck(BudgetMediaCheckRoute)
    case connections(ConnectionsRoute)
    case mail(MailRoute)
    case botLinks(BotLinksRoute)
    case room(RoomRoute)
    case workTranscript(WorkTranscriptRoute)
    case workGraph(WorkGraphRoute)
    case details(DetailsRoute)
    case catalog(CatalogRoute)
    case catalogProject(CatalogProjectRoute)
    case peerThread(PeerThreadRoute)
    case voiceCall(VoiceCallRoute)
    case computer(ComputerRoute)
    case computerParts(computerKey: String)
    case computerUpdates
    case folderApprovals(FolderApprovalsRoute)
    case phoneOperations(PhoneOperationsRoute)
    case phoneOperationModule(PhoneOperationModuleRoute)
    case phoneOperationGroup(PhoneOperationGroupRoute)
    case lookAndFeel
    case appPermissions
    case permissions(PermissionsRoute)
    case answeredRequest(AnsweredRequestRoute)
    case signIns(SignInsRoute)
    case removedComputerKeys(RemovedComputerKeysRoute)
    case settings(SettingsRoute)
    case storage
    case vaultRecovery
    case personalization
    case profileExpertise
}

/// The one root stack. Its back-swipe delegates are installed once; hosted
/// page bars no longer replace them each time a screen appears.
@MainActor
final class RootNavigationController: UINavigationController {
    override func viewDidLoad() {
        super.viewDidLoad()
        for gesture in [interactivePopGestureRecognizer, interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            gesture.delegate = EdgeSwipeBackDelegate.shared
            gesture.isEnabled = true
        }
    }
}

@MainActor
private final class HostedNavigatorTarget {
    weak var controller: UIViewController?
    weak var navigation: UINavigationController?

    init(navigation: UINavigationController) {
        self.navigation = navigation
    }
}

private final class PushedRoute {
    let route: RootRoute

    init(_ route: RootRoute) { self.route = route }
}

/// Main-actor route construction and external-link draining for the root container.
@MainActor
final class RootRouter: NSObject, UINavigationControllerDelegate {
    let navigation: RootNavigationController
    let environment: AppEnvironment
    let activity: UserActivityMonitor
    let links: RootLinkQueue
    let attentionList = AttentionModel()
    let computersList = ComputersModel()
    private(set) lazy var diagnosticsPages = DiagnosticsPageFactory.live(
        environment: environment, activity: activity, computers: computersList)
    let permissionsFleet = PermissionsFleetContext()
    private let userProfile: UserProfileStore
    private let catalogAccountID: () -> String
    private let makeCatalogVisit: (String) -> CatalogVisit
    private var homeAccountID: String?
    private var catalogVisit: CatalogVisit?
    private var mailNavigation: MailNavigation?
    private var catalogTracking: Task<Void, Never>?
    private let detailsTabs: DetailsTabPreferences
    private let workTranscriptLevelStores: ChatLevelWiring.Stores
    private var profileComputerIDs: Set<String> = []
    private var profileReachability: [Task<Void, Never>] = []
    private enum ProfileRefresh { case always, ifOffline }
    private var queuedProfileRefresh: ProfileRefresh?
    private var permissionDriver: PermissionDriver?
    private var historyDriver: HistoryDriver?
    /// Each open Sign-ins & keys stack shares one model per computer, so a
    /// sign-in's page shows the list its row was opened from.
    private let signInsModels = NSMapTable<NSString, SignInsModel>.strongToWeakObjects()
    let homeCover: HomeCover

    private let pushReport: PushRegistrationReport
    private let pendingAgentCall: PendingLink<String>
    private let projectsPollSleep: (@MainActor (Duration) async -> Void)?
    private let onAddComputer: () -> Void
    private let onRemoveComputer: OpenComputerRemoval?
    private let onUncoverHome: () -> Void
    private let onRevealCallHome: () -> Void
    private let onPresentSecurityNotice: () -> Void
    private let isSecurityNoticePresented: () -> Bool
    private let onCoverageChanged: (Int) -> Void

    private var sceneState: UIScene.ActivationState
    private var homeHost: HomeShellLiveController?
    private var budgetsModel: BudgetsModel?
    /// Names for Budgets pages when no home is installed, kept so the Budgets
    /// page and the media check it opens read the same instance.
    private var fallbackBudgetNames: BudgetNames?
    private var polls: RootSurfacePolls?
    private var tapTask: Task<Void, Never>?
    private var routeTasks: [Task<Void, Never>] = []
    private let pushedRoutes = NSMapTable<UIViewController, PushedRoute>.weakToStrongObjects()
    private var started = false
    #if DEBUG
    private(set) var externalRoutesForTesting: [RootRoute] = []
    var homeCoordinatorForTesting: HomeShellLiveCoordinator? { homeHost?.coordinator }
    func usePermissionsForTesting(_ driver: PermissionDriver) { permissionDriver = driver }
    func useHistoryForTesting(_ driver: HistoryDriver) { historyDriver = driver }
    func useBudgetsModelForTesting(_ model: BudgetsModel) { budgetsModel = model }
    func useDiagnosticsPagesForTesting(_ factory: DiagnosticsPageFactory) { diagnosticsPages = factory }
    #endif

    init(
        environment: AppEnvironment,
        activity: UserActivityMonitor,
        sceneState: UIScene.ActivationState,
        pushReport: PushRegistrationReport,
        pendingAgentCall: PendingLink<String>,
        homeCover: HomeCover,
        projectsPollSleep: (@MainActor (Duration) async -> Void)?,
        confirmationTaps: PendingLink<ConfirmationTap> = PendingLink(),
        profile: UserProfileStore? = nil,
        catalogAccountID: @escaping () -> String = { RemotePairingScope.accountID(account: FedSettings.load()) },
        makeCatalogVisit: ((String) -> CatalogVisit)? = nil,
        workTranscriptLevelStores: ChatLevelWiring.Stores = .shared,
        defaults: UserDefaults = AppStores.current.settings,
        onAddComputer: @escaping () -> Void,
        onRemoveComputer: OpenComputerRemoval? = nil,
        onUncoverHome: @escaping () -> Void,
        onRevealCallHome: @escaping () -> Void,
        onPresentSecurityNotice: @escaping () -> Void,
        isSecurityNoticePresented: @escaping () -> Bool,
        onCoverageChanged: @escaping (Int) -> Void
    ) {
        self.environment = environment
        self.catalogAccountID = catalogAccountID
        detailsTabs = DetailsTabPreferences(defaults: defaults)
        self.workTranscriptLevelStores = workTranscriptLevelStores
        let userProfile = profile ?? UserProfileStore(computers: { [weak environment] in
            environment?.computerClients.map { .init(id: $0.computer.id, client: $0.client) } ?? []
        })
        self.userProfile = userProfile
        self.makeCatalogVisit = makeCatalogVisit ?? { [environment] accountID in
            CatalogVisit(accountID: accountID, driver: environment.catalog,
                         directory: CatalogDirectoryModel(reader: CatalogDirectoryReader(client: CatalogPublicClient()), profile: userProfile))
        }
        self.activity = activity
        self.sceneState = sceneState
        self.pushReport = pushReport
        self.pendingAgentCall = pendingAgentCall
        self.homeCover = homeCover
        self.projectsPollSleep = projectsPollSleep
        self.onAddComputer = onAddComputer
        self.onRemoveComputer = onRemoveComputer
        self.onUncoverHome = onUncoverHome
        self.onRevealCallHome = onRevealCallHome
        self.onPresentSecurityNotice = onPresentSecurityNotice
        self.isSecurityNoticePresented = isSecurityNoticePresented
        self.onCoverageChanged = onCoverageChanged
        links = RootLinkQueue(confirmation: confirmationTaps)
        navigation = RootNavigationController()
        super.init()
        attentionList.accountDeletion = environment.accountDeletion
        if environment.pages.account { attentionList.newComputers = environment.addComputers }
        attentionList.onOpenComputer = { [weak self] key in
            self?.attentionList.isPresented = false
            self?.open(.computer(.computer(computerKey: key)))
        }
        LegacyChatKeySweep.remove(from: defaults)
        navigation.delegate = self
        startTapObservation()
    }

    var home: HomeShellContainerViewController? { homeHost?.container }

    /// The page that removes a computer from the account.
    func openRemoval(of computer: RemoveComputerTarget) { onRemoveComputer?(computer, {}) }

    func startHome() {
        guard !started else { return }
        startTapObservation()
        started = true
        installHome(restoring: [])
    }

    /// The navigation controller remains the same while its home and pushed
    /// screens are rebuilt. A root-level sheet can stay up across the change.
    func replaceHome() {
        guard started else { return }
        let sameAccount = homeAccountID == catalogAccountID()
        var routes: [(route: RootRoute, retained: UIViewController?)] = []
        for controller in navigation.viewControllers.dropFirst() {
            guard let route = pushedRoutes.object(forKey: controller)?.route else { continue }
            switch route {
            // These screens observe changes to the paired list in place.
            // Rebuilding one would let its old controller close the new visit.
            case .catalog, .connections, .signIns:
                if sameAccount { routes.append((route, controller)) }
            case .catalogProject:
                // This page reads from one client. Rebuild it on the new Home
                // and wait for it to confirm which computer runs this Alfonso.
                if sameAccount { routes.append((route, nil)) }
            case .folderApprovals, .computerParts, .computerUpdates:
                if sameAccount { routes.append((route, nil)) }
            default: routes.append((route, nil))
            }
        }
        if !sameAccount {
            stopCatalogPages()
            environment.connections.close()
        }
        let section = sameAccount ? home?.shell?.section : nil
        stopHome()
        installHome(restoring: routes)
        // Adding or removing a computer builds home anew. The person does that on Computers, and stays there.
        if let section {
            home?.loadViewIfNeeded()
            homeHost?.coordinator.showBehindPushedPage(section)
        }
    }

    private func installHome(restoring routes: [(route: RootRoute, retained: UIViewController?)]) {
        homeAccountID = catalogAccountID()
        budgetsModel = nil
        fallbackBudgetNames = nil
        followProfileComputers()
        let host = HomeShellLiveController(
            environment: environment,
            activity: activity,
            sceneState: sceneState,
            push: { [weak self] in self?.open(.ask($0)) },
            pushConsent: { [weak self] in self?.open(.elicitation($0)) },
            openBoardNote: { [weak self] in self?.openBoardNote($0) },
            pushRoom: { [weak self] in self?.open(.room($0)) },
            pushTranscript: { [weak self] in self?.open(.workTranscript($0)) },
            pushGraph: { [weak self] in self?.open(.workGraph($0)) },
            pushDetails: { [weak self] in self?.open(.details($0)) },
            pushPeerThread: { [weak self] in self?.open(.peerThread($0)) },
            pushVoiceCall: { [weak self] in self?.open(.voiceCall($0)) },
            openMenuDestination: { [weak self] destination in
                if destination == .settings { self?.open(.settings(.settings)) }
                if destination == .permissions { self?.open(.permissions(.holders)) }
                if destination == .budgets { self?.open(.budgets(BudgetsRoute())) }
                if destination == .catalog { self?.openCatalog() }
                self?.openMenuDestination(destination)
            },
            openPlace: { [weak self] in self?.open($0) },
            attentionList: attentionList,
            computersList: computersList,
            permissionsFleet: permissionsFleet,
            userProfile: userProfile,
            pushComputer: { [weak self] in self?.open(.computer($0)) },
            pushComputerUpdates: { [weak self] in self?.open(.computerUpdates) },
            openAddComputer: onAddComputer,
            agentMessageLink: links.agentMessage,
            agentCallLink: pendingAgentCall,
            revealCallHome: { [weak self] in self?.revealHomeForCall() })
        homeHost = host
        environment.projects.elicitations.budgetNames = host.coordinator.budgetNames
        if environment.canUsePhoneKeys {
            environment.projects.elicitations.budgetVault = { [weak environment] in environment?.secretsHome }
        }
        host.container.navigationItem.title = String(localized: .Navigation.homeTitle)
        let stack: [UIViewController] = [host.container] + routes.compactMap { entry in
            entry.retained ?? makeController(for: entry.route, in: navigation)
        }
        navigation.setViewControllers(stack, animated: false)
        navigation.setNavigationBarHidden(hidesNavigationBar(for: stack.last ?? host.container), animated: false)
        let polls = RootSurfacePolls(
            environment: environment,
            activity: activity,
            attention: attentionList,
            sleep: projectsPollSleep)
        self.polls = polls
        polls.updateState(sceneState)
        startRouteObservation()
        if let catalogVisit { followCatalog(catalogVisit) }
        onCoverageChanged(navigation.viewControllers.count)
    }

    /// Where a button beside a sentence leads, from any page.
    func open(_ place: TroublePlace) {
        switch place {
        case .signIns: openMenuDestination(.signIns)
        case .permissions: open(.permissions(.holders))
        case .approvals: attentionList.open()
        case let .approval(computerKey, id): open(.elicitation(.init(elicitationID: id, verifiedComputerID: computerKey)))
        case .automations: showAtHome(.flows)
        case .computers: showAtHome(.computers)
        case .fonsos: showAtHome(.alfonsos)
        case let .folderApprovals(computerKey): open(.folderApprovals(.init(computerKey: computerKey)))
        case let .importedChat(computerKey, chat):
            guard let source = environment.computerClients.first(where: { $0.computer.id == computerKey }) else { return }
            let sheet = ImportedChatModelSheet(chat, client: source.client, computer: source.computer.name) { [environment] in
                Task { await environment.projects.refresh() }
            }
            navigation.present(sheet, animated: true)
        }
    }

    private func showAtHome(_ section: HomeSection) {
        homeHost?.coordinator.showBehindPushedPage(section)
        navigation.popToRootViewController(animated: true)
    }

    private func openMenuDestination(_ destination: MenuDrawerViewController.Destination) {
        guard destination == .signIns else { return }
        let (navigator, _) = makeNavigator(in: navigation)
        navigator.open(.signIns(.overview()))
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        if state == .foregroundActive, sceneState != .foregroundActive {
            refreshProfile(.always)
        }
        sceneState = state
        environment.connections.setForeground(state == .foregroundActive)
        if state == .foregroundActive {
            catalogVisit?.driver.appears()
            environment.followInstallations()
        } else if state == .background {
            // Face ID only makes the app inactive, and the person comes back to the same page.
            catalogVisit?.driver.leaves()
        }
        homeHost?.setSceneState(state)
        polls?.updateState(state)
        for case let page as AskRecordScreen in navigation.viewControllers { page.setSceneState(state) }
        for case let page as ElicitationScreen in navigation.viewControllers { page.setSceneState(state) }
        for case let page as BudgetsPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as PermissionsScreen in navigation.viewControllers { page.setSceneState(state) }
        for case let page as SignInsHome in navigation.viewControllers { page.setSceneState(state) }
        for case let page as UnifiedSignInsPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as DetailsScreen in navigation.viewControllers { page.setSceneState(state) }
        for case let page as WorkGraphViewController in navigation.viewControllers { page.setSceneState(state) }
        for case let page as SettingsPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as AppPermissionsPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as ConnectionSettingsView in navigation.viewControllers { page.setSceneState(state) }
        for case let page as FolderApprovalsPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as CatalogProjectPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as DiagnosticsRepairExplanationPage in navigation.viewControllers { page.setSceneState(state) }
        for case let page as ReturningSignInController in navigation.viewControllers { page.setSceneState(state) }
    }

    func stop() {
        environment.connections.close()
        tapTask?.cancel()
        tapTask = nil
        // The environment keeps the Catalog's driver. An installation that is
        // still on its way outlives this router and its scene.
        stopCatalogPages()
        stopHome()
        profileComputerIDs.removeAll()
        queuedProfileRefresh = nil
        started = false
    }

    private func stopHome() {
        closeFolderVisits()
        for task in profileReachability { task.cancel() }
        profileReachability.removeAll()
        permissionDriver = nil
        historyDriver = nil
        signInsModels.removeAllObjects()
        routeTasks.removeAll()
        polls?.cancel()
        polls = nil
        homeHost?.dismantle()
        homeHost = nil
    }

    private func followProfileComputers() {
        let computers = environment.computerClients
        let ids = Set(computers.map(\.computer.id))
        let addedComputer = !ids.isSubset(of: profileComputerIDs)
        profileComputerIDs = ids
        if addedComputer { refreshProfile(.always) }
        profileReachability = computers.map { entry in
            Task { [weak self, client = entry.client] in
                var wasReachable = false
                for await _ in await client.reachabilityChanges() {
                    guard !Task.isCancelled else { break }
                    let state = client.reachabilitySnapshot.state
                    let reachable = state == .ready || state == .answered
                    if reachable && !wasReachable { self?.refreshProfile(.ifOffline) }
                    wasReachable = reachable
                }
            }
        }
    }

    private func refreshProfile(_ request: ProfileRefresh) {
        guard started, !environment.computerClients.isEmpty else { return }
        if request == .ifOffline, !userProfile.offline || userProfile.profile != nil { return }
        guard userProfile.refreshing else { userProfile.refresh(); return }
        if queuedProfileRefresh != nil {
            if request == .always { queuedProfileRefresh = request }
            return
        }
        // A read already in flight took an earlier snapshot of the paired
        // computers. Keep the new request rather than dropping it at pairing.
        queuedProfileRefresh = request
        withObservationTracking {
            _ = userProfile.refreshing
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, let request = self.queuedProfileRefresh else { return }
                self.queuedProfileRefresh = nil
                self.refreshProfile(request)
            }
        }
    }

    func open(_ route: RootRoute, in container: UINavigationController? = nil) {
        let navigation = container ?? navigation
        if case .mail(let route) = route {
            guard route.step == .list else { return }
            let name = homeHost?.coordinator.configurationTarget(for: route.fonso, relativeTo: nil)?.1.name
                ?? String(localized: .Home.permUnknownFonso)
            openMail(.init(id: route.fonso, name: name), in: navigation)
            return
        }
        guard let controller = makeController(for: route, in: navigation) else { return }
        navigation.pushViewController(controller, animated: true)
    }

    func openMail(_ fonso: MailPage.Fonso, in navigation: UINavigationController) {
        guard navigation === self.navigation, mailNavigation == nil, let mails = environment.mails else { return }
        let token = UUID()
        guard let driver = mails.visit(fonso, token: token) else { return }
        let visit = MailNavigation(driver: driver, mails: mails, visit: token, navigation: navigation, openSignIns: { [weak self] key in
            guard let self, signInsScope().sources.contains(where: { $0.computer.key == key }) else { return }
            open(.signIns(.list(computerKey: key)))
        }, end: { [weak self] in self?.mailNavigation = nil })
        mailNavigation = visit
        visit.makePage = { [weak self, weak navigation] route in
            guard let navigation else { return nil }
            return self?.makeController(for: .mail(route), in: navigation) as? MailPageController
        }
        visit.start()
    }

    /// Settings with a stack of its own, for the pages before the first computer.
    func makeSettingsSheet() -> SettingsSheet {
        SettingsSheet { makeController(for: .settings(.settings), in: $0) }
    }

    func openBoardNote(_ note: BoardNoteZoomSource) {
        guard let controller = makeController(for: note.route, in: navigation) else { return }
        controller.preferredTransition = .zoom { _ in note.visibleView() }
        navigation.pushViewController(controller, animated: true)
    }

    /// Notification and toast destinations replace the pushed route, leaving
    /// exactly one Back step to home. Concurrent pushes finish before replacement.
    func openOverHome(_ route: RootRoute) async {
        guard let home else { return }
        await waitForTransition(in: navigation)
        guard !Task.isCancelled, self.home === home else { return }
        guard let controller = makeController(for: route, in: navigation) else { return }
        #if DEBUG
        externalRoutesForTesting.append(route)
        #endif
        closeFolderVisits()
        navigation.setViewControllers([home, controller], animated: true)
        await waitForTransition(in: navigation)
    }

    private func waitForTransition(in navigation: UINavigationController) async {
        guard let coordinator = navigation.transitionCoordinator else {
            await Task.yield()
            return
        }
        await withCheckedContinuation { continuation in
            coordinator.animate(alongsideTransition: nil) { _ in continuation.resume() }
        }
    }

    func revealHomeForCall() {
        closeFolderVisits()
        navigation.popToRootViewController(animated: true)
        onRevealCallHome()
    }

    private func closeFolderVisits() {
        for case let page as FolderApprovalsPage in navigation.viewControllers { page.closeVisit() }
        for case let page as CatalogProjectPage in navigation.viewControllers { page.stop() }
    }

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        navigationController.setNavigationBarHidden(hidesNavigationBar(for: viewController), animated: animated)
        mailNavigation?.willShow(in: navigationController, coordinator: viewController.transitionCoordinator)
        viewController.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self, weak navigationController] context in
            guard context.isCancelled, let self, let navigationController,
                  let from = context.viewController(forKey: .from) else { return }
            navigationController.setNavigationBarHidden(hidesNavigationBar(for: from), animated: false)
        }
    }

    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        navigationController.setNavigationBarHidden(hidesNavigationBar(for: viewController), animated: false)
        if let visit = catalogVisit, !navigationController.viewControllers.contains(where: { $0 === visit.list }) {
            endCatalogVisit()
        }
        mailNavigation?.didShow(in: navigationController)
        onCoverageChanged(navigationController.viewControllers.count)
    }

    private func hidesNavigationBar(for controller: UIViewController) -> Bool {
        if controller is RoomScreenController { return false }
        if controller is WorkGraphViewController || controller is ConversationScreenController
            || controller is WorkTranscriptUnavailableController { return false }
        return true
    }

    private func makeNavigator(in navigation: UINavigationController) -> (ScreenNavigator, HostedNavigatorTarget) {
        let target = HostedNavigatorTarget(navigation: navigation)
        let navigator = ScreenNavigator(
            open: { [weak self, target] route in
                guard let self, let navigation = target.navigation else { return }
                switch route {
                case .lookAndFeel: open(.lookAndFeel, in: navigation)
                case .appPermissions: open(.appPermissions, in: navigation)
                case let .settings(settings): open(.settings(settings), in: navigation)
                case let .computer(computer): open(.computer(computer), in: navigation)
                case let .folderApprovals(route): open(.folderApprovals(route), in: navigation)
                case let .phoneOperations(route): open(.phoneOperations(route), in: navigation)
                case let .phoneOperationModule(route): open(.phoneOperationModule(route), in: navigation)
                case let .phoneOperationGroup(route): open(.phoneOperationGroup(route), in: navigation)
                case .storage: open(.storage, in: navigation)
                case .vaultRecovery: open(.vaultRecovery, in: navigation)
                case .personalization: open(.personalization, in: navigation)
                case let .permissions(permissions): open(.permissions(permissions), in: navigation)
                case let .answeredRequest(route): open(.answeredRequest(route), in: navigation)
                case let .connections(route): open(.connections(route), in: navigation)
                case let .elicitation(route): open(.elicitation(route), in: navigation)
                case let .signIns(route): open(.signIns(route), in: navigation)
                case let .removedComputerKeys(route): open(.removedComputerKeys(route), in: navigation)
                }
            },
            close: { [target] in
                guard let controller = target.controller else { return }
                if controller.presentedViewController != nil {
                    controller.dismiss(animated: true)
                } else if let navigation = target.navigation,
                          navigation.topViewController === controller,
                          navigation.viewControllers.count > 1 {
                    navigation.popViewController(animated: true)
                } else {
                    controller.dismiss(animated: true)
                }
            })
        return (navigator, target)
    }

    func hiringOpener() -> OpenHiringForm {
        { [weak self, toasts = environment.toasts] route, presenter in
            let placement: ToastMessage.Placement = presenter.navigationController is AttentionSheetController ? .bottom : .top
            guard let host = self?.homeHost else {
                toasts.show(HiringWords.formUnavailable, placement: placement)
                return
            }
            host.coordinator.openHire(route, from: presenter, toastPlacement: placement) { [weak self, weak host] in
                host != nil && self?.homeHost === host
            }
        }
    }

    private func makeController(for route: RootRoute, in navigation: UINavigationController) -> UIViewController? {
        let (navigator, target) = makeNavigator(in: navigation)
        let controller: UIViewController
        switch route {
        case let .ask(route):
            if let computerID = route.computerID {
                if let source = environment.computerClients.first(where: { $0.computer.id == computerID }) {
                    controller = RoomVerifiedAskScreen(requestID: route.requestID, client: source.client,
                        computerName: source.computer.name, environment: environment, activity: activity,
                        sceneState: sceneState, navigator: navigator, openHire: hiringOpener())
                } else {
                    controller = AskRecordScreen(requestID: route.requestID, engine: environment.projects.askEngine,
                        environment: environment, activity: activity, sceneState: sceneState,
                         navigator: navigator, problem: .gone(computerName: nil), openHire: hiringOpener(), draftComputerID: computerID)
                }
            } else {
                controller = AskRecordScreen(requestID: route.requestID, engine: environment.projects.askEngine,
                    initial: environment.projects.pendingAsks.first { $0.requestID == route.requestID },
                    computerNames: environment.computerClients.map(\.computer.name), environment: environment,
                    activity: activity, sceneState: sceneState, navigator: navigator, openHire: hiringOpener())
            }
        case let .elicitation(route):
            controller = ElicitationScreen(elicitationID: route.elicitationID, store: environment.projects.elicitations,
                verifiedComputerID: route.verifiedComputerID, computerNames: environment.computerClients.map(\.computer.name),
                sceneState: sceneState,
                navigator: navigator)
        case .budgets:
            controller = makeBudgetsPage(navigator: navigator, navigation: navigation)
        case .budgetMediaCheck:
            let page = BudgetMediaCheckPage(model: BudgetMediaCheckModel(budgets: sharedBudgetsModel()), names: sharedBudgetNames())
            page.close = navigator.close
            controller = page
        case let .connections(route):
            controller = makeConnectionsPage(route, navigator: navigator)
        case let .mail(route):
            guard let mailNavigation, route.fonso == mailNavigation.id else { return nil }
            controller = mailNavigation.make(route)
        case let .botLinks(route):
            guard let visits = environment.botLinks else { return nil }
            let target = homeHost?.coordinator.configurationTarget(for: route.fonso, relativeTo: nil)
            guard let computer = visits.homes[route.fonso] ?? target?.0.management.computerID,
                  let visit = BotLinksVisit(visits, fonso: route.fonso,
                      name: target?.1.name ?? String(localized: .Home.permUnknownFonso), computer: computer) else { return nil }
            controller = BotLinksPageController(route, visits: visits, visit: visit) { [weak self, weak navigation] next in
                guard let navigation else { return }
                self?.open(next, in: navigation)
            }
        case let .room(route):
            controller = RoomScreenController(model: environment.rooms, roomId: route.roomID, targetPostSeq: route.postSeq,
                openAsk: roomAskAction(roomID: route.roomID, in: navigation))
        case let .workTranscript(route):
            controller = WorkTranscriptViewController.make(
                route: route,
                client: environment.computerClients.first { $0.computer.id == route.computerKey }?.client,
                levelWiring: ChatLevelWiring(agentID: nil, levelKey: .workerTranscripts,
                    profile: userProfile, stores: workTranscriptLevelStores),
                pushPeerThread: { [weak self, weak navigation] in
                    guard let navigation else { return }
                    self?.open(.peerThread($0), in: navigation)
                })
        case let .workGraph(route):
            let client = environment.computerClients.first { $0.computer.id == route.computerKey }?.client
            let computerName = environment.computerClients.first { $0.computer.id == route.computerKey }?.computer.name
            controller = WorkGraphViewController(
                route: route,
                client: client,
                computerName: computerName,
                sceneState: sceneState,
                openStep: { [weak self, weak navigation] node in
                    guard let client, ModuleRoutedClient.sessionReader(over: client) != nil,
                          let step = WorkGraphPresentation.transcriptRoute(for: node, computerKey: route.computerKey)
                    else { return nil }
                    return {
                        guard let navigation else { return }
                        self?.open(.workTranscript(step), in: navigation)
                    }
                })
        case let .details(route):
            let coordinator = homeHost?.coordinator
            let details = DetailsScreen(
                route: route,
                client: environment.computerClients.first { $0.computer.id == route.computerKey }?.client,
                computerName: route.computerKey.flatMap { environment.computerDisplayNames.label(for: $0) },
                sceneState: sceneState,
                navigator: navigator,
                agents: route.agentID.flatMap { coordinator?.detailsAgents(for: $0) },
                tab: detailsTabs.opening(route), onTab: { [detailsTabs] tab in
                    if let id = route.agentID { detailsTabs.remember(tab, agentID: id) }
                }, openAlfonso: { [weak self, weak navigation] id in
                    guard let self, let navigation else { return }
                    navigation.popToRootViewController(animated: false)
                    homeHost?.coordinator.openAlfonsoPage(id)
                })
            details.configurationTarget = { [weak coordinator] in
                route.agentID.flatMap { coordinator?.configurationTarget(for: $0, relativeTo: route.computerKey) }
            }
            details.visitMail = { [weak self, weak navigation, weak details] fonso in
                guard let self, let navigation, let mails = environment.mails else { return nil }
                return MailSetupVisit(mails, fonso: fonso) { [weak self, weak navigation, weak details] in
                    guard let details, let navigation, navigation.topViewController === details else { return }
                    self?.open(.mail(.init(fonso: fonso.id, step: .list)), in: navigation)
                }
            }
            details.botLinksVisits = environment.botLinks
            details.openBotLinks = { [weak self, weak navigation, weak details] fonso in
                guard let navigation, let details, navigation.topViewController === details else { return }
                self?.open(.botLinks(.init(fonso: fonso, step: .list)), in: navigation)
            }
            details.flowProfile = userProfile
            if environment.pages.account {
                details.openProject = { [weak self, weak navigation, weak details] project in
                    guard let self, let navigation, let details, navigation.topViewController === details,
                          details.teamProjectID == project.projectID else { return }
                    open(.catalogProject(project), in: navigation)
                }
            }
            let openHire = hiringOpener()
            Task { [weak coordinator, weak details] in
                guard let details else { return }
                await coordinator?.offerDetailsHiring(on: details, open: openHire)
            }
            controller = details
        case let .catalog(route):
            controller = makeCatalogPage(route, navigator: navigator, navigation: navigation)
        case let .catalogProject(route):
            controller = makeCatalogProjectPage(route, navigator: navigator, navigation: navigation)
        case let .peerThread(route):
            controller = PeerThreadPage(
                route: route,
                client: environment.computerClients.first { $0.computer.id == route.computerKey }?.client,
                navigator: navigator,
                openAgent: { [weak self] in
                    self?.navigation.popToRootViewController(animated: false)
                    MentionDisplay.openAgent?(route.otherAgentID)
                })
        case let .voiceCall(route):
            controller = VoiceCallPage(route: route, navigator: navigator)
        case let .computer(route):
            switch route {
            case let .computer(computerKey):
                controller = ComputerScreen(
                    computerKey: computerKey,
                    model: computersList,
                    attention: attentionList,
                    environment: environment, navigator: navigator, pairAgain: onAddComputer,
                    openPlace: { [weak self] in self?.open($0) }, openRemoval: onRemoveComputer,
                    openComputerParts: { [weak self, weak navigation] in
                        guard let navigation else { return }
                        self?.open(.computerParts(computerKey: computerKey), in: navigation)
                    })
            }
        case .computerParts(let key):
            guard environment.computerClients.contains(where: { $0.computer.id == key }),
                  let versions = environment.computerVersions(for: computersList) else { return nil }
            controller = ComputerVersionPartsPage(computerKey: key, versions: versions, close: navigator.close)
        case .computerUpdates:
            guard let versions = environment.computerVersions(for: computersList) else { return nil }
            controller = ComputerUpdatesPage(versions: versions, close: navigator.close)
        case .lookAndFeel:
            controller = LookAndFeelPage(onBack: navigator.close)
        case .appPermissions:
            controller = AppPermissionsPage(access: .live, sceneState: sceneState, onBack: navigator.close)
        case let .folderApprovals(route):
            let key = route.computerKey
            let label = { [environment] in environment.computerDisplayNames.label(for: key) ?? String(localized: .Navigation.theComputerFirst) }
            let binding = environment.pairingLeases.lease(accountID: catalogAccountID(), computerKey: key)
            let driver = binding.map { _ in environment.folderApprovals }
            controller = FolderApprovalsPage(driver: driver, computerKey: key, computerLabel: label,
                                              sceneState: sceneState, navigator: navigator)
        case let .phoneOperations(route):
            controller = PhoneOperationsPage(visit: route.visit, level: .modules, navigator: navigator)
        case let .phoneOperationModule(route):
            controller = PhoneOperationsPage(visit: route.visit, level: .module(route), navigator: navigator)
        case let .phoneOperationGroup(route):
            controller = PhoneOperationsPage(visit: route.visit, level: .group(route), navigator: navigator)
        case .storage:
            controller = StoragePage(close: navigator.close)
        case .vaultRecovery:
            controller = VaultRecoveryPage(close: navigator.close)
        case .personalization:
            controller = PersonalizationPage(store: userProfile, navigator: navigator, content: .profile {
                [weak self, weak navigation] in
                guard let navigation else { return }
                self?.open(.profileExpertise, in: navigation)
            })
        case .profileExpertise:
            controller = PersonalizationPage(store: userProfile, navigator: navigator, content: .expertise {
                AgentCreatureDirectory.shared.projectsByAgentID.values.map {
                    ProfileScope(kind: .project, id: $0.id, name: $0.name)
                }
            })
        case let .permissions(route):
            controller = PermissionsScreen(driver: permissions(), fleet: permissionsFleet, route: route, sceneState: sceneState, navigator: navigator,
                history: route == .holders ? history() : nil)
        case let .answeredRequest(route):
            controller = AnsweredRequestPage(route: route, driver: history(), navigator: navigator, creature: { [permissionsFleet] in
                permissionsFleet.agents[$0]?.creature
            })
        case let .signIns(route):
            controller = makeSignInsPage(route, navigator: navigator)
        case let .removedComputerKeys(route):
            let languages = Bundle.main.preferredLocalizations
            guard let store = AppStores.current.removedComputerKeyLists,
                  let kept = try? store.list(route.computerKey, languages: languages) else { return nil }
            controller = RemovedComputerKeysPage(id: route.computerKey, store: store, kept: kept, languages: languages,
                                                 close: navigator.close)
        case let .settings(route):
            switch route {
            case .settings:
                if environment.pages.personalization { userProfile.refresh() }
                controller = SettingsPage(environment: environment, sceneState: sceneState, navigator: navigator)
            case .deleteAccount:
                let email = AccountEmailStore().email ?? ""
                let accountID = DeviceTokenStore().load().flatMap(AccountClient.accountULID(fromDeviceToken:)) ?? ""
                let flow = AccountDeletionRequestFlow(email: email, accountID: accountID,
                    client: AccountClient(deletionGate: environment.deletionGate), toasts: environment.toasts,
                    rememberPending: { [environment] in environment.accountDeletion?.rememberRequestedDeletion($0) },
                    readAgain: { [environment] in await environment.accountDeletion?.isWaitingAfterReading() ?? false })
                controller = AccountDeletionRequestPage(flow: flow,
                    availability: environment.loginModel?.availability ?? .emailOnly, close: navigator.close)
            case .diagnostics:
                controller = diagnosticsPages.makeOverview(sceneState: sceneState,
                    isPushed: true, onNavigate: navigator.openDiagnosticsPage, onBack: navigator.close)
            case let .diagnosticsPage(route):
                guard let page = diagnosticsPages.makePage(for: route, onNavigate: navigator.openDiagnosticsPage,
                                                            onBack: navigator.close, sceneState: sceneState) else { return nil }
                controller = page
            case .experiments:
                guard environment.diagnosticsVisibility.canOpenExperiments else { return nil }
                controller = ExperimentsPage(navigator: navigator)
            case .experimentMeasurement:
                guard environment.diagnosticsVisibility.canOpenExperiments else { return nil }
                controller = AvatarStageMeasurementController(
                    heldAgentIDs: { [environment] in environment.avatarStageAgentIDs() }, close: navigator.close)
            case .licenses:
                controller = LicensesPage(navigator: navigator)
            case let .license(notice):
                controller = LicenseProjectPage(notice: notice, onBack: navigator.close)
            }
        }
        target.controller = controller
        if navigation === self.navigation { pushedRoutes.setObject(PushedRoute(route), forKey: controller) }
        return controller
    }

    private func signInsScope() -> UnifiedSignInsModel.Scope {
        let account = catalogAccountID()
        let connections = environment.connections
        // A transport replacement can change the client but not the paired keys.
        let live = environment.computerClients
        let sources: [PermissionsComputer] = if !environment.deletionGate.isDeleted && homeAccountID == account {
            connections.computerIDs.compactMap { key in
                guard let source = connections.source(forComputerID: key) else { return nil }
                if let client = source.client as? FedManagementClient {
                    guard client.pairingLifetime.isCurrent,
                          live.contains(where: { $0.computer.id == key && $0.client === client }) else { return nil }
                }
                return source
            }
        } else { [] }
        let names = ComputerDisplayNames(names: Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) }))
        return .init(account: account, accountVisit: ObjectIdentifier(connections.accountVisit), sources: sources.map {
            .init(computer: SignInsComputer(key: $0.id, name: names.label(for: $0.id) ?? String(localized: .Navigation.theComputerFirst)), client: $0.client)
        })
    }

    private func makeSignInsPage(_ route: SignInsRoute, navigator: ScreenNavigator) -> UIViewController {
        switch route {
        case let .overview(tab):
            let accountVisit = ObjectIdentifier(environment.connections.accountVisit)
            let visit = UnifiedSignInsModel { [weak self] in
                self?.signInsScope() ?? .init(account: "", accountVisit: accountVisit, sources: [])
            }
            let list = UnifiedSignInsPage(model: visit, foreground: sceneState == .foregroundActive,
                                          keyLists: AppStores.current.removedComputerKeyLists, navigator: navigator)
            return SignInsHome(signIns: list, tab: tab, makeSecrets: environment.canUsePhoneKeys ? { [weak self, environment] onAdd in
                SecretsScreen(model: environment.secrets, onAddActionChanged: onAdd, flows: environment.flows,
                              sceneState: self?.sceneState ?? .foregroundActive, onEdit: { [weak self] entry, model in
                    self?.openKeyEdit(entry, in: model, navigator: navigator)
                })
            } : nil, close: navigator.close)
        case let .entry(visit, entry):
            return UnifiedSignInsPage(model: visit, entryID: entry, foreground: sceneState == .foregroundActive, navigator: navigator)
        case let .editKey(route): return KeyEditPage(visit: route.visit, close: navigator.close)
        case .list, .signIn, .cost, .access: break
        }
        guard let key = route.computerKey else { preconditionFailure("A source page needs its computer key") }
        let scope = signInsScope()
        let source = scope.sources.first { $0.computer.key == key }
        let sourceIdentity = source?.identity
        let scopeIdentity = scope.identity
        let binding = route.binding
        let dispatchAllowed: @Sendable () -> Bool
        if let fed = source?.client as? FedManagementClient {
            dispatchAllowed = environment.signInDispatchCheck(on: fed, accountID: scope.account) ?? { false }
        } else {
            let hasFixtureSource = source != nil
            dispatchAllowed = { hasFixtureSource }
        }
        let model: SignInsModel
        if let cached = signInsModels.object(forKey: key as NSString), cached.isCurrent, cached.binding == binding {
            model = cached
        } else {
            model = SignInsModel(computer: source?.computer ?? SignInsComputer(key: key, name: String(localized: .Navigation.theComputerFirst)),
                                  paired: scope.sources.map(\.computer), client: source?.client ?? UnpairedSignInsClient(),
                                  binding: binding, isCurrent: { [weak self] in
                guard let sourceIdentity, let current = self?.signInsScope(), current.identity.account == scopeIdentity.account,
                      current.identity.accountVisit == scopeIdentity.accountVisit else { return false }
                if let binding { return current.identity.includes(binding.scope) && binding.row.computerKey == key }
                return current.sources.first { $0.computer.key == key }?.identity == sourceIdentity
            }, dispatchAllowed: dispatchAllowed)
            signInsModels.setObject(model, forKey: key as NSString)
        }
        switch route {
        case .list:
            return SignInsListPage(model: model, openRow: { [weak self] row in
                guard let scope = self?.signInsScope(), scope.sources.contains(where: { $0.identity == sourceIdentity }) else { return }
                let binding = UnifiedSignInsModel.RowBinding(scope: scope.identity.requiring([key]), row: .init(computerKey: key, row: row))
                navigator.open(.signIns(.signIn(computerKey: key, rowID: row.id, binding: binding)))
            }, close: navigator.close)
        case let .signIn(_, rowID, _), let .cost(_, rowID):
            let page = SignInPage(model: model, rowID: rowID, asksCost: route == .cost(computerKey: key, rowID: rowID),
                openAccess: { navigator.open(.signIns(.access(computerKey: key, rowID: rowID, grantID: $0, binding: binding))) },
                openComputer: { navigator.open(.signIns(.list(computerKey: $0.key))) }, close: navigator.close)
            if environment.botLinks != nil {
                page.reviewBotDeletion = { [weak self] row in
                    guard let self, let visits = environment.botLinks, let provider = row.providerID else {
                        return (.unavailable, { false })
                    }
                    let paired = Set(environment.connections.computerIDs)
                    let scope = signInsScope().identity
                    let peers = paired.sorted().compactMap(visits.pairedPeer)
                    let prepared = await BotLinksTokenDeletion.prepare(provider: provider, key: row.id, peers: peers,
                        isEveryonePaired: peers.count == paired.count, names: AgentCreatureDirectory.shared.namesByAgentID)
                    return (prepared, { [weak self] in
                        guard let self else { return false }
                        return signInsScope().identity == scope && Set(environment.connections.computerIDs) == paired
                    })
                }
            }
            return page
        case let .access(_, rowID, grantID, _):
            return SignInAccessPage(model: model, rowID: rowID, grantID: grantID, close: navigator.close)
        case .overview, .entry, .editKey: preconditionFailure("Not a source page")
        }
    }

    private func openKeyEdit(_ entry: SecretListEntry, in model: SecretsViewModel, navigator: ScreenNavigator) {
        guard let session = model.session, let home = model.home.home,
              let current = model.entries.first(where: { $0.id == entry.id && $0.incarnation == entry.incarnation }),
              let card = model.editCard(for: current), card.offerEdit, !card.dim else { return }
        let lease = environment.pairingLeases.lease(accountID: catalogAccountID(), computerKey: home.computerKey)
        if let client = session.keyEditConnection {
            guard let lease, lease.isLive, lease.client === client else { return }
        }
        guard let visit = KeyEditVisit(entry: current, model: model, lease: lease) else { return }
        navigator.open(.signIns(.editKey(.init(visit: visit))))
    }

    /// The permissions of the paired computers. It stays while the pairings do, because a revoke goes on when its page is closed.
    private func permissions() -> PermissionDriver {
        if let permissionDriver { return permissionDriver }
        let computers = permissionComputers, elicitations = environment.projects.elicitations
        let clients = Dictionary(computers.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first })
        let canSign = environment.canUsePhoneKeys
        let hands = AppPermissionHands(client: { clients[$0] }, clock: { [weak elicitations] in elicitations?.clock(of: $0) },
                                       registry: .shared, hasPasscode: { canSign && DeviceOwnerCheck.passcodeIsSet() })
        let driver = PermissionDriver(computers: computers.map { .init(id: $0.id, name: $0.name) }, hands: hands, delivery: elicitations.desk.answers,
                                      disk: environment.computerClients.isEmpty ? nil : AppStores.current.permissions)
        driver.follow { [environment, permissionsFleet] in
            environment.permissionNames(computers, fleet: permissionsFleet)
        }
        permissionDriver = driver
        return driver
    }

    private func history() -> HistoryDriver {
        if let historyDriver { return historyDriver }
        let driver = environment.makeHistoryDriver(computers: permissionComputers, fleet: permissionsFleet)
        historyDriver = driver
        return driver
    }

    func openCatalog() {
        guard catalogVisit == nil, !environment.deletionGate.isDeleted else { return }
        environment.syncPairingLeases()
        let accountID = catalogAccountID()
        let visit = makeCatalogVisit(accountID)
        catalogVisit = visit
        if sceneState != .background { visit.driver.appears() }
        open(.catalog(.list(visit)))
        followCatalog(visit)
    }

    private func makeCatalogPage(_ route: CatalogRoute, navigator: ScreenNavigator,
                                 navigation: UINavigationController) -> UIViewController {
        switch route {
        case .list(let visit):
            let list = CatalogListPage(driver: visit.driver, directory: visit.directory, onBack: navigator.close)
            list.onOpen = { [weak self, weak navigation, weak visit] in self?.openFromCatalog($0, visit: visit, in: navigation, from: $1) }
            visit.list = list
            return list
        case .shelf(let visit, let shelf):
            let page = CatalogListPage(driver: visit.driver, directory: visit.directory, shelf: shelf, onBack: navigator.close)
            page.onOpen = { [weak self, weak navigation, weak visit] in self?.openFromCatalog($0, visit: visit, in: navigation, from: $1) }
            return page
        case .package(let visit, let key):
            return CatalogPackagePage(driver: visit.driver, key: key, creature: { [weak self] in
                self?.sharedBudgetNames().agents[$0]?.creature
            }, onBack: navigator.close)
        case .directory(let visit, let index):
            return CatalogDirectoryPage(directory: visit.directory, index: index, onBack: navigator.close)
        }
    }

    private func openFromCatalog(_ target: CatalogListPage.Target, visit: CatalogVisit?, in navigation: UINavigationController?,
                                 from page: UIViewController) {
        guard let navigation, let visit, visit === catalogVisit, navigation.topViewController === page else { return }
        switch target {
        case .shelf(let shelf): open(.catalog(.shelf(visit, shelf)), in: navigation)
        case .package(let key): open(.catalog(.package(visit, key)), in: navigation)
        case .directory(let index): open(.catalog(.directory(visit, index)), in: navigation)
        }
    }

    private func followCatalog(_ visit: CatalogVisit) {
        catalogTracking?.cancel()
        catalogTracking = Task { [weak self, weak visit] in
            let changes = Observations { @MainActor [weak self, weak visit] in
                let names = self?.sharedBudgetNames()
                return (self?.environment.computerClients.count ?? 0, names?.agents.mapValues(\.name) ?? [:],
                        names?.staffedProjects.mapValues(\.name) ?? [:], visit?.directory.state, visit?.driver.hasStopped)
            }
            for await (_, fonsos, projects, _, _) in changes {
                guard !Task.isCancelled, let self, let visit, visit === catalogVisit else { break }
                environment.syncPairingLeases()
                // After leaving and joining the same account again its id is the same, but its Catalog's driver is another one.
                if visit.accountID != catalogAccountID() || visit.driver.hasStopped {
                    endCatalogVisit()
                    await waitForTransition(in: navigation)
                    if let list = visit.list, let i = navigation.viewControllers.firstIndex(of: list), i > 0 {
                        navigation.setViewControllers(Array(navigation.viewControllers.prefix(i)), animated: false)
                    }
                    break
                }
                visit.driver.know(.init(fonsos: fonsos, projects: projects))
                if navigation.viewControllers.contains(where: { isWithdrawnDirectory($0, visit: visit) }) {
                    await waitForTransition(in: navigation)
                    guard !Task.isCancelled, visit === catalogVisit else { break }
                    navigation.setViewControllers(navigation.viewControllers.filter { !isWithdrawnDirectory($0, visit: visit) }, animated: false)
                }
            }
        }
    }

    private func isWithdrawnDirectory(_ controller: UIViewController, visit: CatalogVisit) -> Bool {
        guard case let .catalog(.directory(owner, index))? = pushedRoutes.object(forKey: controller)?.route, owner === visit else { return false }
        return visit.directory.entry(index) == nil
    }

    private func endCatalogVisit() {
        catalogTracking?.cancel()
        catalogTracking = nil
        catalogVisit?.driver.leaves()
        catalogVisit = nil
    }

    private func stopCatalogPages() {
        endCatalogVisit()
        for case let page as CatalogProjectPage in navigation.viewControllers { page.stop() }
    }

    private func makeCatalogProjectPage(_ route: CatalogProjectRoute, navigator: ScreenNavigator,
                                        navigation: UINavigationController) -> CatalogProjectPage {
        let coordinator = homeHost?.coordinator
        let accountID = catalogAccountID()
        let computerName: () -> String? = { [weak environment] in
            route.computerKey.flatMap { environment?.computerDisplayNames.label(for: $0) }
        }
        let model = CatalogProjectModel(projectID: route.projectID, owner: { [weak self, weak coordinator] in
            guard let self, let coordinator, let key = route.computerKey, let id = route.agentID,
                  let paired = environment.computerClients.first(where: { $0.computer.id == key }),
                  coordinator.fleetStaleSources.isEmpty,
                  permissionsFleet.agents[id]?.computerID == key,
                  coordinator.currentProjectID(for: id)?.utf8.elementsEqual(route.projectID.utf8) == true,
                  let (holder, agent) = coordinator.configurationTarget(for: id, relativeTo: key),
                  agent.projectID?.utf8.elementsEqual(route.projectID.utf8) == true,
                  holder.management as? FedManagementClient === paired.client,
                  catalogAccountID() == accountID, !environment.deletionGate.isDeleted else { return nil }
            return .init(publicKey: key, client: paired.client)
        }, writeLiveness: { [weak self] computer in
            // The Catalog binding is revoked synchronously before an account or
            // client changes, so a write still waiting to be sent sees it at once.
            guard let self, !accountID.isEmpty, catalogAccountID() == accountID,
                  let binding = environment.pairingLeases.lease(accountID: accountID, computerKey: computer.publicKey),
                  binding.client === computer.client, binding.isLive else { return nil }
            return { binding.isLive }
        }, folderDriver: { [weak self] computer in
            guard let self, !accountID.isEmpty, catalogAccountID() == accountID,
                  let binding = environment.pairingLeases.lease(accountID: accountID, computerKey: computer.publicKey),
                  binding.client === computer.client, binding.isLive else { return nil }
            return environment.folderApprovals
        }, markFolderPath: { [environment] in environment.folderApprovals.path($0) })
        if let agent = route.agentID { coordinator?.observeProjectHolder(of: agent, visit: model) }
        return CatalogProjectPage(route: route, model: model, computerName: computerName, creature: { [weak self] in
            self?.sharedBudgetNames().agents[$0]?.creature
        }, openAlfonso: { [weak self, weak navigation] id in
            self?.closeFolderVisits()
            navigation?.popToRootViewController(animated: false)
            self?.homeHost?.coordinator.openAlfonsoPage(id)
        }, sceneState: sceneState, onBack: navigator.close)
    }

    private func makeConnectionsPage(_ route: ConnectionsRoute, navigator: ScreenNavigator) -> ConnectionsPaperPage {
        let model = environment.connections
        model.permissions = permissions()
        model.setForeground(sceneState == .foregroundActive)
        /// The open question for more access is a card of the connection's own computer.
        func openCard(_ key: ConnectionKey) -> (String) -> Void {
            { navigator.open(.elicitation(ElicitationRoute(elicitationID: $0, verifiedComputerID: key.computerID))) }
        }
        func page(_ key: ConnectionKey, listedAs listing: ConnectionListing? = nil) -> ConnectionPage {
            let page = ConnectionPage(model: model, key: key, listedAs: listing,
                openHistory: { navigator.open(.connections(.history($0))) },
                openEntry: { navigator.open(.connections(.entry($0, $1))) }, openCard: openCard(key), close: navigator.close)
            page.places = navigator.places()
            return page
        }
        switch route {
        case .overview:
            return ConnectionsPage(model: model, open: { navigator.open(.connections(.connection($0))) }, close: navigator.close)
        case let .connection(key):
            return page(key)
        case let .listedConnection(listing):
            return page(listing.key, listedAs: listing)
        case let .history(presentation):
            return ConnectionHistoryPage(model: model, presentation: presentation,
                openEntry: { navigator.open(.connections(.entry($0, $1))) }, close: navigator.close)
        case let .entry(presentation, entry):
            return ConnectionEntryPage(model: model, presentation: presentation, entry: entry, close: navigator.close)
        }
    }

    /// One Budgets model per home, so a reopened Budgets page and its media
    /// check show the same snapshot.
    private func sharedBudgetsModel() -> BudgetsModel {
        if let budgetsModel { return budgetsModel }
        let model = BudgetsModel(computers: environment.computerClients.map {
            BudgetsModel.Computer(key: $0.computer.id, name: $0.computer.name, client: $0.client)
        })
        budgetsModel = model
        return model
    }

    private func sharedBudgetNames() -> BudgetNames {
        if let names = homeHost?.coordinator.budgetNames { return names }
        let names = fallbackBudgetNames ?? BudgetNames()
        fallbackBudgetNames = names
        return names
    }

    private func makeBudgetsPage(navigator: ScreenNavigator, navigation: UINavigationController) -> BudgetsPage {
        let model = sharedBudgetsModel()
        let computerIDs = environment.computerClients.map(\.computer.id)
        let store = environment.projects.elicitations
        func pending(_ id: String, on key: String) -> ElicitationRecord? {
            guard let index = computerIDs.firstIndex(of: key) else { return nil }
            return store.pending.first { $0.id == ElicitationRecord.key(id, computer: index) }
        }
        let page = BudgetsPage(model: model, names: sharedBudgetNames(),
            vault: environment.secretsHome, sceneState: sceneState, cardIsOpen: { pending($0, on: $1) != nil })
        page.close = navigator.close
        page.openQuotas = { [weak self, weak navigation] in
            self?.homeHost?.coordinator.showBehindPushedPage(.quotas)
            navigation?.popToRootViewController(animated: true)
        }
        page.sayHowPaid = { [weak self, weak navigation] id, key in
            guard let navigation else { return }
            self?.open(.signIns(.cost(computerKey: key, rowID: id)), in: navigation)
        }
        page.openMediaCheck = { [weak self, weak navigation] in
            guard let navigation else { return }
            self?.open(.budgetMediaCheck(BudgetMediaCheckRoute()), in: navigation)
        }
        page.openCard = { [weak self] id, key in
            guard let self, let record = pending(id, on: key) else { return }
            attentionList.initialRoute = .elicitation(ElicitationRoute(elicitationID: record.id))
            attentionList.open()
        }
        return page
    }

    private var permissionComputers: [PermissionsComputer] {
        let computers = environment.computerClients.map {
            PermissionsComputer(id: $0.computer.id, name: $0.computer.name, client: $0.client)
        }
        guard !computers.isEmpty else {
            return [PermissionsComputer(id: environment.managementClient.computerID ?? "fixtures",
                                        name: String(localized: .Navigation.theComputer), client: environment.managementClient)]
        }
        return computers.filter { environment.connections.computerIDs.contains($0.id) }
    }

    private func roomAskAction(roomID: String, in navigation: UINavigationController) -> OpenAskAction {
        guard let computerID = environment.rooms.computerID(ofRoom: roomID),
              environment.computerClients.contains(where: { $0.computer.id == computerID })
        else { return OpenAskAction(perform: nil) }
        return OpenAskAction(perform: { [weak self, weak navigation] requestID in
            guard let navigation else { return }
            self?.open(.ask(AskRoute(requestID: requestID, computerID: computerID)), in: navigation)
        })
    }


    private func startTapObservation() {
        guard tapTask == nil else { return }
        let report = pushReport
        tapTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await taps in Observations({ @MainActor in report.pendingTaps }) {
                guard !taps.isEmpty else { continue }
                for tap in report.takeTaps() { claimNotificationTap(tap) }
            }
        }
    }

    private func claimNotificationTap(_ tap: NotificationTapRouting) {
        guard canRoute(tap) else { return }
        switch links.claim(tap) {
        case .uncoverHome:
            uncoverHome()
        case let .review(id):
            claimPendingReview(id, origin: pushOrigin(of: tap))
        case let .securityNotice(push):
            claimPendingSecurityNotice(push)
        case .agentMessage:
            uncoverHome()
            navigation.popToRootViewController(animated: false)
        case .nothing:
            break
        }
    }

    private func claimPendingSecurityNotice(_ push: DeviceApprovalPush) {
        uncoverHome()
        if push.kind == FedComputerAddedNotice.capability {
            // The alert names no computer. The signed notice does, and it comes over the connection that this refresh opens.
            attentionList.tab = .all
            attentionList.isPresented = true
            Task { [environment] in await environment.refreshDeviceApprovals() }
            return
        }
        let approvals = environment.deviceApprovals
        Task { @MainActor in await approvals.open(push) }
    }

    private func claimPendingReview(_ id: String, origin: Int?) {
        let computers = environment.computerClients
        guard let index = origin ?? (computers.count == 1 ? 0 : nil), computers.indices.contains(index) else {
            environment.toasts.show(ReviewOpening.sentence(for: ReviewOpening.Problem.reviewGone))
            return
        }
        let computer = computers[index]
        uncoverHome()
        let projects = environment.projects
        Task { @MainActor in
            do {
                let opened = try await ReviewOpening.resolve(
                    reviewID: id,
                    computerID: computer.computer.id,
                    client: computer.client,
                    computerName: computer.computer.name,
                    agentName: { await projects.agentDisplayNames(for: [$0])[$0] })
                guard let top = ReviewOpening.topController() else { return }
                ChatDocumentReaderController.open(opened.document, scope: opened.scope, from: nil, over: top)
            } catch {
                environment.toasts.show(ReviewOpening.sentence(for: error, computerName: computer.computer.name,
                    appNotConfirmed: computer.client.hasNotConfirmedApp(after: error)))
            }
        }
    }

    private func pushOrigin(of tap: NotificationTapRouting) -> Int? {
        PushOrigin.computer(verifiedComputerID: tap.verifiedComputerID,
            computerIDs: environment.computerClients.map(\.computer.id))
    }

    private func canRoute(_ tap: NotificationTapRouting) -> Bool {
        // A saved pairing can change before clients are rebuilt. Never turn an
        // authenticated tap from a removed computer into a bare record id.
        if let key = tap.verifiedComputerID, !isStillPaired(key) { return false }
        return tap.canRoute(to: environment.computerClients.map(\.computer.id))
    }

    private func isStillPaired(_ key: String) -> Bool {
        PairedComputerList.load().contains { $0.id == key && $0.isComplete }
    }

    private func uncoverHome() {
        onUncoverHome()
    }

    private func startRouteObservation() {
        guard routeTasks.isEmpty else { return }
        let cover = homeCover
        let links = links

        routeTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            for await (tap, covered) in Observations({ @MainActor in (links.notice.value, cover.isCovered) }) {
                guard let tap, !covered else { continue }
                links.notice.value = nil
                let computers = environment.computerClients
                if let key = tap.computerID,
                   !isStillPaired(key) || !computers.contains(where: { $0.computer.id == key }) { continue }
                attentionList.tab = .notices
                attentionList.showsMutedNotices = false
                attentionList.open()
                let origin = tap.origin(
                    computerIDs: computers.map(\.computer.id), machineIDs: ComputerMachineIDs.load())
                await environment.notices.openPush(noticeID: tap.noticeID, computerID: origin)
            }
        })

        routeTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            let approvals = environment.deviceApprovalScreen.model
            for await (noticeID, covered) in Observations({ @MainActor in
                (approvals.pushOpening?.noticeID, cover.isCovered)
            }) {
                guard noticeID != nil, !covered, !isSecurityNoticePresented() else { continue }
                onPresentSecurityNotice()
            }
        })

        routeTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            let link = links.ask
            for await (tap, covered) in Observations({ @MainActor in (link.value, cover.isCovered) }) {
                guard let tap, !covered else { continue }
                link.value = nil
                guard canRoute(tap), case let .ask(requestID) = tap.claim else { continue }
                if let computer = pushOrigin(of: tap) {
                    environment.projects.askEngine.notePushOrigin(requestID: requestID, computer: computer)
                }
                await openOverHome(.ask(AskRoute(requestID: requestID)))
            }
        })

        routeTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            let link = links.elicitation
            for await (tap, covered) in Observations({ @MainActor in (link.value, cover.isCovered) }) {
                guard let tap, !covered else { continue }
                link.value = nil
                guard canRoute(tap), case let .elicitation(id) = tap.claim else { continue }
                await openOverHome(.elicitation(ElicitationRoute(
                    elicitationID: id, verifiedComputerID: tap.verifiedComputerID)))
            }
        })

        routeTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            let link = links.room
            for await (tap, covered) in Observations({ @MainActor in (link.value, cover.isCovered) }) {
                guard let tap, !covered else { continue }
                link.value = nil
                guard canRoute(tap), case let .room(route) = tap.claim else { continue }
                if let computer = pushOrigin(of: tap) {
                    environment.rooms.notePushOrigin(roomID: route.roomID, computer: computer)
                }
                await openOverHome(.room(route))
            }
        })
    }
}
