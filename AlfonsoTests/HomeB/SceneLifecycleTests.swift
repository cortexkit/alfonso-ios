import Intents
import SubcChatAskSupport
import Testing
import UIKit
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct SceneLifecycleTests: AsyncPredicateTestWaits, TwentyYieldTestScheduling {
    @Test func UIKitInstallsTheAppAndSceneDelegatesFromTheBundle() async throws {
        let info = try #require(Bundle.main.infoDictionary)
        let manifest = try #require(info["UIApplicationSceneManifest"] as? [String: Any])
        #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
        let configurations = try #require(manifest["UISceneConfigurations"] as? [String: [[String: Any]]])
        #expect(configurations.count == 1)
        let appScenes = try #require(configurations["UIWindowSceneSessionRoleApplication"])
        #expect(appScenes.count == 1)
        #expect(appScenes.first?["UISceneDelegateClassName"] as? String == NSStringFromClass(AlfonsoSceneDelegate.self))
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        #expect(UNUserNotificationCenter.current().delegate === app)
        _ = await eventually {
            guard let scene = foregroundScene else { return false }
            return scene.delegate is AlfonsoSceneDelegate && scene.keyWindow != nil
        }
        let scene = try activeScene()
        let configuration = scene.session.configuration
        let delegate = try #require(scene.delegate as? AlfonsoSceneDelegate,
            "Foreground configuration \(configuration.name ?? "<unnamed>"); delegate class \(String(describing: configuration.delegateClass))")
        let window = try #require(delegate.window)
        #expect(window.isKeyWindow && !window.isHidden)
        #expect(window.rootViewController is RootViewController)
        #expect(window.rootViewController?.viewIfLoaded?.window === window)
        #expect(PushAppDelegate.richUIVersion != nil)
    }

    @Test func UIApplicationDeviceTokenCallbackReachesRegistrationReport() async throws {
        // The real callback also publishes when enrolled. This test sends no route.
        try #require(DeviceTokenStore().load() == nil, "Use a test host without an enrolled device token")
        let application = UIApplication.shared
        let delegate = try #require(application.delegate)
        let report = PushRegistrationReport.shared
        let previous = (report.outcome, report.deviceTokenHex, report.routeOutcome)
        defer { (report.outcome, report.deviceTokenHex, report.routeOutcome) = previous }
        report.routeOutcome = nil

        let token = Data([0x01, 0x34, 0x56, 0xab, 0xff])
        delegate.application?(application, didRegisterForRemoteNotificationsWithDeviceToken: token)
        try #require(await eventually { report.deviceTokenHex == "013456abff" && report.routeOutcome == "not enrolled" })
        #expect(report.outcome == .registered(tokenPrefix: "013456ab", byteCount: 5))
    }

    @Test func anAlreadyActiveRootRunsEachLaunchDutyOnce() async throws {
        let environment = makeEnvironment()
        let recorder = DutyRecorder()
        let duties = RootSurfaceDuties(environment: environment, state: .foregroundActive, actions: recorder.actions)
        defer { duties.cancel() }
        try #require(await eventually { recorder.finishedLaunch })
        duties.updateState(.foregroundActive)
        await drain()
        #expect(recorder.approvals == [ObjectIdentifier(environment)])
        #expect(recorder.migrations == 1 && recorder.renewals == 1 && recorder.modelChoices == 1)
        #expect(recorder.richMetrics == 1 && recorder.watchStarts == 1)
        #expect(environment.liveHub.isActive)
    }

    @Test func returningFromInactiveRefreshesDeviceApprovalsAgain() async throws {
        let environment = makeEnvironment()
        let recorder = DutyRecorder()
        let duties = RootSurfaceDuties(environment: environment, state: .foregroundActive, actions: recorder.actions)
        defer { duties.cancel() }
        try #require(await eventually { recorder.finishedLaunch })
        duties.updateState(.foregroundInactive)
        #expect(!environment.liveHub.isActive)
        #expect(recorder.approvals == [ObjectIdentifier(environment)])
        #expect(recorder.migrations == 1 && recorder.modelChoices == 1)
        duties.updateState(.foregroundActive)
        try #require(await eventually { recorder.approvals.count >= 2 && recorder.renewals >= 2 })
        #expect(recorder.approvals == Array(repeating: ObjectIdentifier(environment), count: 2))
        #expect(recorder.migrations == 2 && recorder.renewals == 2 && recorder.modelChoices == 2)
        #expect(recorder.richMetrics == 1 && recorder.watchStarts == 1)
        #expect(environment.liveHub.isActive && environment.liveHub.activation == 2)
    }

    @Test func disconnectCancelsThePollAndTheNextRootReusesTheProcessEnvironment() async throws {
        let scene = try activeScene()
        let previousWindow = scene.keyWindow
        let client = ProjectsFixtureClient()
        let environment = makeEnvironment(client: client, paired: true)
        let app = PushAppDelegate(environment: environment)
        let poll = PollRecorder()
        let recorder = DutyRecorder()
        let first = AlfonsoSceneDelegate()
        let second = AlfonsoSceneDelegate()
        defer {
            first.sceneDidDisconnect(scene)
            second.sceneDidDisconnect(scene)
            previousWindow?.makeKey()
        }

        let askList = FedOperation.askListPendingForUser.rawValue
        first.connect(to: scene, app: app, arguments: [], actions: recorder.actions, projectsPollSleep: poll.sleep)
        try #require(await eventually { poll.starts == 1 })
        #expect(await client.callCount(for: askList) == 1)
        try #require(await eventually { recorder.finishedLaunch })
        #expect(app.activity.observedWindowForTesting === first.window)
        let firstController = try #require(first.window?.rootViewController)
        let projects = environment.projects
        let reviews = environment.pairingLeases
        try await waitForRootAppearance(in: first.window)
        first.sceneDidDisconnect(scene)
        try #require(await eventually { poll.cancellations == 1 })
        try #require(await eventually { recorder.watchCancellations == 1 })
        #expect(first.window == nil)

        second.connect(to: scene, app: app, arguments: [], actions: recorder.actions, projectsPollSleep: poll.sleep)
        #expect(second.window?.rootViewController !== firstController)
        #expect(app.environment === environment && app.environment.projects === projects)
        // Catalog review decisions outlive the scene that showed them.
        #expect(app.environment.pairingLeases === reviews)
        try #require(await eventually { poll.starts == 2 })
        #expect(await client.callCount(for: askList) == 2)
        #expect(app.activity.observedWindowForTesting === second.window)
        try #require(await eventually { recorder.watchStarts == 2 && recorder.approvals.count == 2 })
        #expect(poll.maxConcurrent == 1)
        #expect(recorder.approvals == Array(repeating: ObjectIdentifier(environment), count: 2))
        try await waitForRootAppearance(in: second.window)
        second.sceneDidDisconnect(scene)
        try #require(await eventually { poll.cancellations == 2 })
        try #require(await eventually { recorder.watchCancellations == 2 })
    }

    @Test func fixtureSelectionSkipsRootDutiesButNotProcessLaunch() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        let environment = app.environment
        try #require(await eventually { environment.didStartShareServicesForTesting })
        let fixture = AlfonsoSceneDelegate()
        let recorder = DutyRecorder()
        defer { fixture.sceneDidDisconnect(scene); previous?.makeKey() }

        fixture.connect(to: scene, app: app, arguments: ["-home-shell-fixture"], actions: recorder.actions)
        fixture.sceneDidEnterBackground(scene)
        fixture.sceneDidBecomeActive(scene)
        await drain()
        let home = try #require(fixture.window?.rootViewController as? HomeShellContainerViewController)
        try await readTestProgress("The fixture window did not finish appearing") { home.isOnscreenForTesting }
        #expect(fixture.pendingAgentCall == nil)
        #expect(recorder.richMetrics == 0 && recorder.watchStarts == 0 && recorder.migrations == 0)
        #expect(recorder.approvals.isEmpty && recorder.renewals == 0 && recorder.modelChoices == 0)
        #expect(app.environment === environment && environment.didStartShareServicesForTesting)
        #expect(PushAppDelegate.richUIVersionText != nil)
        #expect(UNUserNotificationCenter.current().delegate === app)
        let group = try #require(AppGroup.container())
        #expect(ShareFolder.root() == group.appendingPathComponent("Share", isDirectory: true))
    }

    @Test func fixtureLaunchBuildsNativeControllers() throws {
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        for argument in ["-agent-board-profile", "-home-shell-fixture", "-creature-panel-mock", "-room-profile-fixture",
                         "-attachment-send-failure-fixture",
                         "-ask-evidence-fixture", "-ask-page-profile-fixture", "-transcript-image-viewer-fixture", "-chat-media-profile-fixture",
                         "-settings-profile-fixture", "-settings-static-fixture"] {
            let fixture = try #require(AlfonsoSceneDelegate.launchFixture(
                arguments: [argument], app: app, sceneState: .foregroundActive))
            #expect(!String(reflecting: type(of: fixture)).contains("HostingController"), "\(argument) requires a native fixture")
        }
        let fixture = AlfonsoSceneDelegate.launchFixture(arguments: ["-consent-card-fixture"], app: app, sceneState: .foregroundActive)
        #expect(fixture is ElicitationFixtureHost, "The consent card uses the native launch fixture")
        let profile = AlfonsoSceneDelegate.launchFixture(arguments: ["-approval-card-profile-fixture"], app: app,
                                                          sceneState: .foregroundActive)
        #expect(profile is ApprovalCardLaunchFixture, "Approval card timing uses the native launch fixture")
    }

    @Test func nativeChatFixturesExposeTheirControlsAtTheDrawnPositions() async throws {
        let scene = try activeScene()
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        let previous = scene.keyWindow
        for argument in ["-attachment-send-failure-fixture"] {
            let navigation = try #require(AlfonsoSceneDelegate.launchFixture(arguments: [argument],
                app: app, sceneState: .foregroundActive) as? UINavigationController)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(navigation, in: window)
            try #require(await eventually { WindowAccessibilityTree.contains(label: "Chat detail", in: window) })
            window.layoutIfNeeded()
            let elements = WindowAccessibilityTree.elements(in: window)
            let gear = try #require(elements.first { $0.accessibilityLabel == "Chat detail" })
            let gearFrame = window.screen.coordinateSpace.convert(gear.accessibilityFrame, to: window)
            let gearHit = window.hitTest(CGPoint(x: gearFrame.midX, y: gearFrame.midY), with: nil)
            #expect(gearHit?.isDescendant(of: navigation.navigationBar) == true, "\(argument) gear")
            for case let control as UIControl in elements where control.isEnabled && control.isUserInteractionEnabled {
                let frame = window.screen.coordinateSpace.convert(control.accessibilityFrame, to: window)
                let point = CGPoint(x: frame.midX, y: frame.midY)
                guard !frame.isEmpty, window.bounds.contains(point) else { continue }
                let hit = window.hitTest(point, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true,
                        "\(argument) \(control.accessibilityLabel ?? "control")")
            }
        }
    }

    /// Exercise the service installed at process launch. Constructing another
    /// environment here would start another sender for the same unsent messages.
    @Test func aFreshLaunchCannotPairBeforeAccountEnrollment() async throws {
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        let environment = app.environment
        let warmer = FixtureLocalNetworkPermissionWarmer()
        let pairing = InMemoryPairingStateStore()
        let model = PairingFlowModel(enrollmentService: environment.enrollmentService,
                                     localNetworkWarmer: warmer, stateStore: pairing, deviceName: "Test phone")
        model.continueFromWelcome()
        await model.signInContinue()
        #expect(model.state == .signIn)
        #expect(await warmer.warmCallCount == 0)
        await model.computerPaired(name: "Studio")
        #expect(await !pairing.isPaired())
        #expect(environment.enrollmentService is LiveEnrollmentService)
        #expect(environment.pairingStateStore is DevProvisionedPairingStateStore)
        let login = try #require(environment.loginModel)
        #expect(login.step != .done)
        #expect(login.onCredentialChanged != nil)
        #expect(login.onEnrollmentComplete != nil)
    }

    @Test func explicitLiveUpdateDemoStillMakesAPairedFixtureEnvironment() async {
        let environment = PushAppDelegate.makeEnvironment(arguments: ["-live-update-demo"])
        #expect(environment.transportDescription == "fixtures (live-update demo)")
        #expect(await environment.pairingStateStore.isPaired())
        #expect(!environment.didStartShareServicesForTesting)
    }

    @Test(arguments: ["-settings-profile-fixture", "-settings-static-fixture"])
    func settingsFixturesIsolateProcessBootstrapAndLaunchWork(argument: String) throws {
        let arguments = [argument, "diagnostics"]
        let environment = PushAppDelegate.makeEnvironment(arguments: arguments)
        #expect(environment.transportDescription == "fixtures (route walk)")
        #expect(!environment.didStartShareServicesForTesting)
        var liveLaunchCalls = 0
        PushAppDelegate.runLiveLaunchWork(arguments: arguments) { liveLaunchCalls += 1 }
        #expect(liveLaunchCalls == 0)
        let app = PushAppDelegate(environment: environment)
        #expect(AlfonsoSceneDelegate.launchFixture(arguments: arguments, app: app,
            sceneState: .foregroundActive) is SettingsLaunchFixture)

        // The probe must distinguish a fixture from an ordinary launch.
        PushAppDelegate.runLiveLaunchWork(arguments: []) { liveLaunchCalls += 1 }
        #expect(liveLaunchCalls == 1)
    }

    @Test func routeWalkRendersEachFixtureThroughTheLiveRoot() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let arguments = ["-route-walk-fixture"]
        let environment = PushAppDelegate.makeEnvironment(arguments: arguments)
        #expect(environment.transportDescription == "fixtures (route walk)")
        #expect(!environment.didStartShareServicesForTesting)
        #expect(environment.computerClients.map(\.computer.name) == ["Studio"])
        let app = PushAppDelegate(environment: environment)
        #expect(AlfonsoSceneDelegate.launchFixture(arguments: arguments, app: app,
                                                  sceneState: .foregroundActive) is RouteWalkLaunchFixture)

        // Another test can leave the bell on a tab without approval cards; the walk
        // must open it on All whatever tab was last kept.
        let keptTab = UserDefaults.standard.string(forKey: "attention.tab")
        UserDefaults.standard.set(AttentionTab.notices.rawValue, forKey: "attention.tab")
        defer { UserDefaults.standard.set(keptTab, forKey: "attention.tab") }
        let fixture = RouteWalkLaunchFixture(environment: environment, sceneState: .foregroundActive,
                                             dwell: .zero, report: nil)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = fixture
        window.makeKeyAndVisible()
        defer { fixture.dismantle(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        let deadline = ContinuousClock.now + .seconds(65)
        while fixture.result == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fixture.result == "Complete",
                "\(fixture.result ?? "Route walk timed out"); visited \(fixture.visited); misses \(fixture.misses)")
        #expect(fixture.visited == ["home", "rooms", "computers", "flows", "quotas", "bell",
                                    "ask", "elicitation", "room", "work-transcript", "work-graph",
                                    "session-diagnostics", "peer-thread", "computer", "sign-ins", "secrets", "settings"])
    }

    @Test func routeWalkFlagAndWiringAreAbsentWithoutDebug() throws {
        let paths = ["Alfonso/Navigation/RouteWalkLaunchFixture.swift", "Alfonso/Navigation/RouteWalkComputer.swift",
                     "Alfonso/Navigation/AlfonsoSceneDelegate.swift", "Alfonso/Push/PushAppDelegate.swift",
                     "Alfonso/AppEnvironment.swift"]
        let fixtureNames = ["-route-walk-fixture", "RouteWalkLaunchFixture", "RouteWalkComputer", "routeWalkSecretSession"]
        var foundFlag = false
        for path in paths {
            let source = try NotificationTapWiringTestsHelpers.source(path)
            var debugBranches: [Bool] = []
            for line in source.split(separator: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("#if ") { debugBranches.append(text == "#if DEBUG") }
                else if text == "#endif" { _ = debugBranches.popLast() }
                else if text == "#else" || text.hasPrefix("#elseif ") {
                    _ = debugBranches.popLast()
                    debugBranches.append(text == "#elseif DEBUG")
                } else if fixtureNames.contains(where: text.contains) {
                    foundFlag = foundFlag || text.contains("-route-walk-fixture")
                    #expect(debugBranches.contains(true), "\(path): \(text)")
                }
            }
        }
        #expect(foundFlag)
    }

    @Test func liveDemoServesTheShellFleetButTheOrdinaryFixtureDoesNot() async throws {
        let client = PushAppDelegate.makeEnvironment(arguments: ["-live-update-demo"]).managementClient
        let identityMethod = FedOperation.agentFleetIdentity.rawValue
        let statusMethod = FedOperation.fleetStatus.rawValue
        async let identityData = client.call(method: identityMethod, params: [:])
        async let statusData = client.call(method: statusMethod, params: [:])
        let identities = try await JSONDecoder().decode(AgentFleetIdentityReply.self, from: identityData)
        let statuses = try await JSONDecoder().decode(AgentFleetResidenceReply.self, from: statusData)
        let agents = try #require(identities.agents)
        let core = try #require(statuses.agents)
        #expect(agents.map(\.agentId) == (0..<12).map { "agent-\($0)" })
        #expect(agents.map(\.displayName) == (0..<12).map { "Alfonso \($0)" })
        #expect(core.map(\.agentId) == agents.map(\.agentId))
        #expect(core.first?.residence?.session == "session_demo_agent")
        #expect(core.allSatisfy { $0.residence?.state == "active" && $0.board?.statusText?.isEmpty == false })

        let ordinary = FixtureManagementClient()
        for method in [identityMethod, statusMethod] {
            do {
                _ = try await ordinary.call(method: method, params: [:])
                Issue.record("Unexpected fleet reply from the ordinary fixture: \(method)")
            } catch let error as ManagementCallError {
                #expect(error.message == "\(method): not supported by fixtures")
            }
        }
    }

    @Test func theHostedRootReportsScenePhaseAndProtectedDataChanges() async throws {
        let scene = try activeScene()
        let environment = makeEnvironment()
        var phases: [Bool] = []
        var locks: [Bool] = []
        let presence = RootViewController.PresenceLifecycle(setSceneActive: { actual, active in
            #expect(actual === environment)
            phases.append(active)
        }, setLocked: { actual, locked in
            #expect(actual === environment)
            locks.append(locked)
        })
        let host = RootViewController(
            environment: environment,
            activity: UserActivityMonitor(),
            sceneState: .foregroundInactive,
            pushReport: PushRegistrationReport(),
            presenceLifecycle: presence)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { host.dismantle(); window.isHidden = true }
        try await waitForRootAppearance(in: window)

        try #require(await eventually { !phases.isEmpty })
        #expect(phases == [false])
        host.setSceneState(.foregroundActive)
        try #require(await eventually { phases.count >= 2 })
        #expect(phases == [false, true])
        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        #expect(locks == [true, false])
        host.setSceneState(.foregroundInactive)
        try #require(await eventually { phases.count >= 3 })
        #expect(phases == [false, true, false])
    }

    @Test func coldAndWarmTapsAreQueuedOnceAndCallsReachTheSameRootPath() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        let report = PushRegistrationReport()
        let recorder = DutyRecorder()
        let cold = NSUserActivity(activityType: AgentCallActivity.type)
        let warm = NSUserActivity(activityType: AgentCallActivity.type)
        let message = NSUserActivity(activityType: "INSendMessageIntent")
        var resolved: [String] = []
        let delegate = AlfonsoSceneDelegate { activity in
            let requested = activity === cold ? "cold-agent" : "warm-agent"
            return AgentCallActivity.agentID(from: activity) { _ in
                resolved.append(requested)
                let intent = INStartCallIntent(callRecordFilter: nil, callRecordToCallBack: nil,
                    audioRoute: .unknown, destinationType: .normal, contacts: [
                        NotificationPicture.person(agentID: requested, agentName: requested, picture: nil),
                    ], callCapability: .audioCall)
                return INInteraction(intent: intent, response: nil)
            }
        }
        defer { delegate.sceneDidDisconnect(scene); previous?.makeKey() }

        func tap(_ askID: String) {
            let content = UNMutableNotificationContent()
            content.userInfo = [PushPayloadKeys.askID: askID]
            let request = UNNotificationRequest(identifier: askID, content: content, trigger: nil)
            app.handleNotificationTap(request) { report.enqueueTap($0) }
        }

        tap("cold-ask")
        try #require(await eventually { !report.pendingTaps.isEmpty })
        #expect(delegate.window == nil)
        let unpairedApp = PushAppDelegate(environment: makeEnvironment())
        delegate.connect(to: scene, app: unpairedApp, arguments: [], activities: [cold, message], actions: recorder.actions)
        let call = try #require(delegate.pendingAgentCall)
        #expect(call.value == "cold-agent")
        #expect(resolved == ["cold-agent"])
        #expect(report.takeTaps().map(\.claim) == [.ask("cold-ask")])

        call.value = nil
        tap("warm-ask")
        delegate.scene(scene, continue: warm)
        try #require(await eventually { !report.pendingTaps.isEmpty })
        await drain()
        #expect(report.takeTaps().map(\.claim) == [.ask("warm-ask")])
        #expect(report.takeTaps().isEmpty)
        #expect(call.value == "warm-agent" && resolved == ["cold-agent", "warm-agent"])
        try await waitForRootAppearance(in: delegate.window)
    }

    @Test func onlyOurAddressForANewComputerIsTaken() throws {
        func isMeant(_ address: String, _ type: String = NSUserActivityTypeBrowsingWeb) throws -> Bool {
            let activity = NSUserActivity(activityType: type)
            if type == NSUserActivityTypeBrowsingWeb { activity.webpageURL = try #require(URL(string: address)) }
            return AddComputerLink.isMeant(by: activity)
        }
        for address in ["https://cortexkit.io/add#4711.c2VjcmV0", "https://cortexkit.io/add", "https://CortexKit.io/add/"] {
            #expect(try isMeant(address), "\(address)")
        }
        for address in ["http://cortexkit.io/add", "https://cortexkit.io/address", "https://cortexkit.io/", "https://add.cortexkit.io/add",
                        "https://cortexkit.io:8443/add", "https://cortexkit.io.example/add", "https://example.com/add#cortexkit.io"] {
            #expect(try !isMeant(address), "\(address)")
        }
        #expect(try !isMeant("", AgentCallActivity.type))
    }

    @Test func aNewComputersCodeStartsTheAppOnTheWayToTheScanner() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let delegate = AlfonsoSceneDelegate { _ in nil }
        defer { delegate.sceneDidDisconnect(scene); previous?.makeKey() }
        let code = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        code.webpageURL = URL(string: "https://cortexkit.io/add#4711.c2VjcmV0")
        delegate.connect(to: scene, app: PushAppDelegate(environment: makeEnvironment()), arguments: [], activities: [code],
                         actions: DutyRecorder().actions)
        let root = try #require(delegate.window?.rootViewController)
        // This phone has no account yet, so it goes past the first page to the sign-in.
        #expect(await eventually { root.children.compactMap { $0 as? PairingFlowController }.first?.route == .signIn })
        #expect(delegate.pendingAgentCall?.value == nil)
        try await waitForRootAppearance(in: delegate.window)
    }

    @Test func sceneSkipsColdURLsAndNotificationResponsesAndRoutesWarmURLsOnlyToGoogle() throws {
        let scene = try NotificationTapWiringTestsHelpers.source("Alfonso/Navigation/AlfonsoSceneDelegate.swift")
        let delegate = try NotificationTapWiringTestsHelpers.source("Alfonso/Push/PushAppDelegate.swift")
        let root = try NotificationTapWiringTestsHelpers.source("Alfonso/Navigation/RootViewController.swift")
        let project = try NotificationTapWiringTestsHelpers.source("project.yml")
        #expect(scene.contains("activities: options.userActivities"))
        #expect(!scene.contains(".urlContexts") && !scene.contains(".notificationResponse"))
        #expect(scene.components(separatedBy: "openURLContexts").count == 2)
        #expect(scene.contains("if forwardGoogleReturn(context.url, from: ObjectIdentifier(scene)) { break }"))
        #expect(!delegate.contains("open url:"))
        #expect(project.components(separatedBy: "CFBundleURLTypes:").count == 2)
        #expect(project.components(separatedBy: "CFBundleURLSchemes:").count == 2)
        #expect(!root.contains(".onOpenURL"))
        #expect(!root.contains(".onContinueUserActivity"))
    }

    private func waitForRootAppearance(in window: UIWindow?) async throws {
        let host = try #require(window?.rootViewController as? RootViewController)
        try await readTestProgress("The scene root never finished appearing") { host.hasAppearedForTesting }
    }

    private func activeScene() throws -> UIWindowScene {
        try #require(foregroundScene)
    }

    private var foregroundScene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }

    private func makeEnvironment(client: any ManagementClient = ProjectsFixtureClient(), paired: Bool = false) -> AppEnvironment {
        AppEnvironment(managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: paired))
    }
}

@MainActor
private final class DutyRecorder {
    var richMetrics = 0
    var watchStarts = 0
    var watchCancellations = 0
    var approvals: [ObjectIdentifier] = []
    var renewals = 0
    var modelChoices = 0
    var migrations = 0

    var finishedLaunch: Bool {
        richMetrics >= 1 && watchStarts >= 1 && approvals.count >= 1 && renewals >= 1 && modelChoices >= 1
    }

    var actions: RootSurfaceDuties.Actions {
        .init(useRichTextMetrics: { self.richMetrics += 1 }, watchNetworkPath: { _ in
            self.watchStarts += 1
            do { try await Task.sleep(for: .seconds(600)) }
            catch is CancellationError { self.watchCancellations += 1 }
            catch { Issue.record(error) }
        }, renewDeviceToken: { self.renewals += 1 }, refreshDeviceApprovals: {
            self.approvals.append(ObjectIdentifier($0))
        }, prefetchModelChoices: { _ in self.modelChoices += 1 }, migrateKeychain: { self.migrations += 1 })
    }
}

@MainActor
private final class PollRecorder {
    private(set) var starts = 0
    private(set) var cancellations = 0
    private(set) var maxConcurrent = 0
    private var inProgress = 0

    func sleep(_: Duration) async {
        starts += 1
        inProgress += 1
        maxConcurrent = max(maxConcurrent, inProgress)
        defer { inProgress -= 1 }
        do { try await Task.sleep(for: .seconds(600)) }
        catch is CancellationError { cancellations += 1 }
        catch { Issue.record(error) }
    }
}
