import UIKit

final class AlfonsoSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var host: UIViewController?
    private var duties: RootSurfaceDuties?
    private var operatorPresence: OperatorPresencePresentation?
    private var appTooOld: AppTooOldPresentation?
    /// What the app's own root is made from, at the start and after a demo.
    private struct Launch {
        let app: PushAppDelegate
        let actions: RootSurfaceDuties.Actions
        let projectsPollSleep: (@MainActor (Duration) async -> Void)?
    }
    private var launch: Launch?
    private(set) var demo: DemoSession?
    /// Ends the demo when an alert is tapped, which belongs to the app itself.
    private var demoTaps: Task<Void, Never>?
    /// The world behind "Look around first". A test puts its own here.
    var demoWorld: URL? = DemoSession.shippedWorld
    private var loggedPhase: ConnectionLog.Phase?
    private weak var activeGooglePrompt: GoogleLoginPrompt?
    private(set) var pendingAgentCall: PendingLink<String>?
    private let resolveAgentID: (NSUserActivity) -> String?
    private let pushReport: PushRegistrationReport

    override convenience init() {
        self.init(resolveAgentID: { AgentCallActivity.agentID(from: $0) })
    }

    init(pushReport: PushRegistrationReport = .shared, resolveAgentID: @escaping (NSUserActivity) -> String?) {
        self.pushReport = pushReport
        self.resolveAgentID = resolveAgentID
        super.init()
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene,
              let app = UIApplication.shared.delegate as? PushAppDelegate else { return }
        // The notification centre delegate owns taps, even at cold launch.
        // Cold URLs have no prompt to receive them. Only user activities reach the root here.
        connect(to: scene, app: app, arguments: ProcessInfo.processInfo.arguments, activities: options.userActivities)
    }

    func connect(
        to scene: UIWindowScene, app: PushAppDelegate, arguments: [String], activities: Set<NSUserActivity> = [],
        actions: RootSurfaceDuties.Actions = .live, projectsPollSleep: (@MainActor (Duration) async -> Void)? = nil
    ) {
        let state = scene.activationState
        logScenePhase(state)
        launch = Launch(app: app, actions: actions, projectsPollSleep: projectsPollSleep)
        let host: UIViewController
        #if DEBUG
        if let fixture = Self.launchFixture(arguments: arguments, app: app, sceneState: state) {
            host = fixture
        } else {
            host = makeRoot(app: app, state: state, actions: actions, projectsPollSleep: projectsPollSleep)
        }
        #else
        host = makeRoot(app: app, state: state, actions: actions, projectsPollSleep: projectsPollSleep)
        #endif
        self.host = host
        for activity in activities { continueActivity(activity) }

        let window = AppWindow(windowScene: scene)
        followAppearance(window)
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        if host is RootViewController { watchForTooOld(app.environment, window: window, state: state) }
    }

    private func followAppearance(_ window: UIWindow) {
        let appearance = AppearancePreference.shared
        appearance.followWindows {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        }
        appearance.track(window)
    }

    private func watchForTooOld(_ environment: AppEnvironment, window: AppWindow, state: UIScene.ActivationState) {
        let notice = AppTooOldPresentation(environment: environment, window: window)
        appTooOld = notice
        notice.updateState(state)
    }

    #if DEBUG
    static func launchFixture(arguments: [String], app: PushAppDelegate, sceneState: UIScene.ActivationState) -> UIViewController? {
        if arguments.contains(RouteWalkLaunchFixture.argument) {
            return RouteWalkLaunchFixture(environment: app.environment, sceneState: sceneState,
                                          settingsProfile: SettingsSettledProfile(arguments: arguments))
        }
        if arguments.contains(PairingLaunchFixture.argument) {
            return PairingLaunchFixture(arguments: arguments)
        }
        if arguments.contains(PairingBatchLaunchFixture.argument) {
            return PairingBatchLaunchFixture(arguments: arguments)
        }
        // An explicit fixture wins over any persisted home-shell choice.
        if [AgentBoardFixture.profileArgument, AgentBoardFixture.renderArgument,
            AgentBoardFixture.robotProfileArgument, AgentBoardFixture.robotRenderArgument].contains(where: arguments.contains) {
            return AgentBoardFixture.makeController()
        } else if arguments.contains(AttentionLaunchFixture.argument) {
            return AttentionLaunchFixture(environment: app.environment, activity: app.activity, sceneState: sceneState)
        } else if arguments.contains(AskPageLaunchFixture.argument) {
            return AskPageLaunchFixture(environment: app.environment, activity: app.activity, sceneState: sceneState, arguments: arguments)
        } else if [DeviceApprovalLaunchFixture.argument, DeviceApprovalLaunchFixture.codeArgument,
                   DeviceApprovalLaunchFixture.forgetKeyArgument].contains(where: arguments.contains) {
            return DeviceApprovalLaunchFixture(arguments: arguments)
        } else if arguments.contains(ApprovalCardLaunchFixture.argument) {
            return ApprovalCardLaunchFixture(arguments: arguments) { record, store, clock in
                ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { clock })
            }
        } else if arguments.contains(ElicitationFixtureHost.argument) {
            return ElicitationFixtureHost(arguments: arguments, sceneState: sceneState)
        } else if arguments.contains(AskAttachmentLaunchFixture.argument) {
            return AskAttachmentLaunchFixture(arguments: arguments)
        } else if arguments.contains(RoomsLaunchFixture.argument) {
            return RoomsLaunchFixture(arguments: arguments)
        } else if arguments.contains(FlowBrowserProbe.argument) {
            return FlowBrowserProbe()
        } else if arguments.contains(AppTooOldLaunchFixture.argument) {
            return AppTooOldLaunchFixture(arguments: arguments)
        } else if arguments.contains(MenuPagesLaunchFixture.argument) {
            return MenuPagesLaunchFixture(arguments: arguments)
        } else if arguments.contains(MenuFurnitureLaunchFixture.argument) {
            return MenuFurnitureLaunchFixture(arguments: arguments)
        } else if arguments.contains(BudgetsLaunchFixture.argument) {
            return BudgetsLaunchFixture(arguments: arguments)
        } else if arguments.contains(ChatSideLaunchFixture.argument) {
            return ChatSideLaunchFixture(arguments: arguments)
        } else if arguments.contains(ChatMediaLaunchFixture.argument) {
            return ChatMediaLaunchFixture(arguments: arguments)
        } else if arguments.contains(ShareProfileLaunchFixture.argument) {
            return ShareProfileLaunchFixture()
        } else if arguments.contains(WorkGraphLaunchFixture.argument) {
            return UINavigationController(rootViewController: WorkGraphLaunchFixture())
        } else if arguments.contains(ReviewsLaunchFixture.argument) {
            return ReviewsLaunchFixture(arguments: arguments)
        } else if arguments.contains(SecretsLaunchFixture.argument) {
            return SecretsLaunchFixture()
        } else if arguments.contains(SecretsLaunchFixture.typingArgument) {
            return SecretsLaunchFixture.typingPage()
        } else if arguments.contains(SecretsLaunchFixture.swipeArgument) {
            return SecretsLaunchFixture.swipePage()
        } else if arguments.contains(SettingsLaunchFixture.argument) || arguments.contains(SettingsLaunchFixture.staticArgument) {
            return SettingsLaunchFixture(arguments: arguments, app: app, sceneState: sceneState)
        } else if arguments.contains(AskEvidenceFixtureHost.argument) {
            return UINavigationController(rootViewController: AskEvidenceFixtureHost(environment: app.environment,
                activity: app.activity, sceneState: sceneState))
        } else if arguments.contains("-home-shell-fixture") {
            return HomeShellFixtureHost().makeContainer()
        } else if arguments.contains(CreaturePanelMock.launchArgument) {
            return CreaturePanelMockViewController()
        } else if arguments.contains(RoomProfileFixture.launchArgument) {
            return RoomProfileFixture.makeController()
        } else if arguments.contains("-transcript-image-viewer-fixture") {
            return TranscriptImageViewerFixtureHost.makeController()
        } else if arguments.contains("-attachment-send-failure-fixture") {
            return ChatLaunchFixtures.attachmentFailure()
        }
        return nil
    }
    #endif

    private func makeRoot(
        app: PushAppDelegate, state: UIScene.ActivationState, actions: RootSurfaceDuties.Actions,
        projectsPollSleep: (@MainActor (Duration) async -> Void)?
    ) -> RootViewController {
        makeRoot(environment: app.environment, activity: app.activity, pushReport: pushReport, state: state, actions: actions,
                 projectsPollSleep: projectsPollSleep, wayToLookAround: { [weak self] in await self?.wayIntoDemo() })
    }

    private func makeRoot(
        environment: AppEnvironment, activity: UserActivityMonitor, pushReport: PushRegistrationReport,
        state: UIScene.ActivationState, actions: RootSurfaceDuties.Actions,
        projectsPollSleep: (@MainActor (Duration) async -> Void)?,
        wayToLookAround: @escaping @MainActor () async -> (() -> Void)? = { nil }
    ) -> RootViewController {
        let call = PendingLink<String>()
        pendingAgentCall = call
        let host = RootViewController(
            environment: environment,
            activity: activity,
            sceneState: state,
            pushReport: pushReport,
            pendingAgentCall: call,
            projectsPollSleep: projectsPollSleep,
            wayToLookAround: wayToLookAround,
            consent: .current)
        duties = RootSurfaceDuties(environment: environment, state: state, actions: actions)
        if environment.pages.account {
            let presence = OperatorPresencePresentation(
                environment: environment, root: host, confirmationTaps: host.confirmationTaps)
            operatorPresence = presence
            presence.updateState(state)
        }
        return host
    }

    // MARK: The demo

    /// Validate off the main actor before offering a link. The actual visit
    /// opens a new world so waiting on the first page doesn't age its story.
    private func wayIntoDemo() async -> (() -> Void)? {
        guard let demoWorld, let world = await Self.readWorld(at: demoWorld), !world.computers.isEmpty else { return nil }
        return { [weak self] in
            Task { await self?.enterDemo() }
        }
    }

    private static func readWorld(at folder: URL) async -> DemoWorld? {
        await Task.detached(priority: .userInitiated) { try? DemoWorld.load(from: folder) }.value
    }

    /// Puts the demo in the place of the first page. Only from there: a phone
    /// with a computer, or one that has begun to add one, stays where it is.
    @discardableResult
    func enterDemo() async -> Bool {
        guard demo == nil, let launch, let demoWorld, let first = host as? RootViewController, first.showsFirstPage else { return false }
        // What the app still starts would else take the demo's stores.
        await launch.app.environment.queuesHaveStarted()
        // Loaded anew, because its story begins with the loading.
        guard let world = await Self.readWorld(at: demoWorld), !world.computers.isEmpty,
              await launch.app.environment.pairingStateStore.isPaired() == false,
              demo == nil, host === first, first.showsFirstPage, launch.app.environment.computerClients.isEmpty,
              let window = window as? AppWindow, let scene = window.windowScene else { return false }
        takeDownRoot(in: window)
        let demo = DemoSession(world: world)
        self.demo = demo
        let state = scene.activationState
        show(makeRoot(environment: demo.environment, activity: UserActivityMonitor(), pushReport: demo.pushReport, state: state,
                      actions: .withoutAccountOrNetwork, projectsPollSleep: launch.projectsPollSleep),
             in: window, environment: demo.environment, state: state)
        window.onLeaveDemo = { [weak self] in self?.leaveDemo() }
        demoTaps = Task { [weak self, pushReport] in
            for await taps in Observations({ @MainActor in pushReport.pendingTaps }) where !taps.isEmpty {
                self?.leaveDemo()
                break
            }
        }
        return true
    }

    /// Nothing in a demo is worth keeping, so this asks nothing.
    func leaveDemo() {
        guard let demo, let launch, let window = window as? AppWindow else { return }
        window.onLeaveDemo = nil
        takeDownRoot(in: window)
        end(demo)
        let state = window.windowScene?.activationState ?? .foregroundInactive
        show(makeRoot(app: launch.app, state: state, actions: launch.actions, projectsPollSleep: launch.projectsPollSleep),
             in: window, environment: launch.app.environment, state: state)
        launch.app.publishDeferredRoute()
    }

    private func end(_ demo: DemoSession) {
        demoTaps?.cancel()
        demoTaps = nil
        demo.end()
        self.demo = nil
    }

    private func takeDownRoot(in window: UIWindow) {
        window.endEditing(true)
        host?.dismiss(animated: false)
        stopRoot()
        window.rootViewController = nil
        AppearancePreference.shared.stopFollowingWindows()
    }

    private func show(_ root: RootViewController, in window: AppWindow, environment: AppEnvironment, state: UIScene.ActivationState) {
        host = root
        followAppearance(window)
        window.rootViewController = root
        watchForTooOld(environment, window: window, state: state)
    }

    // MARK: The scene's life

    func sceneDidBecomeActive(_ scene: UIScene) {
        if demo == nil {
            DeviceOwnerCheck.refresh()
            (host as? RootViewController)?.rereadApprovalStorage()
        }
        updateState(.foregroundActive)
    }
    func sceneWillResignActive(_ scene: UIScene) { updateState(.foregroundInactive) }
    func sceneWillEnterForeground(_ scene: UIScene) { updateState(.foregroundInactive) }
    func sceneDidEnterBackground(_ scene: UIScene) { updateState(.background) }

    private func updateState(_ state: UIScene.ActivationState) {
        logScenePhase(state)
        passOn(state)
    }

    private func passOn(_ state: UIScene.ActivationState) {
        #if DEBUG
        if let fixture = (host as? UINavigationController)?.viewControllers.first as? AskEvidenceFixtureHost {
            fixture.setSceneState(state)
        }
        (host as? AskPageLaunchFixture)?.setSceneState(state)
        (host as? ElicitationFixtureHost)?.setSceneState(state)
        (host as? RouteWalkLaunchFixture)?.setSceneState(state)
        #endif
        (host as? RootViewController)?.setSceneState(state)
        duties?.updateState(state)
        operatorPresence?.updateState(state)
        appTooOld?.updateState(state)
    }

    private func logScenePhase(_ state: UIScene.ActivationState) {
        guard demo == nil else { return }
        let phase: ConnectionLog.Phase
        switch state {
        case .foregroundActive: phase = .active
        case .foregroundInactive: phase = .inactive
        case .background: phase = .background
        case .unattached: return
        @unknown default: return
        }
        guard phase != loggedPhase else { return }
        loggedPhase = phase
        ConnectionLog.app.record(.phase(phase, protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable))
        if phase == .background { ConnectionLog.app.flush() }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        continueActivity(userActivity)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        // The app itself opened the link that leads back here, not the demo.
        leaveDemo()
        for context in contexts {
            if forwardGoogleReturn(context.url, from: ObjectIdentifier(scene)) { break }
        }
    }

    func beginGooglePrompt(_ prompt: GoogleLoginPrompt, in scene: UIWindowScene) -> Bool {
        guard window?.windowScene === scene, activeGooglePrompt == nil else { return false }
        activeGooglePrompt = prompt
        return true
    }

    func endGooglePrompt(_ prompt: GoogleLoginPrompt) {
        if activeGooglePrompt === prompt { activeGooglePrompt = nil }
    }

    @discardableResult
    func forwardGoogleReturn(_ url: URL, from scene: ObjectIdentifier) -> Bool {
        guard let windowScene = window?.windowScene, ObjectIdentifier(windowScene) == scene else { return false }
        return activeGooglePrompt?.handleReturn(url, in: windowScene) ?? false
    }

    private func continueActivity(_ activity: NSUserActivity) {
        if AddComputerLink.isMeant(by: activity) {
            leaveDemo()
            (host as? RootViewController)?.openScanner()
            return
        }
        guard pendingAgentCall != nil, let agentID = resolveAgentID(activity) else { return }
        leaveDemo()
        pendingAgentCall?.value = agentID
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        logScenePhase(.background)
        stopRoot()
        if let demo {
            AppearancePreference.shared.stopFollowingWindows()
            end(demo)
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        launch = nil
    }

    /// Ends everything that lives with the root. The next one gets its own.
    private func stopRoot() {
        activeGooglePrompt?.cancel()
        activeGooglePrompt = nil
        (host as? RootViewController)?.dismantle()
        #if DEBUG
        (host as? RouteWalkLaunchFixture)?.dismantle()
        #endif
        passOn(.background)
        duties?.cancel()
        duties = nil
        operatorPresence?.stop()
        operatorPresence = nil
        appTooOld?.stop()
        appTooOld = nil
        pendingAgentCall = nil
        host = nil
    }
}
