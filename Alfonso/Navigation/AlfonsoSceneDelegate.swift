import UIKit

final class AlfonsoSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var host: UIViewController?
    private var duties: RootSurfaceDuties?
    private var operatorPresence: OperatorPresencePresentation?
    private var appTooOld: AppTooOldPresentation?
    private var loggedPhase: ConnectionLog.Phase?
    private weak var activeGooglePrompt: GoogleLoginPrompt?
    private(set) var pendingAgentCall: PendingLink<String>?
    private let resolveAgentID: (NSUserActivity) -> String?

    override convenience init() {
        self.init(resolveAgentID: { AgentCallActivity.agentID(from: $0) })
    }

    init(resolveAgentID: @escaping (NSUserActivity) -> String?) {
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
        let appearance = AppearancePreference.shared
        appearance.followWindows {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        }
        appearance.track(window)
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        if host is RootViewController {
            let notice = AppTooOldPresentation(environment: app.environment, window: window)
            appTooOld = notice
            notice.updateState(state)
        }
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
        let call = PendingLink<String>()
        pendingAgentCall = call
        let host = RootViewController(
            environment: app.environment,
            activity: app.activity,
            sceneState: state,
            pendingAgentCall: call,
            projectsPollSleep: projectsPollSleep)
        duties = RootSurfaceDuties(environment: app.environment, state: state, actions: actions)
        let presence = OperatorPresencePresentation(
            environment: app.environment, root: host, confirmationTaps: host.confirmationTaps)
        operatorPresence = presence
        presence.updateState(state)
        return host
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        DeviceOwnerCheck.refresh()
        (host as? RootViewController)?.rereadApprovalStorage()
        updateState(.foregroundActive)
    }
    func sceneWillResignActive(_ scene: UIScene) { updateState(.foregroundInactive) }
    func sceneWillEnterForeground(_ scene: UIScene) { updateState(.foregroundInactive) }
    func sceneDidEnterBackground(_ scene: UIScene) { updateState(.background) }

    private func updateState(_ state: UIScene.ActivationState) {
        logScenePhase(state)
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
        guard let pendingAgentCall, let agentID = resolveAgentID(activity) else { return }
        pendingAgentCall.value = agentID
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        activeGooglePrompt?.cancel()
        activeGooglePrompt = nil
        (host as? RootViewController)?.dismantle()
        #if DEBUG
        (host as? RouteWalkLaunchFixture)?.dismantle()
        #endif
        updateState(.background)
        duties?.cancel()
        duties = nil
        operatorPresence?.stop()
        operatorPresence = nil
        appTooOld?.stop()
        appTooOld = nil
        pendingAgentCall = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        host = nil
    }
}
