import SignedKit
import SubcFed
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private actor ControlledPairingStore: PairingStateStore {
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    func isPaired() async -> Bool {
        await withCheckedContinuation { waiters.append($0) }
    }

    func setPaired(_ paired: Bool) async {}

    func release(_ paired: Bool) async {
        while waiters.isEmpty { await Task.yield() }
        let current = waiters
        waiters.removeAll()
        for waiter in current { waiter.resume(returning: paired) }
    }
}

/// Stands in for the two-second local network browse, and ends only when told to.
private final class HeldBrowse: Sendable {
    private let state = LockedValue((started: 0, finished: false, waiters: [CheckedContinuation<Void, Never>]()))
    var started: Int { state.withLock { $0.started } }

    func run() async {
        await withCheckedContinuation { continuation in
            let finished = state.withLock { state in
                state.started += 1
                if !state.finished { state.waiters.append(continuation) }
                return state.finished
            }
            if finished { continuation.resume() }
        }
    }

    func finish() {
        let waiters = state.withLock { state in
            state.finished = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

@MainActor
private final class RootRouterHarness: AsyncPredicateTestWaits {
    let client = ProjectsFixtureClient()
    let warmer = FixtureLocalNetworkPermissionWarmer()
    let report = PushRegistrationReport()
    let environment: AppEnvironment
    private(set) var root: RootViewController?
    private(set) var window: UIWindow?
    private weak var previousWindow: UIWindow?

    init(store: any PairingStateStore = InMemoryPairingStateStore(paired: true), login: LoginModel? = nil,
         liveWarmer: (any LocalNetworkPermissionWarmer)? = nil, computers: [AppEnvironment.ComputerClient] = []) {
        environment = AppEnvironment(
            managementClient: client,
            transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: liveWarmer ?? warmer,
            pairingStateStore: store, loginModel: login, computerClients: computers)
    }

    func mount(sceneState: UIScene.ActivationState = .foregroundActive,
               diagnostics: DiagnosticsPageFactory? = nil,
               projectsPollSleep: (@MainActor (Duration) async -> Void)? = nil) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = RootViewController(
            environment: environment,
            activity: UserActivityMonitor(),
            sceneState: sceneState,
            pushReport: report, projectsPollSleep: projectsPollSleep)
        previousWindow = scene.keyWindow
        root.diagnosticsFixture = diagnostics
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.loadViewIfNeeded()
        self.root = root
        self.window = window
        #if DEBUG
        SettingsNavigationTesting.open = nil
        SettingsNavigationTesting.close = nil
        #endif
    }

    /// Presses the bell as the home page's own button does.
    func pressBell() throws {
        let shell = try #require(root?.router.home?.shell, "the home page isn't there")
        shell.onBell?()
    }

    func waitForHome() async throws {
        try #require(await eventually {
            self.root?.hasAppearedForTesting == true && self.root?.router.home != nil
                && self.root?.router.navigation.viewControllers.count == 1
        })
        root?.router.home?.loadViewIfNeeded()
        root?.router.home?.view.layoutIfNeeded()
    }

    var controllers: [UIViewController] {
        guard let root = window?.rootViewController else { return [] }
        var found: [UIViewController] = []
        var pending = [root]
        while let next = pending.popLast() {
            found.append(next)
            pending.append(contentsOf: next.children)
            if let presented = next.presentedViewController { pending.append(presented) }
        }
        return found
    }

    func bellNavigation() -> UINavigationController? {
        controllers.compactMap { $0 as? UINavigationController }.first {
            $0 !== root?.router.navigation && $0.viewControllers.first?.navigationItem.title == "Needs you"
        }
    }

    func control(named label: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label { return control }
        for child in view.subviews {
            if let found = control(named: label, in: child) { return found }
        }
        return nil
    }

    func activate(named label: String) -> Bool {
        guard let window else { return false }
        window.layoutIfNeeded()
        let element = WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == label }
        return element?.accessibilityActivate() ?? false
    }

    func tearDown() {
        root?.dismantle()
        environment.projects.stopPolling()
        // UIKit still needs the controller to finish hiding the window.
        window?.isHidden = true
        previousWindow?.makeKey()
        window = nil
        root = nil
    }
}

@MainActor
@Suite(.serialized)
struct RootRouterTests: AsyncPredicateTestWaits {
    @Test(arguments: [true, false])
    func onlyTheAccountRemovalEndSurvivesRemovingTheLastPairing(keepsRemovalEnd: Bool) async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                AppStores.use(AppStores(temporaryFolder: folder))
                let device = PairedComputer(peerPublicKeyHex: RemoveComputerSamples.laptop, name: RemoveComputerSamples.name)
                PairedComputerList.save([device])
                let gate = AccountDeletionGate(defaults: MemorySettings())
                let link = PhoneLink(stateStoreNamespace: FedSettings.legacyPeerLabel, deletionGate: gate)
                let client = try FedManagementClient(computer: device, account: FedSettings(), dialOverride: { throw FedFailure.disconnected },
                    handshakePacer: HandshakePacer(), link: link, connectionLog: OwnProofTestsHelpers.quietLog())
                let environment = AppEnvironment(managementClient: client, transportDescription: device.name,
                    enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: DevProvisionedPairingStateStore(), computerClients: [.init(computer: device, client: client)],
                    link: link, deletionGate: gate)
                environment.clearCopies = {}
                let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive)
                let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let previous = scene.keyWindow
                let window = UIWindow(windowScene: scene)
                window.rootViewController = root
                window.makeKeyAndVisible()
                defer { root.dismantle(); window.isHidden = true; previous?.makeKey() }
                try #require(await eventually { root.hasAppearedForTesting && root.router.home != nil })

                let removeLocal: () async -> Void = {
                    await PhoneAppAttestKeys.$injected.withValue(MemoryPhoneAppAttestKeys()) {
                        await environment.removePairedComputer(key: device.id)
                    }
                }
                let sheet: RemoveComputerSheet?
                if keepsRemovalEnd {
                    let ask = try RemoveComputerSamples.row("phone (off): challenge").reply.came
                    let send = try RemoveComputerSamples.row("phone (off): decide").reply.came
                    let visit = try RemoveComputerVisit(target: .init(id: device.id, name: device.name), languages: ["en"],
                        work: .init(request: { operation, _ in operation == .ask ? ask : send },
                            check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in .body(body: "signed bytes") }, removed: { _ in await removeLocal(); return [] }))
                    let question = RemoveComputerSheet(visit: visit, canOpenKeys: { !environment.computerClients.isEmpty })
                    sheet = question
                    root.presentComputerRemoval(question)
                    try #require(await eventually { root.presentedViewController === question && visit.turn.page.button?.works == true })
                    visit.press()
                } else {
                    sheet = nil
                    root.showConnectionSettings()
                    let covered = await eventually { root.coverage.connectionSettings }
                    try #require(covered, """
                        the page didn't open: cover \(String(describing: root.currentCover)), \
                        presents \(String(describing: root.presentedViewController)), \
                        opening \(root.presentedViewController?.isBeingPresented == true), \
                        closing \(root.presentedViewController?.isBeingDismissed == true), \
                        in a window \(root.viewIfLoaded?.window != nil), scene \(scene.activationState.rawValue)
                        """)
                    await removeLocal()
                }
                try #require(await eventually { root.children.contains { $0 is PairingFlowController } && root.router.home == nil })
                #expect(PairedComputerList.load().isEmpty)
                if let sheet {
                    #expect(root.presentedViewController === sheet && sheet.visit.turn.removed != nil)
                    #expect(WindowAccessibilityTree.contains(label: "Done", in: window))
                    #expect(!WindowAccessibilityTree.contains(label: "Open Sign-ins & keys", in: window))
                    #expect(sheet.accessibilityPerformEscape())
                }
                try #require(await eventually { root.presentedViewController == nil && root.currentCover == nil })
                #expect(root.children.contains { $0 is PairingFlowController })
            }
        }
    }

    @Test func quotasFromBudgetsRevealsHomeWithoutTheDrawerThatOpenedBudgets() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount(sceneState: .foregroundInactive)
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        let navigation = root.router.navigation
        let shell = try #require(root.router.home?.shell)
        let sample = try BudgetsTestsHelpers.sample("budget-owner-v1.4", "status-day-one.reply")
        let status = try BudgetWire.decode(BudgetStatus.self, from: sample)
        let computer = BudgetsModel.Computer(key: "home", name: "Home", client: app.client)
        root.router.useBudgetsModelForTesting(BudgetsModel(computers: [computer],
            reading: .init(computer: computer, status: status, events: [], readAt: Date())))

        shell.onMenu?()
        let menu = try #require(shell.children.compactMap { $0 as? MenuDrawerViewController }.first)
        menu.onSelect?(.budgets)
        try #require(await eventually {
            navigation.topViewController is BudgetsPage && navigation.transitionCoordinator == nil
                && shell.drawerCard.window == nil
        })
        let budgets = try #require(navigation.topViewController as? BudgetsPage)
        try #require(menu.parent === shell)
        // The link only mounts as it scrolls into view.
        window.layoutIfNeeded()
        let scroll = budgets.scroll
        try #require(scroll.bounds.height > 0)
        let label = "Subscriptions are on Quotas"
        var link: UIControl?
        for offset in stride(from: CGFloat.zero, through: scroll.contentSize.height, by: scroll.bounds.height / 2) {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            scroll.layoutIfNeeded()
            if let button = app.control(named: label, in: scroll) {
                link = button
                break
            }
        }
        let button = try #require(link)
        scroll.scrollRectToVisible(button.convert(button.bounds, to: scroll), animated: false)
        window.layoutIfNeeded()
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        try #require(window.hitTest(center, with: nil)?.isDescendant(of: button) == true)
        button.sendActions(for: .touchUpInside)

        try #require(await eventually {
            navigation.topViewController === root.router.home && navigation.transitionCoordinator == nil
                && shell.drawerCard.window === window
        })
        #expect(shell.section == .quotas)
        #expect(shell.children.contains { $0 is QuotasPage && $0.viewIfLoaded?.window === window })
        #expect(menu.parent == nil && !shell.drawerCard.accessibilityElementsHidden)
    }

    /// iOS blocks a local dial until the permission prompt was raised, so the
    /// first launch finishes the warm-up before home. A later launch has no
    /// reason to wait, and shows home while the browse is still running.
    @Test func homeWaitsForTheWarmUpOnlyUntilOneHasFinishedOnThisInstall() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/warmed")
        defer { try? FileManager.default.removeItem(at: marker.deletingLastPathComponent()) }

        for firstLaunch in [true, false] {
            let browse = HeldBrowse()
            let store = ControlledPairingStore()
            let app = RootRouterHarness(store: store, liveWarmer: LiveLocalNetworkPermissionWarmer(
                marker: marker, browse: { await browse.run() }))
            defer {
                browse.finish()
                app.tearDown()
            }
            try app.mount()
            let root = try #require(app.root)
            #expect(root.view.subviews.contains { $0 is UIActivityIndicatorView })
            #expect(root.router.home == nil)

            await store.release(true)
            if firstLaunch {
                try #require(await eventually { browse.started == 1 })
                #expect(root.view.subviews.contains { $0 is UIActivityIndicatorView })
                #expect(root.router.home == nil)
                browse.finish()
            }
            // On the later launch the browse is still held here.
            try await app.waitForHome()
            #expect(!root.view.subviews.contains { $0 is UIActivityIndicatorView })
            #expect(root.router.navigation.viewControllers.first === root.router.home)
            #expect(root.router.navigation.isNavigationBarHidden)
            #expect(await eventually { browse.started == 1 })
        }
    }

    @Test func unpairedRootBuildsTheHostedPairingFlow() async throws {
        let store = ControlledPairingStore()
        let app = RootRouterHarness(store: store)
        defer { app.tearDown() }
        try app.mount()
        await store.release(false)
        let root = try #require(app.root)
        try #require(await eventually { root.hasAppearedForTesting && root.pairingModel != nil })
        #expect(root.router.home == nil)
        #expect(root.children.contains { $0 is PairingFlowController })
    }

    @Test func pairingRouteChangeKeepsRootConnectionSettingsOpen() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        try app.mount()
        let root = try #require(app.root)
        try #require(await eventually { root.hasAppearedForTesting && root.pairingModel != nil })
        let model = try #require(root.pairingModel)
        let flow = try #require(root.children.compactMap { $0 as? PairingFlowController }.first)
        root.showConnectionSettings()
        try #require(await eventually { root.coverage.connectionSettings })
        let settings = try #require(root.presentedViewController as? ConnectionSettingsContainer)

        model.markRevoked()
        try #require(await eventually { flow.route == .revoked })
        #expect(root.presentedViewController === settings && !settings.isBeingDismissed)
        #expect(root.currentCover == .connectionSettings && root.coverage.connectionSettings)
    }

    /// Without a computer there's no home, whose menu leads to Settings otherwise. The gear above the setup pages does it then, so
    /// that the person can still delete the account or take the phone off it.
    @Test func theGearOpensSettingsForAnAccountWithoutAComputer() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        try app.mount()
        let root = try #require(app.root)
        try #require(await eventually { root.hasAppearedForTesting && root.pairingModel != nil })
        let gear = try #require(root.view.subviews.compactMap { $0 as? SetupGear }.first)

        root.isOnAccount = { false }
        gear.sendActions(for: .touchUpInside)
        try #require(await eventually { root.coverage.connectionSettings })
        let diagnostics = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        await withCheckedContinuation { done in diagnostics.dismiss(animated: false) { done.resume() } }

        root.isOnAccount = { true }
        gear.sendActions(for: .touchUpInside)
        try #require(await eventually { root.presentedViewController is SettingsSheet && root.coverage.connectionSettings })
        let sheet = try #require(root.presentedViewController as? SettingsSheet)
        let settings = try #require(sheet.topViewController as? SettingsPage)
        settings.close?()
        try #require(await eventually { root.presentedViewController == nil && root.currentCover == nil && !root.coverage.connectionSettings })
    }

    @Test func pairingRouteChangeDismissesTheHostedPairingScanner() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        try app.mount()
        let root = try #require(app.root)
        try #require(await eventually { root.hasAppearedForTesting && root.pairingModel != nil })
        let model = try #require(root.pairingModel)
        let flow = try #require(root.children.compactMap { $0 as? PairingFlowController }.first)
        model.setFixtureState(.pairComputer)
        try #require(await eventually { flow.route == .pairComputer })
        let page = try #require(flow.topViewController as? PairComputerController)
        let scanner = try #require(PairingLaunchFixture.make(.scanDenied) as? QRPairingController)
        page.presentPairingScanner(scanner)
        try #require(await eventually { scanner.presentingViewController != nil && scanner.transitionCoordinator == nil })

        model.markRevoked()
        try #require(await eventually { flow.route == .revoked && scanner.presentingViewController == nil })
        #expect(root.currentCover == nil && !root.coverage.connectionSettings)
    }

    @Test func liveRootRoutesTouchesToHomeControlsOutsideTheToastCard() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount(sceneState: .foregroundInactive)
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        let shell = try #require(root.router.home?.shell as? HomeViewController)
        let toastHost = try #require(root.view.subviews.compactMap { $0 as? ToastHostView }.first)
        let dockItem = DockItem(agentID: "touch-test-agent", displayName: "Touch test agent", avatar: nil,
                                waitingCount: 0, isBlocking: false)
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        func windowCentre(of frame: CGRect) -> CGPoint {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            return window.screen.coordinateSpace.convert(center, to: window)
        }

        func visibleControls() -> [(UIView, CGPoint)] {
            WindowAccessibilityTree.elements(in: window).compactMap { element in
                guard let control = element as? UIView, control.isDescendant(of: shell.view),
                      control is UIControl || control.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) == true
                else { return nil }
                let centre = windowCentre(of: control.accessibilityFrame)
                guard window.bounds.contains(centre) else { return nil }
                var ancestor = control.superview
                while let view = ancestor, view !== window {
                    if view.clipsToBounds, !view.bounds.contains(view.convert(centre, from: window)) { return nil }
                    ancestor = view.superview
                }
                return (control, centre)
            }
        }

        func checkHomeHits() async throws {
            let expected: Set = ["Menu", "Needs you", "Filter", "Touch test agent"]
            // The live coordinator can adopt its initial empty fixture fleet
            // while the window is mounting. Keep the exercise independent of it.
            try #require(await eventually {
                if expected.isSubset(of: Set(visibleControls().compactMap { $0.0.accessibilityLabel })) { return true }
                shell.setFleet([dockItem], focusedID: dockItem.agentID, mainAgentID: dockItem.agentID)
                shell.setAttention(count: 1, showsBell: true)
                window.layoutIfNeeded()
                return false
            })
            let controls = visibleControls()
            let labels = Set(controls.compactMap { $0.0.accessibilityLabel })
            #expect(expected.isSubset(of: labels))
            for (control, centre) in controls {
                let hit = window.hitTest(centre, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true,
                        "Hit for \(control.accessibilityLabel ?? "home control") went to \(String(describing: hit))")
            }
        }

        try await checkHomeHits()
        app.environment.toasts.show("A fixture notice")
        try #require(await eventually { WindowAccessibilityTree.contains(label: "A fixture notice", in: window) })
        let toast = try #require(WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "A fixture notice" })
        let toastPoint = windowCentre(of: toast.accessibilityFrame)
        try #require(window.bounds.contains(toastPoint))
        try #require(await eventually { window.hitTest(toastPoint, with: nil)?.isDescendant(of: toastHost) == true })
        try await checkHomeHits()
        app.environment.toasts.dismiss()
        try #require(await eventually { window.hitTest(toastPoint, with: nil)?.isDescendant(of: toastHost) != true })

        // Dispatch directly as well: hit testing and drawer ownership are
        // independent, so both must work even with no agents in the fleet.
        let menu = try #require(app.control(named: "Menu", in: shell.view))
        menu.sendActions(for: .touchUpInside)
        try #require(await eventually { shell.children.contains { $0 is MenuDrawerViewController } })
    }

    enum CoveringState: CaseIterable, Sendable {
        case pushedRoute, connectionSettings, addComputer, securityNotice, bell, rootSheet
    }

    @Test(arguments: CoveringState.allCases)
    func presenceIsCoveredOnlyByRootNavigation(state: CoveringState) {
        var coverage = RootPresenceCoverage()
        #expect(!coverage.isCovered)
        switch state {
        case .pushedRoute: coverage.stackDepth = 2
        case .connectionSettings: coverage.connectionSettings = true
        case .addComputer: coverage.addComputer = true
        case .securityNotice: coverage.securityNotice = true
        case .bell: coverage.bell = true
        case .rootSheet: coverage.otherRootSheet = true
        }
        #expect(coverage.isCovered)
    }

    @Test func drawerAndChatPresentedPickerDoNotCoverPresence() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let shell = try #require(root.router.home?.shell as? UIViewController)

        let drawer = UIViewController()
        shell.present(drawer, animated: false)
        try #require(await eventually { drawer.presentingViewController != nil })
        #expect(!root.coverage.isCovered)
        await withCheckedContinuation { continuation in
            drawer.dismiss(animated: false) { continuation.resume() }
        }

        let chatChild = UIViewController()
        shell.addChild(chatChild)
        chatChild.didMove(toParent: shell)
        let picker = UIViewController()
        chatChild.present(picker, animated: false)
        try #require(await eventually { picker.presentingViewController != nil })
        #expect(!root.coverage.isCovered)
        await withCheckedContinuation { continuation in
            picker.dismiss(animated: false) { continuation.resume() }
        }
        chatChild.willMove(toParent: nil)
        chatChild.removeFromParent()
        #expect(!root.coverage.isCovered)
    }

    @Test func bellPushesAskInsideSheetAndBackLeavesHomeAlone() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.router.attentionList.isPresented = true
        try #require(await eventually {
            root.currentCover == .bell && root.router.attentionList.openAskForTesting != nil
        })
        let bell = try #require(app.bellNavigation())
        #expect(bell.viewControllers.count == 1)
        #expect(root.router.navigation.viewControllers.count == 1)

        root.router.attentionList.openAskForTesting?("ask_a1")
        try #require(await eventually {
            bell.viewControllers.count == 2 && root.router.attentionList.closePageForTesting != nil
        })
        #expect(bell.topViewController?.preferredTransition == nil)
        #expect(root.router.navigation.viewControllers.count == 1)
        root.router.attentionList.closePageForTesting?()

        try #require(await eventually { bell.viewControllers.count == 1 })
        #expect(root.currentCover == .bell)
        #expect(root.presentedViewController != nil)
        #expect(root.router.navigation.viewControllers.count == 1)
    }

    @Test func noticeTapWaitsForDismissalThenOpensTheBell() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.showConnectionSettings()
        try #require(await eventually { root.currentCover == .connectionSettings })

        app.report.enqueueTap(NotificationTapRouting(claim: .notice(1)))

        try #require(await eventually { root.currentCover == .bell })
        #expect(root.router.attentionList.tab == .notices)
        #expect(root.router.links.notice.values.isEmpty)
        #expect(app.report.pendingTaps.isEmpty)
    }

    @Test func addComputerDoneClearsCoverageAndAllowsReopening() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)

        root.showAddComputer()
        try #require(await eventually { root.coverage.addComputer })
        let first = try #require(root.presentedViewController as? AddComputerSheet)
        try #require(app.control(named: "Done", in: first.navigationBar)).sendActions(for: .touchUpInside)
        try #require(await eventually { first.presentingViewController == nil })
        #expect(root.currentCover == nil)
        #expect(!root.coverage.addComputer)

        root.showAddComputer()
        let reopened = await eventually { root.presentedViewController is AddComputerSheet && root.coverage.addComputer }
        try #require(reopened)
        let second = try #require(root.presentedViewController as? AddComputerSheet)
        #expect(second !== first)
        try #require(app.control(named: "Done", in: second.navigationBar)).sendActions(for: .touchUpInside)
        try #require(await eventually { root.presentedViewController == nil })
        #expect(root.currentCover == nil)
        #expect(!root.coverage.addComputer)
    }

    @Test func connectionSettingsDoneClearsCoverageAndAllowsReopening() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)

        root.showConnectionSettings()
        try #require(await eventually { root.coverage.connectionSettings })
        let first = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        try #require(app.activate(named: "Done"))
        try #require(await eventually { first.presentingViewController == nil })
        #expect(root.currentCover == nil)
        #expect(!root.coverage.connectionSettings)

        root.showConnectionSettings()
        try #require(await eventually {
            root.presentedViewController is ConnectionSettingsContainer && root.coverage.connectionSettings
        })
        let second = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        #expect(second !== first)
        try #require(app.activate(named: "Done"))
        try #require(await eventually { root.presentedViewController == nil })
        #expect(root.currentCover == nil)
        #expect(!root.coverage.connectionSettings)
    }

    @Test func detachedCoverDoesNotBlockAnotherPresentationOfTheSameCover() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.showAddComputer()
        try #require(await eventually { root.coverage.addComputer })
        let first = try #require(root.presentedViewController as? AddComputerSheet)

        await withCheckedContinuation { continuation in
            first.dismiss(animated: false) { continuation.resume() }
        }
        #expect(root.presentedViewController == nil)
        root.showAddComputer()
        try #require(await eventually {
            root.presentedViewController is AddComputerSheet && root.presentedViewController !== first
                && root.currentCover == .addComputer && root.coverage.addComputer
        })
    }

    /// The Camera app can only wake this one up: nothing that it read comes along.
    @Test func aNewComputersCodeSeenByTheCameraAppOpensTheScannerOnce() async throws {
        // The sheet over home reads the account through a paired computer's connection.
        let studio = PairedComputer(peerPublicKeyHex: String(repeating: "6", count: 64), name: "Studio")
        let link = PhoneLink(stateStoreNamespace: FedSettings.legacyPeerLabel, deletionGate: AccountDeletionGate(defaults: MemorySettings()))
        let connection = try FedManagementClient(computer: studio, account: FedSettings(), dialOverride: { throw FedFailure.disconnected },
                                                 handshakePacer: HandshakePacer(), link: link, connectionLog: OwnProofTestsHelpers.quietLog())
        let app = RootRouterHarness(computers: [.init(computer: studio, client: connection)])
        defer { app.tearDown() }
        try app.mount()
        let root = try #require(app.root)
        // The app has just been started by the code, and home isn't there yet.
        root.openScanner()
        try #require(await eventually { (root.presentedViewController as? AddComputerSheet)?.presentedViewController is QRPairingController })
        let sheet = try #require(root.presentedViewController as? AddComputerSheet)
        let scanner = try #require(sheet.presentedViewController as? QRPairingController)
        #expect(scanner.model.step == .scanning)
        #expect(root.currentCover == .addComputer && root.coverage.addComputer)

        root.openScanner()
        #expect(root.presentedViewController === sheet && sheet.presentedViewController === scanner)

        await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }
        root.openScanner()
        try #require(await eventually { sheet.presentedViewController is QRPairingController })
        #expect(root.presentedViewController === sheet)
    }

    @Test func aPhoneWithoutAnAccountSignsInBeforeItScansTheCode() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        try app.mount()
        let root = try #require(app.root)
        try #require(await eventually { root.hasAppearedForTesting && root.pairingModel != nil })
        let model = try #require(root.pairingModel)
        let flow = try #require(root.children.compactMap { $0 as? PairingFlowController }.first)
        #expect(flow.route == .welcome)

        root.openScanner()
        try #require(await eventually { flow.route == .signIn })
        #expect(flow.presentedViewController == nil)

        model.setFixtureState(.pairComputer)
        try #require(await eventually { (flow.topViewController as? PairComputerController)?.pairingScanner?.presentingViewController != nil })
        // Opened again there, it neither starts over nor goes back to the sign-in.
        let scanner = (flow.topViewController as? PairComputerController)?.pairingScanner
        root.openScanner()
        #expect(flow.route == .pairComputer)
        #expect((flow.topViewController as? PairComputerController)?.pairingScanner === scanner)
    }

    private final class ScannerReturnProbe: UIViewController {
        var appearances = 0

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appearances += 1
        }
    }

    @Test func openingBellDismissesTheAddComputerCoverAndScannerWithoutInterruptingTheSave() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.showAddComputer()
        try #require(await eventually { root.coverage.addComputer })
        let sheet = try #require(root.presentedViewController as? AddComputerSheet)
        try #require(await eventually { sheet.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil })

        let key = try QRSample.code().computerKeyHex
        let attempt = ScriptedAttempt(words: PairingLaunchFixture.words, decision: .granted)
        let gate = SharedSocketTestsHelpers.Gate()
        var saved: [PairedComputer] = []
        let model = QRPairingModel(
            dialer: ScriptedDialer(attempt: attempt),
            accountRows: {
                [.init(x25519PubkeyHex: key, ed25519PubkeyHex: String(repeating: "f", count: 64), name: "Studio",
                       platform: "linux", candidates: [], lastSeenMs: "1", online: true,
                       reenrolledAfterTombstone: false, capabilities: ["fed-serve"])]
            },
            paired: { [] }, save: { computer in
                await gate.wait()
                saved.append(computer)
            }, now: { QRSample.now }, spentCodes: SpentPairingCodes(), appAttestSupported: false)
        // Dismissing both screens at once can start the sheet's disappearance
        // while it is still reappearing from under the full-screen scanner.
        let page = try #require(sheet.topViewController)
        let probe = ScannerReturnProbe()
        page.addChild(probe)
        probe.view.frame = .zero
        page.view.addSubview(probe.view)
        probe.didMove(toParent: page)
        let scanner = QRPairingController(model: model, fixtureCamera: .denied)
        scanner.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            sheet.present(scanner, animated: false) { continuation.resume() }
        }
        try #require(sheet.presentedViewController === scanner)
        let covered = probe.appearances
        await model.scanned(QRSample.text())
        let saving = model.confirmAccepted(token: try #require(model.confirmationToken))
        #expect(await eventually { await gate.isWaiting && scanner.isModalInPresentation })

        root.router.attentionList.isPresented = true
        #expect(await eventually {
            root.presentedViewController is AttentionSheetController && root.currentCover == .bell && root.coverage.bell
        })
        #expect(sheet.presentingViewController == nil && scanner.presentingViewController == nil)
        #expect(probe.appearances == covered + 1, "The sheet must finish reappearing before it closes")
        #expect(!root.coverage.addComputer)
        #expect(model.isSaving && saved.isEmpty)

        await gate.release()
        await saving.value
        #expect(saved.map(\.id) == [key])
        if case .paired = model.step {} else { Issue.record("Expected the pairing to finish after the scanner closed") }
    }

    /// An alert tapped while a page's own sheet is open once left the bell
    /// waiting for a sheet that never came, and dead until the next launch.
    @Test func theBellOpensOverAPagesOwnSheet() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let sheet = UIViewController()
        await withCheckedContinuation { done in root.present(sheet, animated: false) { done.resume() } }

        try app.pressBell()
        try #require(await eventually { sheet.presentedViewController is AttentionSheetController && root.coverage.bell })

        // The sheet takes the bell with it. The next press opens it again.
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
        try #require(await eventually { root.currentCover == nil && !root.router.attentionList.isPresented })
        #expect(!root.coverage.bell)
        try app.pressBell()
        #expect(await eventually { root.presentedViewController is AttentionSheetController && root.coverage.bell })
    }

    @Test func theBellWaitsForASheetThatIsClosing() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let sheet = UIViewController()
        await withCheckedContinuation { done in root.present(sheet, animated: false) { done.resume() } }

        sheet.dismiss(animated: true)
        try app.pressBell()
        try #require(await eventually { root.presentedViewController is AttentionSheetController && root.coverage.bell })

        // Close still works on a bell that had to wait.
        root.router.attentionList.isPresented = false
        #expect(await eventually { root.presentedViewController == nil && root.currentCover == nil })
    }

    @Test func aPressOpensTheBellAgainAfterItWentAwayUnnoticed() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        try app.pressBell()
        try #require(await eventually { root.coverage.bell })
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
        try app.pressBell()
        try #require(await eventually { root.presentedViewController is AttentionSheetController && root.coverage.bell })
        root.router.attentionList.isPresented = false
        #expect(await eventually { root.presentedViewController == nil && root.currentCover == nil })
    }

    @Test func securityNoticeWaitsForDismissalAndClearsOnlyAfterItCloses() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.showConnectionSettings()
        try #require(await eventually { root.currentCover == .connectionSettings })
        app.environment.deviceApprovalScreen.model.pushOpening = DeviceApprovalPushOpening(
            kind: "enrollment", noticeID: "notice", phase: .verifying)
        try await Task.sleep(for: .milliseconds(50))
        #expect(root.currentCover == .connectionSettings)

        root.router.revealHomeForCall()
        try #require(await eventually { root.currentCover == .securityNotice })
        #expect(app.environment.deviceApprovalScreen.model.pushOpening?.noticeID == "notice")
        root.router.revealHomeForCall()
        try #require(await eventually { root.currentCover == nil })
        #expect(app.environment.deviceApprovalScreen.model.pushOpening == nil)
    }

    @Test func toastRaisedWhileBellIsPresentedStaysBelowTheSheet() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        root.router.attentionList.isPresented = true
        try #require(await eventually { root.coverage.bell })
        let bell = try #require(root.presentedViewController)
        app.environment.toasts.show("A notice raised behind the bell")
        let toastHost = try #require(root.view.subviews.compactMap { $0 as? ToastHostView }.first)
        try #require(await eventually { toastHost.subviews.first?.accessibilityLabel == "A notice raised behind the bell" })
        let card = try #require(toastHost.subviews.first)
        let point = toastHost.convert(card.center, to: window)
        let stackIndex = try #require(root.view.subviews.firstIndex(of: root.router.navigation.view))
        let toastIndex = try #require(root.view.subviews.firstIndex(of: toastHost))
        #expect(stackIndex < toastIndex)
        #expect(bell.view.convert(point, from: window).y > 0)
        #expect(window.hitTest(point, with: nil)?.isDescendant(of: bell.view) == true)

        root.router.attentionList.isPresented = false
        try #require(await eventually { root.currentCover == nil })
        app.environment.toasts.show("An actionable ask", route: ToastRoute(ask: AskRoute(requestID: "ask_b1")))
        try #require(await eventually {
            (window.hitTest(point, with: nil) as? UIControl)?.accessibilityLabel == "An actionable ask"
        })
        let action = try #require(window.hitTest(point, with: nil) as? UIControl)
        action.sendActions(for: .touchUpInside)
        try #require(await eventually { root.router.externalRoutesForTesting == [.ask(AskRoute(requestID: "ask_b1"))] })
        #expect(app.environment.toasts.current == nil)
    }

    @Test func clientSwapLeavesConnectionSettingsOpenAndClosedHomeSheetsClosed() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.showConnectionSettings()
        try #require(await eventually { root.coverage.connectionSettings })
        let settings = try #require(root.presentedViewController)
        let oldHome = ObjectIdentifier(try #require(root.router.home))
        app.environment.replaceFixtureClientForTesting(ProjectsFixtureClient())
        try #require(await eventually { root.router.home.map(ObjectIdentifier.init) != oldHome })
        #expect(root.presentedViewController === settings)
        #expect(root.currentCover == .connectionSettings && root.coverage.connectionSettings)
        #expect(!root.router.attentionList.isPresented)
        #expect(app.environment.deviceApprovalScreen.model.pushOpening == nil)
        root.router.revealHomeForCall()
        try #require(await eventually { root.presentedViewController == nil })
        #expect(root.currentCover == nil)
    }

    /// The menu holds notices back while it's open, but Settings opens over
    /// it, and cancelling the account's deletion there answers with one.
    @Test func settingsOverTheOpenMenuShowsItsNotices() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let router = try #require(app.root?.router)
        router.home?.shell?.onMenu?()
        try #require(await eventually { app.environment.toasts.isHeld })
        router.open(.settings(.settings))
        #expect(await eventually { !app.environment.toasts.isHeld })
    }

    @Test func clientSwapRebuildsSettingsAndRestartsHomeWithoutClosingAddComputer() async throws {
        let app = RootRouterHarness()
        let polls = PollSleeper()
        defer { app.tearDown(); polls.release() }
        try app.mount(projectsPollSleep: polls.sleep)
        try await app.waitForHome()
        let root = try #require(app.root)
        let router = root.router!
        let askList = FedOperation.askListPendingForUser.rawValue
        try #require(await eventually { polls.durations.count == 1 })
        #expect(await app.client.callCount(for: askList) == 1)
        var coordinator = try #require(router.homeCoordinatorForTesting) as HomeShellLiveCoordinator?
        weak var oldCoordinator = coordinator
        weak var oldHome = router.home
        weak var oldShell = router.home?.shell
        #expect(coordinator?.observesExternalLinksForTesting == true)
        #expect(coordinator?.isWatchingForTesting == true)
        router.open(.settings(.settings))
        try #require(await eventually { root.coverage.stackDepth == 2 })
        weak var oldSettings = router.navigation.topViewController
        root.showAddComputer()
        try #require(await eventually { root.coverage.addComputer })
        let addComputer = try #require(root.presentedViewController)
        app.environment.toasts.setHeld(true)

        let replacement = ProjectsFixtureClient()
        app.environment.replaceFixtureClientForTesting(replacement)
        try #require(await eventually {
            router.navigation.topViewController !== oldSettings && polls.durations.count == 2
        })
        #expect(router.navigation.viewControllers.count == 2)
        let settings = try #require(router.navigation.topViewController as? SettingsPage)
        #expect(settings.clientIdentityAtConstruction == ObjectIdentifier(replacement))
        #expect(root.presentedViewController === addComputer)
        #expect(root.currentCover == .addComputer && root.coverage.addComputer)
        #expect(coordinator?.isPollingForTesting == false)
        #expect(coordinator?.isWatchingForTesting == false)
        #expect(coordinator?.hasExternalLinksForTesting == false)
        #expect(oldShell?.onVisibilityChanged == nil && oldShell?.onPresenceChatChanged == nil)
        #expect(!app.environment.toasts.isHeld)
        #expect(router.homeCoordinatorForTesting?.observesExternalLinksForTesting == true)
        #expect(router.homeCoordinatorForTesting?.isWatchingForTesting == true)
        try #require(await eventually { polls.cancellationSignals == 1 })
        #expect(await app.client.callCount(for: askList) == 1)
        #expect(await replacement.callCount(for: askList) == 1)
        coordinator = nil
        #expect(await eventually { oldSettings == nil && oldHome == nil && oldCoordinator == nil })
    }

    @Test(arguments: [RootViewController.Cover.bell, .securityNotice])
    func clientSwapRecreatesOpenHomeSheetsWithoutDismissingTheirRequest(_ cover: RootViewController.Cover) async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let approvals = app.environment.deviceApprovalScreen.model
        let opening = DeviceApprovalPushOpening(kind: "enrollment", noticeID: "swap-notice", phase: .verifying)
        switch cover {
        case .bell: root.router.attentionList.isPresented = true
        case .securityNotice: approvals.pushOpening = opening
        default: preconditionFailure("Expected a home-owned sheet")
        }
        try #require(await eventually { root.coverage.bell || root.coverage.securityNotice })
        let originalID = ObjectIdentifier(try #require(root.presentedViewController))
        let replacement = ProjectsFixtureClient()
        app.environment.replaceFixtureClientForTesting(replacement)
        try #require(await eventually {
            guard let presented = root.presentedViewController else { return false }
            return ObjectIdentifier(presented) != originalID && presented.viewIfLoaded?.window === app.window
        })
        let presented = try #require(root.presentedViewController)
        let identity = cover == .bell
            ? (presented as? AttentionSheetController)?.clientIdentityAtConstruction
            : (presented as? DeviceApprovalOpeningSheet)?.clientIdentityAtConstruction
        #expect(identity == ObjectIdentifier(replacement))
        #expect(root.currentCover == cover)
        #expect(root.coverage.isCovered)
        #expect(approvals.pushOpening?.noticeID == (cover == .securityNotice ? opening.noticeID : nil))
        if cover == .bell { #expect(root.router.attentionList.notices === app.environment.notices) }
        root.router.revealHomeForCall()
        try #require(await eventually { root.currentCover == nil && root.presentedViewController == nil })
        #expect(approvals.pushOpening == nil)
        #expect(!root.router.attentionList.isPresented)
    }

    @Test func everyRootRouteKeepsContainerBackSwipeAndExpectedBar() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: nil, answer: PhoneOperationsPictureFixture.answer())
        let history = HistoryFixture.driver([AnswerHistoryComputer("orchard", [
            AnswerHistoryComputer.entry("garden", at: AnswerHistoryComputer.servedAt, title: "Water the garden"),
        ])])
        history.open()
        try #require(await eventually { history.page()?.rows.count == 1 }, "\(String(describing: history.page()))")
        let historyRow = try #require(history.page()?.rows.first)
        history.tell(.openAnswer(row: historyRow.key))
        root.router.useHistoryForTesting(history)
        let routes: [(route: RootRoute, hidesBar: Bool, name: String, labels: [String])] = [
            (.ask(AskRoute(requestID: "ask_a1")), true, "ask", ["Alpha decision one?"]),
            (.elicitation(ElicitationRoute(elicitationID: "eli_a1")), true, "elicitation",
             ["Can't reach the computer", "This approval isn't available"]),
            (.room(RoomRoute(roomID: "room")), false, "room", ["Room"]),
            (.workTranscript(WorkTranscriptRoute(computerKey: nil, harness: "opencode", session: "session", title: "Work")),
             false, "work-transcript", ["This transcript can't be opened"]),
            (.workGraph(WorkGraphRoute(computerKey: nil, workID: "work", title: "Work", tint: .neutral)),
             false, "work-graph", ["This run can't be shown"]),
            (.details(DetailsRoute(
                computerKey: nil, harness: "opencode", session: "session", agentName: "Agent", tint: .neutral)),
             true, "chat-details", ["Details"]),
            (.peerThread(PeerThreadRoute(
                computerKey: nil, agentID: "agent", otherAgentID: "other",
                 agentName: "Agent", otherName: "Other")), true, "peer-thread", ["Agent and Other"]),
            (.computer(.computer(computerKey: "computer")), true, "computer", ["The computer"]),
            (.phoneOperations(.init(visit: visit)), true, "phone-operations", ["What this phone may use on home-mac"]),
            (.phoneOperationModule(.init(visit: visit, moduleID: PhoneOperationsPictureFixture.chatID, title: "Chat Views")),
             true, "phone-operation-module", ["Chat Views"]),
            (.phoneOperationGroup(.init(visit: visit, moduleID: PhoneOperationsPictureFixture.chatID,
                                       groupID: PhoneOperationsPictureFixture.uploadsID, title: "Uploads")),
             true, "phone-operation-group", ["Uploads"]),
            (.settings(.settings), true, "settings", ["Look & Feel"]),
            (.lookAndFeel, true, "look-and-feel", ["Appearance"]),
            (.appPermissions, true, "app-permissions", ["Local network"]),
            (.permissions(.holders), true, "permissions", ["Permissions"]),
            (.permissions(.holder(.modules)), true, "permission-holder", ["Services of CortexKit"]),
            (.permissions(.row(.modules, "not-listed")), true, "permission-row", ["Services of CortexKit"]),
            (.answeredRequest(.init(key: historyRow.key)), true, "answered-request", ["Water the garden"]),
            (.settings(.diagnostics), true, "diagnostics", ["Diagnostics"]),
            (.storage, true, "storage", ["Saved chats"]),
            (.personalization, true, "personalization", ["Your name", "What you know"]),
            (.profileExpertise, true, "profile-expertise", ["What you know"]),
        ]
        let folder = try TestRenders.folder("live-route-smoke")
        for item in routes {
            root.router.open(item.route)
            try #require(await eventually {
                root.router.navigation.viewControllers.count == 2
                    && root.router.navigation.isNavigationBarHidden == item.hidesBar
                    && root.router.navigation.transitionCoordinator == nil
            }, "\(item.route): bar did not settle")
            let navigation = root.router.navigation
            #expect(navigation.interactivePopGestureRecognizer?.delegate === EdgeSwipeBackDelegate.shared)
            #expect(navigation.interactiveContentPopGestureRecognizer?.delegate === EdgeSwipeBackDelegate.shared)
            #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
            #expect(navigation.isNavigationBarHidden == item.hidesBar,
                    "\(item.route): bar hidden=\(navigation.isNavigationBarHidden)")
            let controller = try #require(navigation.topViewController)
            try #require(await eventually {
                controller.viewIfLoaded?.window === window && !controller.view.bounds.isEmpty
            },
                         "\(item.route): pushed controller never mounted")
            let drew = await eventually {
                WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).contains { actual in
                    item.labels.contains { actual.localizedCaseInsensitiveContains($0) }
                }
            }
            #expect(drew, "\(item.route) drew \(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel))")
            let capture = try UIKitComparison.capture(window)
            #expect(!capture.accessibility.isEmpty && !capture.png.isEmpty)
            if let folder {
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: item.name)
                try capture.writeAccessibility(to: folder, named: item.name)
            }
            if item.name == "computer" { #expect(controller is ComputerScreen) }
            if item.name == "permissions" { #expect(controller is PermissionsScreen) }
            if item.name == "storage" { #expect(controller is StoragePage) }
            if item.hidesBar {
                // A page that hides the system bar draws its own Back or Close. Press it where it is
                // drawn: the touch must land on it, and its action must leave the page.
                let controls = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                    .filter { $0.isDescendant(of: controller.view) }
                let back = try #require(controls.first { $0.accessibilityLabel == "Back" }
                    ?? controls.first { $0.accessibilityLabel == "Close" }, "\(item.route): no Back or Close control")
                let center = back.convert(CGPoint(x: back.bounds.midX, y: back.bounds.midY), to: window)
                let hit = try #require(window.hitTest(center, with: nil), "\(item.route): nothing under Back")
                #expect(hit === back || hit.isDescendant(of: back), "\(item.route): \(type(of: hit)) covers Back")
                back.sendActions(for: .touchUpInside)
            } else {
                navigation.popToRootViewController(animated: false)
            }
            try #require(await eventually {
                root.router.navigation.viewControllers.count == 1
                    && root.router.navigation.isNavigationBarHidden
            }, "\(item.route): leaving the page did not return home")
        }
    }

    @Test func tappingPhoneOperationsRowsPushesTheThreeReadOnlyPages() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let router = try #require(app.root?.router)
        let window = try #require(app.window)
        let navigation = router.navigation
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animations) }
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: nil, answer: PhoneOperationsPictureFixture.answer())
        let computer = ComputerScreen(computerKey: "home", model: router.computersList, attention: router.attentionList,
                                      canRemove: { false }, operations: visit, openOperations: { [weak router] in
            router?.open(.phoneOperations($0))
        })
        navigation.pushViewController(computer, animated: false)
        let taps: [(row: String, next: String)] = [
            ("What this phone may use", "What this phone may use on home-mac"),
            ("Chat Views", "Read chats, Read conversations and their messages."),
            ("Uploads, Send and manage files attached to chats.", "Start an upload, Open an upload for a file., On"),
        ]
        for (index, tap) in taps.enumerated() {
            try #require(await eventually {
                window.layoutIfNeeded()
                return (navigation.topViewController?.viewIfLoaded).flatMap { app.control(named: tap.row, in: $0) } != nil
            }, "Missing tappable row: \(tap.row)")
            let top = try #require(navigation.topViewController)
            let button = try #require(app.control(named: tap.row, in: top.view))
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            let hit = try #require(window.hitTest(point, with: nil))
            try #require(hit === button || hit.isDescendant(of: button), "The row must take a tap where it is drawn")
            if index == 0 { #expect(button.accessibilityValue == "8 modules") }
            button.sendActions(for: .touchUpInside)
            try #require(await eventually {
                window.layoutIfNeeded()
                return navigation.transitionCoordinator == nil && navigation.viewControllers.count == index + 3
                    && navigation.topViewController is PhoneOperationsPage
                    && WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == tap.next }
            }, "Row did not open its expected page: \(tap.row)")
        }
        let elements = WindowAccessibilityTree.elements(in: window)
        #expect(elements.contains { $0.accessibilityLabel == "Make a voice message, Not available: needs Voice and Media" })
        let group = try #require(navigation.topViewController)
        let controls = elements.compactMap { $0 as? UIControl }.filter { $0.isDescendant(of: group.view) }
        #expect(controls.map(\.accessibilityLabel) == ["Back"])
    }

    @Test func computerDisclosureOpensThatComputersReadOnlyFoldersWithoutAFonso() async throws {
        let app = RootRouterHarness()
        let account = PretendFolders.account
        let router = RootRouter(environment: app.environment, activity: UserActivityMonitor(), sceneState: .foregroundActive,
            pushReport: app.report, pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(), projectsPollSleep: nil,
            catalogAccountID: { account }, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        router.startHome()
        defer { router.stop(); app.tearDown() }
        let selected = PretendFolders(try PretendFolders.list(workspaces: [PretendFolders.workspace()]), offersApproval: false)
        let other = PretendFolders(try PretendFolders.list(projects: [PretendFolders.project()]))
        let key = PretendFolders.key
        app.environment.pairingLeases.set(accountID: account, computers: [
            .init(publicKey: "other-computer", client: other), .init(publicKey: key, client: selected),
        ])
        try #require(app.environment.pairingLeases.lease(accountID: account, computerKey: key)?.client === selected)
        let folders = FolderDriver(languages: ["en"])
        folders.know([.init(key: key, name: "Orchard", client: selected), .init(key: "other-computer", name: "Dune", client: other)])
        app.environment.useFolderDriverForTesting(folders)
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animations) }
        try await AppearanceProbe.withWindow(in: scene, make: { router.navigation }) { window, _ in
            router.open(.computer(.computer(computerKey: key)))
            let computer = try #require(router.navigation.topViewController as? ComputerScreen)
            window.layoutIfNeeded()
            let entry = try #require(app.control(named: "Folder approvals", in: computer.view))
            let access = try #require(app.control(named: "What this phone may use", in: computer.view))
            #expect(entry.accessibilityValue == "Projects and workspaces")
            #expect(entry.convert(entry.bounds, to: window).maxY < access.convert(access.bounds, to: window).minY)
            let point = entry.convert(CGPoint(x: entry.bounds.midX, y: entry.bounds.midY), to: window)
            let hit = try #require(window.hitTest(point, with: nil))
            try #require(hit === entry || hit.isDescendant(of: entry))
            entry.sendActions(for: .touchUpInside)
            let page = try #require(router.navigation.topViewController as? FolderApprovalsPage)
            try await readTestProgress("The workspace on the selected computer was not displayed") {
                window.layoutIfNeeded()
                let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
                return labels.contains("Workspaces") && labels.contains { $0.contains("/work/fern") }
            }
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(labels.contains { $0.contains("Approve it on") && $0.contains("Orchard") })
            #expect(!labels.contains("Approve…"))
            #expect(!labels.contains("Projects"))
            #expect(await other.reads == 0)
            #expect(await selected.calls == 0)
            let back = try #require(app.control(named: "Back", in: page.view))
            back.sendActions(for: .touchUpInside)
            #expect(router.navigation.topViewController === computer)
        }
    }

    @Test func changingAccountsReplacesTheOpenPermissionsInventory() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        let client = ConnectionsFixtureClient("studio")
        let connections = app.environment.connections
        connections.updateComputers([client.source], accountID: "first")
        let visit = connections.accountVisit
        let body = try PretendPermissions.recorded("permissions-email-scope-v1/served-list-new-reader.json", "reply")
        let input = await PermissionsDesignFixture.recorded(body, now: Date(timeIntervalSince1970: 1_060))
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        root.router.usePermissionsForTesting(input.driver)
        UIView.performWithoutAnimation { root.router.open(.permissions(.holder(.fonso(id: "agent-alf")))) }
        let oldPage = try #require(root.router.navigation.topViewController as? PermissionsScreen)
        func showsSender() -> Bool {
            window.layoutIfNeeded()
            return WindowAccessibilityTree.elements(in: window).contains {
                [$0.accessibilityLabel, $0.accessibilityValue].compactMap { $0 }.contains { $0.contains("Personal@example.test") }
            }
        }
        try #require(await eventually { showsSender() && root.router.navigation.transitionCoordinator == nil })
        // Replace only the account. The same computer and management client
        // remain, so changing accounts must replace the page.
        connections.updateComputers([client.source], accountID: "second")
        try #require(await eventually {
            let current = root.router.navigation.topViewController
            return current is PermissionsScreen && current !== oldPage && !showsSender()
        })
        #expect(connections.accountVisit !== visit)
        let current = try #require(root.router.navigation.topViewController as? PermissionsScreen)
        let driver = try #require(Mirror(reflecting: current).children.first { $0.label == "driver" }?.value as? PermissionDriver)
        #expect(driver !== input.driver)
        #expect(await client.writes.isEmpty)
    }

    @Test func permissionsOpensFromMenuAndShowsWorkersOnTheirFonsosPage() async throws {
        let app = RootRouterHarness()
        let input = try await PermissionsDesignFixture.make()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        let window = try #require(app.window)
        let folder = try TestRenders.folder("permissions-after")
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animations) }
        root.router.permissionsFleet.publish(input.fleet.agents)
        root.router.usePermissionsForTesting(input.driver)
        window.overrideUserInterfaceStyle = .light

        func capture(_ name: String) throws {
            guard let folder else { return }
            window.layoutIfNeeded()
            let image = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(image.png, named: name)
            try image.writeAccessibility(to: folder, named: name)
        }

        func tap(_ title: String) throws {
            window.layoutIfNeeded()
            let button = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == title })
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            try #require(window.hitTest(point, with: nil)?.isDescendant(of: button) == true, "\(title) is not tappable")
            button.sendActions(for: .touchUpInside)
        }

        func printMeasurement(_ sample: ScreenOpenProbe.Measurement, for name: String) {
            print("Permissions \(name) first open: content \(sample.contentShows * 1_000) ms; longest main-thread turn \(sample.longestIteration * 1_000) ms")
        }

        let home = try #require(app.controllers.compactMap { $0 as? HomeViewController }.first)
        home.onMenu?()
        try #require(await eventually { app.controllers.contains { $0 is MenuDrawerViewController } })
        let menu = try #require(app.controllers.compactMap { $0 as? MenuDrawerViewController }.first)
        window.layoutIfNeeded()
        let index = try #require((0..<menu.tableView.numberOfRows(inSection: 0)).map { IndexPath(row: $0, section: 0) }
            .first { (menu.tableView.cellForRow(at: $0)?.contentConfiguration as? UIListContentConfiguration)?.text == "Permissions" })
        let cell = try #require(menu.tableView.cellForRow(at: index))
        let center = cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: window)
        try #require(window.hitTest(center, with: nil)?.isDescendant(of: cell) == true)
        let holders = try await ScreenOpenProbe.measure(in: window, contentLabel: "Ada") {
            menu.tableView(menu.tableView, didSelectRowAt: index)
        }
        printMeasurement(holders, for: "holders")
        #expect(input.driver.page()?.holders.compactMap(\.fonso).count == 38)
        #expect(!WindowAccessibilityTree.contains(label: "Checked just now", in: window))
        try capture("holders")
        let page = try #require(root.router.navigation.topViewController as? PermissionsScreen)
        let end = page.scroll.contentSize.height + page.scroll.adjustedContentInset.bottom - page.scroll.bounds.height
        page.scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        window.layoutIfNeeded()
        #expect(WindowAccessibilityTree.contains(label: "Services of CortexKit", in: window))
        #expect(WindowAccessibilityTree.contains(label: "Yours", in: window))
        try capture("holders-bottom")
        page.scroll.setContentOffset(.zero, animated: false)
        window.overrideUserInterfaceStyle = .dark
        try capture("holders-dark")
        window.overrideUserInterfaceStyle = .light

        var tapError: (any Error)?
        let holder = try await ScreenOpenProbe.measure(in: window, contentLabel: "Full file access") {
            do { try tap("Cedar") } catch { tapError = error }
        }
        if let tapError { throw tapError }
        printMeasurement(holder, for: "holder")
        try capture("holder-cedar")
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try capture("holder-cedar-axxxl")
        window.traitOverrides.preferredContentSizeCategory = .large

        let cedar = try #require(input.driver.holder(.fonso(id: "cedar")))
        let says = PermissionSays(now: input.hands.now)
        #expect(cedar.rows.map { says.whole($0.title).text }.contains("Read files"))
        input.hands.change { $0.lists["studio"] = .noAnswer }
        await input.driver.readForTest()
        let after = try #require(input.driver.holder(.fonso(id: "cedar")))
        #expect(after.rows.map(\.key) == cedar.rows.map(\.key))
        #expect(!after.notes.isEmpty)
        try capture("holder-not-answering")
        let leavingView = root.router.navigation.topViewController?.viewIfLoaded
        try tap("Back")

        func searchField() -> UITextField? {
            WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UITextField }
                .first { $0.placeholder == "Search permissions" }
        }
        try #require(await eventually {
            root.router.navigation.topViewController === page && root.router.navigation.transitionCoordinator == nil
                && leavingView?.window == nil && searchField() != nil
        })
        let search = try #require(searchField())
        let point = search.convert(CGPoint(x: search.bounds.midX, y: search.bounds.midY), to: window)
        try #require(window.hitTest(point, with: nil)?.isDescendant(of: search) == true)
        try #require(search.becomeFirstResponder())
        // The service's name counts, too, and here each permission is of the service "calendar".
        search.insertText("calendar events")
        search.resignFirstResponder()
        #expect(WindowAccessibilityTree.contains(label: "Read calendar events", in: window))
        #expect(WindowAccessibilityTree.contains(label: "Create calendar events", in: window))
        #expect(!WindowAccessibilityTree.contains(label: "Read reminders", in: window))
        try capture("search")
        try tap("Clear search")
        try #require(search.becomeFirstResponder())
        search.insertText("not-a-permission")
        search.resignFirstResponder()
        #expect(WindowAccessibilityTree.contains(label: "No permissions match “not-a-permission”", in: window))
    }

    @Test func backSwipeFinishesFromHostedPageAndRoomAndCancellationRestoresRoomBar() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let router = try #require(app.root?.router)
        let navigation = router.navigation
        let edge = try #require(navigation.interactivePopGestureRecognizer)
        let content = try #require(navigation.interactiveContentPopGestureRecognizer)
        let gestureDelegate = try #require(edge.delegate)
        #expect(content.delegate === gestureDelegate)
        #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        router.open(.settings(.settings))
        try #require(await eventually { navigation.transitionCoordinator == nil
            && navigation.topViewController is SettingsPage })
        #expect(navigation.isNavigationBarHidden)
        #expect(edge.delegate === gestureDelegate && content.delegate === gestureDelegate)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        navigation.popViewController(animated: false)
        try #require(await eventually { navigation.transitionCoordinator == nil && navigation.topViewController === router.home })
        #expect(navigation.isNavigationBarHidden)

        router.open(.room(RoomRoute(roomID: "room")))
        try #require(await eventually {
            navigation.transitionCoordinator == nil && navigation.topViewController is RoomScreenController
                && !navigation.isNavigationBarHidden
        })
        let room = try #require(navigation.topViewController)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        let destination = RootPopDestination()
        let transition = RootPopCancellation(from: room, to: destination)
        let transitioningStack = RootPopNavigation()
        transitioningStack.setViewControllers([UIViewController(), UIViewController()], animated: false)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: transitioningStack))
        transitioningStack.coordinator = transition
        #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: transitioningStack))
        destination.coordinator = transition
        UIView.performWithoutAnimation {
            router.navigationController(navigation, willShow: destination, animated: true)
        }
        #expect(navigation.isNavigationBarHidden)
        let complete = try #require(transition.completion)
        #expect(transition.percentComplete == 0.5)
        complete(transition)
        #expect(navigation.topViewController === room)
        #expect(!navigation.isNavigationBarHidden)

        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        navigation.popToRootViewController(animated: false)
        try #require(await eventually { navigation.transitionCoordinator == nil
            && navigation.topViewController === router.home && navigation.isNavigationBarHidden })
    }

    @Test func onlyBoardNoteOpensInstallANativeZoom() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let router = try #require(app.root?.router)
        let navigation = router.navigation
        for source in [AgentPagePresentation.NeedsYouItem.Source.ask(requestID: "same"), .consent(cardKey: "same")] {
            let note = AgentPagePresentation.NeedsYouItem(source: source, question: "Is this ready?", options: [],
                isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
            let origin = try #require(BoardNoteZoomSource(item: note, visibleView: { nil }))
            router.openBoardNote(origin)
            try #require(await eventually { navigation.transitionCoordinator == nil && navigation.viewControllers.count == 2 })
            #expect(navigation.topViewController?.preferredTransition != nil)
            navigation.popToRootViewController(animated: false)

            router.open(origin.route)
            try #require(await eventually { navigation.transitionCoordinator == nil && navigation.viewControllers.count == 2 })
            #expect(navigation.topViewController?.preferredTransition == nil)
            await router.openOverHome(origin.route)
            #expect(navigation.viewControllers.count == 2)
            #expect(navigation.topViewController?.preferredTransition == nil)
            navigation.popToRootViewController(animated: false)
        }
    }

    @Test func nativeRoomMembersButtonReceivesATapAndPresentsItsOwnNavigation() async throws {
        let model = RoomsViewModel(client: RoomsFixtureClient())
        let room = RoomScreenController(model: model, roomId: "room_fixture_meeting")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let navigation = UINavigationController(rootViewController: room)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try #require(await eventually { room.navigationItem.title == "Release go/no-go" })
        let members = try #require(room.navigationItem.rightBarButtonItem)
        #expect(members.accessibilityLabel == "Members")
        #expect(members.accessibilityIdentifier == "room-members")
        let action = try #require(members.action)
        #expect(members.target === room && room.responds(to: action))
        let frame = try #require(UIKitComparison.accessibility(in: window).first(where: { $0.label == "Members" })?.frame)
        let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
        #expect(hit?.isDescendant(of: navigation.navigationBar) == true)
        #expect(UIApplication.shared.sendAction(action, to: room, from: members, for: nil))
        let sheet = try #require(room.presentedViewController as? RoomMembersSheet)
        #expect(sheet.modalPresentationStyle == .pageSheet)
        #expect(sheet.navigation !== navigation)
        #expect(sheet.navigation.viewControllers.count == 1)
    }

    @Test func revealingHomeForCallPopsAndDismissesAllFourRootSheets() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)

        for cover in [RootViewController.Cover.connectionSettings, .addComputer, .securityNotice, .bell] {
            root.router.open(.settings(.settings))
            try #require(await eventually { root.router.navigation.viewControllers.count == 2 })
            switch cover {
            case .connectionSettings: root.showConnectionSettings()
            case .addComputer: root.showAddComputer()
            case .securityNotice: root.showSecurityNotice()
            case .bell: root.router.attentionList.isPresented = true
            case .removeComputer: Issue.record("Removal is tested with its own question and end"); continue
            }
            try #require(await eventually { root.currentCover == cover && root.presentedViewController != nil })

            root.router.revealHomeForCall()

            try #require(await eventually {
                root.router.navigation.viewControllers.count == 1
                    && root.currentCover == nil && root.presentedViewController == nil
            })
        }
    }
}

@MainActor
private final class RootPopDestination: UIViewController {
    var coordinator: (any UIViewControllerTransitionCoordinator)?
    override var transitionCoordinator: (any UIViewControllerTransitionCoordinator)? { coordinator }
}

@MainActor
private final class RootPopNavigation: UINavigationController {
    var coordinator: (any UIViewControllerTransitionCoordinator)?
    override var transitionCoordinator: (any UIViewControllerTransitionCoordinator)? { coordinator }
}

/// UIKit's gesture recognizers don't expose a way to send touch input from
/// a hosted test. Deliver the coordinator's cancelled completion directly.
@MainActor
private final class RootPopCancellation: NSObject, UIViewControllerTransitionCoordinator {
    weak var from: UIViewController?
    weak var to: UIViewController?
    let containerView = UIView()
    let isAnimated = true
    let presentationStyle: UIModalPresentationStyle = .none
    let initiallyInteractive = true
    let isInterruptible = true
    var isInteractive = false
    let isCancelled = true
    let transitionDuration: TimeInterval = 0.25
    let percentComplete: CGFloat = 0.5
    let completionVelocity: CGFloat = 0
    let completionCurve: UIView.AnimationCurve = .easeInOut
    let targetTransform: CGAffineTransform = .identity
    var completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?
    var interactionChange: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?

    init(from: UIViewController, to: UIViewController) {
        self.from = from
        self.to = to
    }

    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { key == .from ? from : to }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { key == .from ? from?.view : to?.view }

    func animate(alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                 completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
        self.completion = completion
        animation?(self)
        return true
    }

    func animateAlongsideTransition(in view: UIView?, animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                    completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
        animate(alongsideTransition: animation, completion: completion)
    }

    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {
        interactionChange = handler
    }
}

@MainActor
@Suite(.serialized)
struct HostedNavigationTests: AsyncPredicateTestWaits {
    @Test func settingsCanOpenStorageOnItsRootStack() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let root = try #require(app.root)
        root.router.open(.settings(.settings))
        try #require(await eventually { root.router.navigation.viewControllers.count == 2 })
        try #require(await eventually { SettingsNavigationTesting.open != nil })
        SettingsNavigationTesting.open?(.storage)
        try #require(await eventually {
            root.router.navigation.viewControllers.count == 3 && root.router.navigation.topViewController is StoragePage
        })
    }

    @Test func anOfflineComputerOpensTheConnectionLogWithoutStartingACheckOrShare() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        let fixture = try DiagnosticsRoutingFixture(paired: true)
        try app.mount(diagnostics: fixture.factory)
        try await app.waitForHome()
        let root = try #require(app.root)
        let navigation = root.router.navigation
        let window = try #require(app.window)
        root.router.open(.settings(.diagnostics))
        let overview: ConnectionSettingsView = try await shown(in: navigation)
        try #require(await eventually { appControl(named: "Laptop", in: overview.view)?.accessibilityValue == "Not answering" })
        try tapDiagnosticsControl("Laptop", on: overview, in: window)
        let laptop: DiagnosticsComputerPage = try await shown(in: navigation)
        try #require(laptop.key == "laptop")
        try tapDiagnosticsControl("Connection log", on: laptop, in: window)
        let log: DiagnosticsConnectionLogPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Back", on: log, in: window)
        try #require(try await shown(in: navigation) as DiagnosticsComputerPage === laptop)
        #expect(fixture.explicitActions.recorded.isEmpty)
    }

    @Test func settingsDiagnosticsAndBackUseTheRootNavigator() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        let fixture = try DiagnosticsRoutingFixture(paired: true)
        try app.mount(diagnostics: fixture.factory)
        try await app.waitForHome()
        let root = try #require(app.root)
        #expect(fixture.explicitActions.recorded.isEmpty)
        let navigation = root.router.navigation
        let window = try #require(app.window)
        root.router.open(.settings(.settings))
        let settings: SettingsPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Diagnostics", on: settings, in: window)

        let overview: ConnectionSettingsView = try await shown(in: navigation)
        try #require(await eventually { appControl(named: "Studio", in: overview.view)?.accessibilityValue == "Local network" })
        #expect(appControl(named: "Laptop", in: overview.view)?.accessibilityValue == "Not answering")
        #expect(appControl(named: "Verify enrollment (device record)", in: overview.view) == nil)
        #expect(overview.cadence == nil)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
        try tapDiagnosticsControl("Studio", on: overview, in: window)
        let computer: DiagnosticsComputerPage = try await shown(in: navigation)
        #expect(computer.key == "studio")
        try tapDiagnosticsControl("Connection timing", on: computer, in: window)
        let timing: DiagnosticsTimingPage = try await shown(in: navigation)
        #expect(timing.key == computer.key)
        try tapDiagnosticsControl("Back", on: timing, in: window)
        try #require(try await shown(in: navigation) as DiagnosticsComputerPage === computer)
        try tapDiagnosticsControl("Back", on: computer, in: window)
        try #require(try await shown(in: navigation) as ConnectionSettingsView === overview)
        try tapDiagnosticsControl("Account", on: overview, in: window)
        let account: DiagnosticsAccountPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Repair options", on: account, in: window)
        let shortcut: DiagnosticsRepairOptionsPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Back", on: shortcut, in: window)
        try #require(try await shown(in: navigation) as DiagnosticsAccountPage === account)
        #expect(fixture.explicitActions.recorded.isEmpty)
        try tapDiagnosticsControl("Back", on: account, in: window)
        try #require(try await shown(in: navigation) as ConnectionSettingsView === overview)
        try tapDiagnosticsControl("Back", on: overview, in: window)
        try #require(try await shown(in: navigation) as SettingsPage === settings)
        #expect(fixture.explicitActions.recorded.isEmpty)

        try tapDiagnosticsControl("Diagnostics", on: settings, in: window)
        let reopened: ConnectionSettingsView = try await shown(in: navigation)
        try tapDiagnosticsControl("Studio", on: reopened, in: window)
        let checked: DiagnosticsComputerPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Check connection", on: checked, in: window)
        try #require(await eventually {
            fixture.factory.computers.rows.first?.lastAttempt?.outcome == .answered
        })
        #expect(fixture.explicitActions.recorded == ["computer check"])
        try tapDiagnosticsControl("Back", on: checked, in: window)
        try #require(try await shown(in: navigation) as ConnectionSettingsView === reopened)
        try #require(await eventually {
            appControl(named: "Studio", in: reopened.view)?.accessibilityValue?.contains("Last check: Answered") == true
        })
        #expect(appControl(named: "Laptop", in: reopened.view)?.accessibilityValue == "Not answering")
        try tapDiagnosticsControl("Connection log", on: reopened, in: window)
        let log: DiagnosticsConnectionLogPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Back", on: log, in: window)
        try #require(try await shown(in: navigation) as ConnectionSettingsView === reopened)
        let scroll = reopened.scroll
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height
            + scroll.adjustedContentInset.bottom)), animated: false)
        window.layoutIfNeeded()
        let footer = appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:])
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.contains { $0.hasPrefix(footer) && $0.contains("iOS \(UIDevice.current.systemVersion)") })
        try tapDiagnosticsControl("Repair options", on: reopened, in: window)
        let repair: DiagnosticsRepairOptionsPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Sign in again", on: repair, in: window)
        let signIn: DiagnosticsRepairExplanationPage = try await shown(in: navigation)
        #expect(WindowAccessibilityTree.contains(label: "Sign-in is unavailable.", in: window))
        #expect(appControl(named: "Continue to sign in", in: signIn.view) == nil)
        try tapDiagnosticsControl("Back", on: signIn, in: window)
        try #require(try await shown(in: navigation) as DiagnosticsRepairOptionsPage === repair)
        try tapDiagnosticsControl("Allow a different account", on: repair, in: window)
        let differentAccount: DiagnosticsRepairExplanationPage = try await shown(in: navigation)
        #expect(fixture.explicitActions.recorded == ["computer check"])
        try tapDiagnosticsControl("Allow a different account", on: differentAccount, in: window)
        #expect(fixture.explicitActions.recorded == ["computer check", "allow different account"])
    }

    @Test func setupDiagnosticsAndHistoryStayInTheExistingSheet() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        let login = LoginModel(pendingStorage: EnrollFlowHarness.storage())
        let fixture = try DiagnosticsRoutingFixture(paired: false, login: login)
        try app.mount(diagnostics: fixture.factory)
        let root = try #require(app.root)
        let window = try #require(app.window)
        try #require(await eventually { root.pairingModel != nil })
        #expect(fixture.explicitActions.recorded.isEmpty)
        root.showConnectionSettings()
        try #require(await eventually { root.coverage.connectionSettings })
        let sheet = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        let overview: ConnectionSettingsView = try await shown(in: sheet)
        try #require(await eventually { !sheet.isBeingPresented && overview.viewIfLoaded?.window === window })
        #expect(root.router.navigation.viewControllers.isEmpty)
        #expect(sheet.viewControllers == [overview])
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.filter { $0 == "Not paired" }.count == 1)
        let scroll = overview.scroll
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height
            + scroll.adjustedContentInset.bottom)), animated: false)
        window.layoutIfNeeded()
        let footer = try #require(WindowAccessibilityTree.elements(in: window).first {
            $0.accessibilityLabel?.contains("iOS \(UIDevice.current.systemVersion)") == true
        })
        #expect(!footer.accessibilityTraits.contains(.button))
        for _ in 0..<5 { #expect(!footer.accessibilityActivate()) }
        #expect(!WindowAccessibilityTree.contains(label: "Experiments", in: window))
        #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: sheet))
        try tapDiagnosticsControl("Notifications", on: overview, in: window)
        let notifications: DiagnosticsNotificationsPage = try await shown(in: sheet)
        try #require(await eventually { appControl(named: "Recently delivered", in: notifications.view) != nil })
        try tapDiagnosticsControl("Recently delivered", on: notifications, in: window)
        let history: DiagnosticsNotificationHistoryPage = try await shown(in: sheet)
        #expect(EdgeSwipeBackDelegate.allowsSwipe(in: sheet))
        try tapDiagnosticsControl("Back", on: history, in: window)
        try #require(try await shown(in: sheet) as DiagnosticsNotificationsPage === notifications)
        try tapDiagnosticsControl("Back", on: notifications, in: window)
        try #require(try await shown(in: sheet) as ConnectionSettingsView === overview)
        try tapDiagnosticsControl("Repair options", on: overview, in: window)
        let repair: DiagnosticsRepairOptionsPage = try await shown(in: sheet)
        try tapDiagnosticsControl("Sign in again", on: repair, in: window)
        let explanation: DiagnosticsRepairExplanationPage = try await shown(in: sheet)
        #expect(login.reEnrollmentOwner == nil && !login.rotatesPushSealingKeyOnEnrollment)
        try tapDiagnosticsControl("Continue to sign in", on: explanation, in: window)
        let signIn: ReturningSignInController = try await shown(in: sheet)
        #expect(login.reEnrollmentOwner?() == true && login.rotatesPushSealingKeyOnEnrollment)
        #expect(login.step == .methods && !login.isBusy)
        try tapDiagnosticsControl("Sign in with email", on: signIn, in: window)
        let email = try await shownEmail(in: sheet)
        #expect(appControl(named: "Email me a code", in: email.view) != nil)
        #expect(login.step == .email && !login.isBusy)
        try tapDiagnosticsControl("Back", on: email, in: window)
        try #require(try await shown(in: sheet) as ReturningSignInController === signIn)
        try tapDiagnosticsControl("Back", on: signIn, in: window)
        try #require(try await shown(in: sheet) as DiagnosticsRepairExplanationPage === explanation)
        #expect(login.reEnrollmentOwner == nil && !login.rotatesPushSealingKeyOnEnrollment)
        try tapDiagnosticsControl("Back", on: explanation, in: window)
        try #require(try await shown(in: sheet) as DiagnosticsRepairOptionsPage === repair)
        try tapDiagnosticsControl("Back", on: repair, in: window)
        try #require(try await shown(in: sheet) as ConnectionSettingsView === overview)
        try tapDiagnosticsControl("Done", on: overview, in: window)
        try #require(await eventually { root.presentedViewController == nil })
        #expect(root.pairingModel != nil && root.router.navigation.viewControllers.isEmpty)
        #expect(!root.coverage.connectionSettings)
        #expect(fixture.explicitActions.recorded.isEmpty)
    }

    @Test func repairApprovalAndNotificationRetryWaitForConfirmation() async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: false))
        defer { app.tearDown() }
        let login = LoginModel(pendingStorage: EnrollFlowHarness.storage())
        login.setFixtureStep(.accountPreparing)
        let fixture = try DiagnosticsRoutingFixture(paired: false, login: login)
        try app.mount(diagnostics: fixture.factory)
        let root = try #require(app.root)
        let window = try #require(app.window)
        try #require(await eventually { root.pairingModel != nil })
        root.showConnectionSettings()
        try #require(await eventually { root.coverage.connectionSettings })
        let sheet = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        let overview: ConnectionSettingsView = try await shown(in: sheet)
        try tapDiagnosticsControl("Repair options", on: overview, in: window)
        let repair: DiagnosticsRepairOptionsPage = try await shown(in: sheet)
        #expect(appControl(named: "Waiting for approval", in: repair.view) == nil)
        try tapDiagnosticsControl("Your account is changing its settings", on: repair, in: window)
        let progress: DiagnosticsRepairExplanationPage = try await shown(in: sheet)
        #expect(progress.presentedViewController == nil)
        try tapDiagnosticsControl("Show progress", on: progress, in: window)
        try #require(await eventually { progress.presentedViewController is JoiningApprovalScreen })
        progress.dismiss(animated: false)
        try #require(await eventually { progress.presentedViewController == nil })
        try tapDiagnosticsControl("Back", on: progress, in: window)
        try #require(try await shown(in: sheet) as DiagnosticsRepairOptionsPage === repair)
        #expect(fixture.explicitActions.recorded.isEmpty)

        login.setFixtureStep(.done, warning: EnrollmentFailureNotice(PushSealingKeyRotationFailure.missingAPNsToken,
            while: .setUpNotifications))
        try #require(await eventually { appControl(named: "Retry notification setup", in: repair.view) != nil })
        try tapDiagnosticsControl("Retry notification setup", on: repair, in: window)
        let retry: DiagnosticsRepairExplanationPage = try await shown(in: sheet)
        #expect(fixture.explicitActions.recorded.isEmpty)
        #expect(!WindowAccessibilityTree.contains(label: "Notification setup finished.", in: window))
        try tapDiagnosticsControl("Retry notification setup", on: retry, in: window)
        try #require(await eventually { WindowAccessibilityTree.contains(label: "Notification setup finished.", in: window) })
        #expect(fixture.explicitActions.recorded == ["retry notifications"])
    }

    @Test(arguments: [false, true], [false, true])
    func leavingRepairSignInCancelsOnlyBeforeSave(setupDismissal: Bool, afterSave: Bool) async throws {
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: !setupDismissal))
        let operation = HeldDiagnosticsEnrollment()
        defer { operation.releaseAll(); app.tearDown() }
        let (root, window, navigation, explanation, signIn) = try await openRepair(
            app, setup: setupDismissal, login: operation.login, lifetime: operation.lifetime)

        try #require(operation.ownsAttempt?() == true)
        let attempt = operation.start()
        try #require(await eventually { operation.beforeSave.isWaiting })
        if afterSave {
            operation.beforeSave.release()
            try #require(await eventually { operation.afterSave.isWaiting })
            #expect(operation.commits == 1 && operation.finishes == 0)
        }

        if setupDismissal {
            // A setup dismissal must also reach a sign-in page covered by a child.
            navigation.pushViewController(UIViewController(), animated: false)
            #expect(operation.cancellationRequests == 0 && operation.ownsAttempt?() == true)
            navigation.dismiss(animated: false)
            try #require(await eventually { root.presentedViewController == nil })
        } else {
            if afterSave {
                // The completed step covers the choices. Remove both from the stack.
                try #require(await eventually { navigation.topViewController?.navigationItem.title == "Phone added" })
                let removed = navigation.popToViewController(explanation, animated: false)
                #expect(removed?.contains(signIn) == true)
            } else {
                try tapDiagnosticsControl("Back", on: signIn, in: window)
            }
            try #require(try await shown(in: navigation) as DiagnosticsRepairExplanationPage === explanation)
        }
        #expect(operation.cancellationRequests == 1)
        #expect(operation.ownsAttempt?() == false)
        operation.releaseAll()
        await attempt.value
        #expect(operation.wasCancelled == !afterSave)
        #expect(operation.commits == (afterSave ? 1 : 0))
        #expect(operation.finishes == (afterSave ? 1 : 0))
    }

    @Test func cancelledInteractiveRepairBackKeepsTheAttempt() async throws {
        let operation = HeldDiagnosticsEnrollment()
        defer { operation.releaseAll() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let navigation = RootNavigationController()
        let previous = UIViewController()
        let page = InteractiveDiagnosticsRepairSignInPage(login: operation.login, lifetime: operation.lifetime,
            sceneState: .foregroundActive, onBack: {})
        navigation.setViewControllers([previous, page], animated: false)
        let window = UIWindow(windowScene: scene)
        let previousWindow = scene.keyWindow
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKey() }
        try #require(try await shown(in: navigation) as ReturningSignInController === page)
        let attempt = operation.start()
        try #require(await eventually { operation.beforeSave.isWaiting })

        let transition = RootPopCancellation(from: page, to: previous)
        transition.isInteractive = true
        page.interactiveBack = transition
        page.beginAppearanceTransition(false, animated: true)
        let interactionChanged = try #require(transition.interactionChange)
        #expect(operation.cancellationRequests == 0 && operation.ownsAttempt?() == true)
        transition.isInteractive = false
        interactionChanged(transition)
        page.interactiveBack = nil
        page.beginAppearanceTransition(true, animated: true)
        page.endAppearanceTransition()
        #expect(operation.cancellationRequests == 0 && operation.ownsAttempt?() == true)
        operation.releaseAll()
        await attempt.value
        #expect(!operation.wasCancelled && operation.commits == 1 && operation.finishes == 1)
    }

    @Test func returningSignInPushesOnTheRootNavigatorAndBackOnlyPopsToDiagnostics() async throws {
        let rig = try ReturningSignInRig()
        let app = RootRouterHarness(login: rig.login)
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let warmCallsAtHome = await app.warmer.warmCallCount
        let root = try #require(app.root)
        root.router.open(.settings(.diagnostics))
        let navigation = root.router.navigation
        try await rig.waitFor("Diagnostics", in: navigation)
        let diagnostics = try #require(navigation.topViewController as? ConnectionSettingsView)
        let stack = navigation.viewControllers
        try await rig.openChoices(in: navigation)
        #expect(navigation.viewControllers.count == stack.count + 3)
        #expect(navigation.viewControllers[stack.count - 1] === diagnostics)
        #expect(navigation.topViewController is ReturningSignInController)
        try await rig.backFromChoices(in: navigation)
        #expect(navigation.topViewController === diagnostics)
        #expect(navigation.viewControllers == stack)
        #expect(rig.fixture.sent.isEmpty)
        #expect(await app.warmer.warmCallCount == warmCallsAtHome)
    }

    @Test func settingsRowsPushTheirPagesAndRealBackReturnsToTheMenu() async throws {
        let app = RootRouterHarness()
        defer { app.tearDown() }
        try app.mount()
        try await app.waitForHome()
        let router = try #require(app.root?.router)
        let window = try #require(app.window)
        router.open(.settings(.settings))
        try #require(await eventually { router.navigation.transitionCoordinator == nil })
        let menu = try #require(router.navigation.topViewController as? SettingsPage)

        func tap(_ title: String, on page: UIViewController) throws {
            window.layoutIfNeeded()
            page.view.layoutIfNeeded()
            let control = try #require(appControl(named: title, in: page.view))
            let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            #expect(window.hitTest(center, with: nil)?.isDescendant(of: control) == true, "\(title) is not tappable")
            control.sendActions(for: .touchUpInside)
        }

        let pages: [(String, UIViewController.Type)] = [
            // The other rows wait for the first computer, and this app has none.
            ("Look & Feel", LookAndFeelPage.self), ("App Permissions", AppPermissionsPage.self), ("Storage", StoragePage.self),
        ]
        for (row, pageType) in pages {
            try tap(row, on: menu)
            try #require(await eventually {
                router.navigation.viewControllers.count == 3 && router.navigation.transitionCoordinator == nil
            })
            let page = try #require(router.navigation.topViewController)
            #expect(type(of: page) == pageType)
            try tap("Back", on: page)
            let isBack = await eventually {
                router.navigation.topViewController === menu && router.navigation.transitionCoordinator == nil
            }
            try #require(isBack, """
                Back on \(row): top \(type(of: router.navigation.topViewController ?? menu)), \
                \(router.navigation.viewControllers.count) pages, moving \(router.navigation.transitionCoordinator != nil), \
                page in a window \(page.viewIfLoaded?.window != nil)
                """)
        }
    }

    @Test func presentedPageTopBarPopsInsideSheetNotRoot() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let rootNavigation = RootNavigationController()
        let presenter = UIViewController()
        rootNavigation.setViewControllers([UIViewController(), presenter], animated: false)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.rootViewController = rootNavigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try #require(await eventually { presenter.viewIfLoaded?.window === window })
        let sheet = RootNavigationController(rootViewController: UIViewController())
        sheet.modalPresentationStyle = .pageSheet
        sheet.setNavigationBarHidden(true, animated: false)
        presenter.present(sheet, animated: false)
        try #require(await eventually { sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented })
        let page = UIViewController()
        page.view.backgroundColor = PaperPalette.paper
        let bar = PaperPageTopBar(title: "Sheet page", onBack: { [weak sheet] in sheet?.popViewController(animated: false) })
        page.view.addSubview(bar)
        sheet.pushViewController(page, animated: false)
        try #require(await eventually { page.view.window === window })
        window.layoutIfNeeded()
        bar.frame = CGRect(x: 0, y: page.view.safeAreaInsets.top, width: page.view.bounds.width, height: 58)
        bar.layoutIfNeeded()
        let back = try #require(appControl(named: "Back", in: bar))
        let point = back.convert(CGPoint(x: back.bounds.midX, y: back.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        try #require(hit === back || hit?.isDescendant(of: back) == true)
        back.sendActions(for: .touchUpInside)
        try #require(await eventually { sheet.viewControllers.count == 1 })
        #expect(rootNavigation.viewControllers.count == 2)
        #expect(presenter.presentedViewController === sheet)
    }

    @Test func backChoosesNavigatorWhenSetAndDismissOtherwise() {
        var navigatorCloses = 0
        var dismissals = 0
        let navigator = ScreenNavigator(open: { _ in }, close: { navigatorCloses += 1 })
        ScreenNavigator.performClose(navigator) { dismissals += 1 }
        #expect(navigatorCloses == 1 && dismissals == 0)
        ScreenNavigator.performClose(nil) { dismissals += 1 }
        #expect(navigatorCloses == 1 && dismissals == 1)
    }

    private func shownEmail(in navigation: UINavigationController) async throws -> PhoneSignInPage {
        try #require(await eventually { navigation.topViewController?.navigationItem.title == "Sign in with email" })
        return try await shown(in: navigation)
    }

    private func shown<Page: MenuScrollPage>(in navigation: UINavigationController) async throws -> Page {
        try #require(await eventually {
            navigation.topViewController is Page && navigation.transitionCoordinator == nil
                && navigation.topViewController?.viewIfLoaded?.window != nil
        })
        return try #require(navigation.topViewController as? Page)
    }

    private func tapDiagnosticsControl(_ label: String, on page: MenuScrollPage, in window: UIWindow) throws {
        window.layoutIfNeeded()
        func hittableControl() -> UIControl? {
            guard let control = appControl(named: label, in: page.view) else { return nil }
            let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            return window.hitTest(center, with: nil)?.isDescendant(of: control) == true ? control : nil
        }
        if let control = hittableControl() {
            control.sendActions(for: .touchUpInside)
            return
        }
        let scroll = page.scroll
        let last = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let offsets = Array(stride(from: CGFloat.zero, to: last, by: max(1, scroll.bounds.height / 2))) + [last]
        for offset in offsets {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            window.layoutIfNeeded()
            if let control = hittableControl() {
                control.sendActions(for: .touchUpInside)
                return
            }
        }
        Issue.record("Could not tap \(label) on \(String(describing: type(of: page)))")
        throw CancellationError()
    }

    private func activate(named label: String, in window: UIWindow) -> Bool {
        window.layoutIfNeeded()
        let element = WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == label }
        return element?.accessibilityActivate() ?? false
    }

    private func appControl(named label: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label { return control }
        for child in view.subviews {
            if let found = appControl(named: label, in: child) { return found }
        }
        return nil
    }
}

@MainActor
private final class HeldDiagnosticsEnrollment {
    @MainActor
    final class Hold {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false
        var isWaiting: Bool { continuation != nil }

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    let login = LoginModel(pendingStorage: EnrollFlowHarness.storage())
    let beforeSave = Hold()
    let afterSave = Hold()
    private(set) var commits = 0
    private(set) var finishes = 0
    private(set) var cancellationRequests = 0
    private(set) var wasCancelled = false
    private(set) var ownsAttempt: (() -> Bool)?
    private var task: Task<Void, Never>?

    var lifetime: DiagnosticsRepairSignInLifetime {
        .init { [weak self] ownsAttempt in
            self?.login.setFixtureStep(.methods)
            self?.ownsAttempt = ownsAttempt
            return { [weak self] in
                guard let self else { return }
                cancellationRequests += 1
                if login.cancelSignIn() { task?.cancel() }
            }
        }
    }

    func start() -> Task<Void, Never> {
        let attempt = Task {
            defer { wasCancelled = Task.isCancelled }
            await beforeSave.wait()
            guard !Task.isCancelled, ownsAttempt?() == true else { return }
            commits += 1
            // The real model's completed state gives its cancellation API the
            // same answer as a credential that is already being handed over.
            login.setFixtureStep(.done)
            await afterSave.wait()
            guard !Task.isCancelled else { return }
            finishes += 1
        }
        task = attempt
        return attempt
    }

    func releaseAll() {
        beforeSave.release()
        afterSave.release()
    }
}

@MainActor
private final class InteractiveDiagnosticsRepairSignInPage: ReturningSignInController {
    var interactiveBack: RootPopCancellation?
    override var isMovingFromParent: Bool { interactiveBack != nil || super.isMovingFromParent }
    override var transitionCoordinator: (any UIViewControllerTransitionCoordinator)? { interactiveBack ?? super.transitionCoordinator }
}

extension HostedNavigationTests {
    private func openRepair(_ app: RootRouterHarness, setup: Bool, login: LoginModel,
                            lifetime: DiagnosticsRepairSignInLifetime? = nil) async throws
    -> (RootViewController, UIWindow, UINavigationController, DiagnosticsRepairExplanationPage, ReturningSignInController) {
        let pages = try DiagnosticsRoutingFixture(paired: !setup, login: login, signInLifetime: lifetime)
        try app.mount(diagnostics: pages.factory)
        let root = try #require(app.root)
        let window = try #require(app.window)
        let navigation: UINavigationController
        if setup {
            try #require(await eventually { root.pairingModel != nil })
            root.showConnectionSettings()
            try #require(await eventually { root.coverage.connectionSettings })
            navigation = try #require(root.presentedViewController as? ConnectionSettingsContainer)
        } else {
            try await app.waitForHome()
            navigation = root.router.navigation
            root.router.open(.settings(.settings))
            let settings: SettingsPage = try await shown(in: navigation)
            try tapDiagnosticsControl("Diagnostics", on: settings, in: window)
        }
        let overview: ConnectionSettingsView = try await shown(in: navigation)
        try tapDiagnosticsControl("Repair options", on: overview, in: window)
        let options: DiagnosticsRepairOptionsPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Sign in again", on: options, in: window)
        let explanation: DiagnosticsRepairExplanationPage = try await shown(in: navigation)
        try tapDiagnosticsControl("Continue to sign in", on: explanation, in: window)
        let page: ReturningSignInController = try await shown(in: navigation)
        return (root, window, navigation, explanation, page)
    }

    @Test func repairOwnsTheMethodChooserThroughEmailRecovery() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login(availability: .all)
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: true))
        defer { app.tearDown() }
        let (_, window, navigation, explanation, page) = try await openRepair(app, setup: false, login: login)
        try #require(login.step == .methods)
        try #require(login.reEnrollmentOwner?() == true && login.rotatesPushSealingKeyOnEnrollment)
        let failure = fixture.pending.replying(with: Data(#"{"error":"enrollment_refused"}"#.utf8), status: 409)
        fixture.script([.emailStart, .emailVerify(jwt: fixture.jwt), fixture.challenge, failure])
        login.chooseEmail()
        login.editEmail("repair@example.test")
        await login.sendCode()
        try #require(login.step == .code(email: "repair@example.test"))
        login.code = "12345678"
        await login.verifyCode()
        #expect(login.step == .email && login.email == "repair@example.test" && login.code.isEmpty)
        #expect(login.canEditEmail && login.reEnrollmentOwner?() == true)
        #expect(fixture.events == [.addSlot])
        #expect(fixture.sent.count == 4 && EnrollFlowStub.unscripted(fixture.host).isEmpty)
        let email = try await shownEmail(in: navigation)
        try tapDiagnosticsControl("Back", on: email, in: window)
        try #require(try await shown(in: navigation) as ReturningSignInController === page)
        try tapDiagnosticsControl("Back", on: page, in: window)
        try #require(try await shown(in: navigation) as DiagnosticsRepairExplanationPage === explanation)
        #expect(login.reEnrollmentOwner == nil && !login.rotatesPushSealingKeyOnEnrollment)
    }

    @Test(arguments: [false, true], [false, true])
    func dismissingRepairWhileEnrollmentIsInFlight(setup: Bool, afterSave: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        let app = RootRouterHarness(store: InMemoryPairingStateStore(paired: !setup))
        defer { app.tearDown() }
        let (root, _, navigation, explanation, page) = try await openRepair(app, setup: setup, login: login)
        try #require(login.reEnrollmentOwner?() == true && login.rotatesPushSealingKeyOnEnrollment)

        let direct = try fixture.direct()
        fixture.script([.emailStart, .emailVerify(jwt: fixture.jwt), fixture.challenge, direct] + (afterSave ? [.route()] : []))
        login.chooseEmail()
        login.editEmail("repair@example.test")
        await login.sendCode()
        try #require(login.step == .code(email: login.email))
        login.code = "12345678"
        let hold = HandoverPause()
        if afterSave {
            login.onCredentialChanged = { fixture.store.note(.credentialChanged); await hold.hold() }
        } else {
            EnrollFlowStub.holdNextReply(fixture.host, path: direct.path)
        }
        // Keep a handle to the verifier so even a late reply must finish before
        // we inspect the writes. Only the real page can end this sign-in.
        let attempt = Task { await login.verifyCode() }
        defer { hold.resume(); EnrollFlowStub.releaseReply(fixture.host) }
        try #require(await eventually { afterSave ? hold.reached : EnrollFlowStub.hasHeldReply(fixture.host) })
        #expect(fixture.events == (afterSave ? [.addSlot, .persistCredential, .credentialChanged] : [.addSlot]))
        #expect(login.step == .enrolling)
        if setup {
            navigation.pushViewController(UIViewController(), animated: false)
            try #require(login.reEnrollmentOwner?() == true)
            navigation.dismiss(animated: false)
            try #require(await eventually { root.presentedViewController == nil })
        } else {
            let removed = navigation.popToViewController(explanation, animated: false)
            #expect(removed?.contains(page) == true)
            try #require(try await shown(in: navigation) as DiagnosticsRepairExplanationPage === explanation)
        }
        #expect(login.reEnrollmentOwner == nil && !login.rotatesPushSealingKeyOnEnrollment)
        hold.resume()
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        if afterSave {
            try fixture.expectRotation(login, prefix: [.addSlot, .persistCredential])
        } else {
            #expect(fixture.events == [.addSlot])
            #expect(fixture.routes.isEmpty)
            #expect(login.step == .methods)
        }
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
        #expect(EnrollFlowStub.remaining(fixture.host) == 0)
    }

    @Test func cancelledRepairSwipeLetsTheOriginalEnrollmentFinish() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = UIViewController()
        let page = InteractiveDiagnosticsRepairSignInPage(login: login, sceneState: .foregroundActive, onBack: {})
        let navigation = RootNavigationController()
        navigation.setViewControllers([previous, page], animated: false)
        let window = UIWindow(windowScene: scene)
        let previousWindow = scene.keyWindow
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKey() }
        try #require(try await shown(in: navigation) as ReturningSignInController === page)
        try #require(login.reEnrollmentOwner?() == true)
        let direct = try fixture.direct()
        fixture.script([fixture.challenge, direct, .route()])
        EnrollFlowStub.holdNextReply(fixture.host, path: direct.path)
        var finished = false
        let attempt = Task {
            await fixture.enroll(login)
            finished = true
        }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try #require(await eventually { finished || EnrollFlowStub.hasHeldReply(fixture.host) })
        try #require(EnrollFlowStub.hasHeldReply(fixture.host),
                     "Step: \(login.step), requests: \(fixture.sent.map(\.path)), events: \(fixture.events), owner: \(login.reEnrollmentOwner?() == true)")
        #expect(!finished)
        let transition = RootPopCancellation(from: page, to: previous)
        transition.isInteractive = true
        page.interactiveBack = transition
        page.beginAppearanceTransition(false, animated: true)
        let interactionChanged = try #require(transition.interactionChange)
        #expect(login.reEnrollmentOwner?() == true)
        transition.isInteractive = false
        interactionChanged(transition)
        page.interactiveBack = nil
        page.beginAppearanceTransition(true, animated: true)
        page.endAppearanceTransition()
        #expect(login.reEnrollmentOwner?() == true && login.rotatesPushSealingKeyOnEnrollment)
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        try fixture.expectRotation(login, prefix: [.addSlot, .persistCredential])
        #expect(fixture.sent.filter { $0.path == direct.path }.count == 1)
    }
}

struct HostedNavigationSourceTests {
    private func source(_ path: String) throws -> String {
        try String(contentsOf: TestFolders.repository
            .appendingPathComponent(path), encoding: .utf8)
    }

    @Test func hostedPushedScreensDoNotRegisterTheirOwnNavigation() throws {
        let files = [
            "Alfonso/Settings/SettingsPage.swift",
            "Alfonso/Fed/ConnectionSettingsView.swift",
            "Alfonso/Asks/AskRecordScreen.swift",
            "Alfonso/Asks/AskDetailView.swift",
            "Alfonso/Elicitations/ElicitationScreen.swift",
            "Alfonso/Approvals/ApprovalPageView.swift",
            "Alfonso/Computers/ComputerScreen.swift",
            "Alfonso/Permissions/PermissionsScreen.swift",
            "Alfonso/SessionDiagnostics/DetailsScreen.swift",
            "Alfonso/Chat/PeerThreadPage.swift",
            "Alfonso/Home/WorkTranscriptViewController.swift",
            "Alfonso/Projects/ConversationScreenController.swift",
            "Alfonso/WorkGraph/WorkGraphViewController.swift",
        ]
        for path in files {
            let source = try source(path)
            #expect(!source.contains("NavigationLink("), "unexpected link in \(path)")
            #expect(!source.contains(".navigationDestination("), "unexpected destination in \(path)")
        }
        #expect("NavigationLink(value: route)".contains("NavigationLink("))
        #expect(".navigationDestination(for: Route.self)".contains(".navigationDestination("))
    }

    @Test func nativePresentationsKeepTheirOwnNavigation() throws {
        for path in ["Alfonso/Approvals/ApprovalPageView.swift", "Alfonso/Approvals/ApprovalPageView+Vault.swift"] {
            let text = try source(path)
            #expect(!text.contains("UIHostingController") && !text.contains("ScreenNavigator"))
        }
        let approval = try source("Alfonso/Elicitations/ElicitationScreen.swift")
        #expect(approval.contains("let sheet = ApprovalRowsSheet(") && approval.contains("present(sheet, animated: true)"))
        let secrets = try source("Alfonso/Secrets/SecretsScreen.swift")
        #expect(secrets.contains("UINavigationController(rootViewController: page)"))
        #expect(!secrets.contains("ScreenNavigator"))
        let router = try source("Alfonso/Navigation/RootRouter.swift")
        #expect(router.contains("verifiedComputerID: route.verifiedComputerID"))
        for path in ["Alfonso/Computers/ComputerScreen.swift", "Alfonso/Secrets/SecretsScreen.swift"] {
            let native = try source(path)
            #expect(native.contains("PaperConfirmationController(prompt, regularForm: Self.confirmationForm)"))
            #expect(!native.contains("UIHostingController"))
        }
    }

    @Test func askPresentationsDoNotInheritTheNavigator() throws {
        let attachment = try source("Alfonso/Asks/AttachmentPager.swift")
        let review = try source("Alfonso/Reviews/ReviewReaderSurface.swift")
        #expect(attachment.contains("show(ReviewReaderSurface(model: review, source: true))"))
        #expect(attachment.contains("show(ReviewReaderSurface(model: review, source: false))"))
        #expect(!review.contains("ScreenNavigator") && !review.contains("UIHostingController"))
        let ask = try source("Alfonso/Asks/AskDetailView.swift")
        #expect(ask.contains("let controller = AskAttachmentReaderController("))
        #expect(ask.contains("present(controller, animated: true)"))
        let photos = try source("Alfonso/Asks/AskPhotoComposer.swift")
        #expect(photos.contains("presenter.present(grid, animated: true)"))
        #expect(photos.contains("presenter.present(picker, animated: true)"))
        #expect(!photos.contains("ScreenNavigator"))
    }

    @Test func settingsUsesOnlyNavigatorRoutes() throws {
        let settings = try source("Alfonso/Settings/SettingsPage.swift")
        #expect(!settings.contains("NavigationLink("))
        #expect(settings.contains("navigator?.open(route)"))
        #expect(settings.contains("route: .lookAndFeel"))
        #expect(settings.contains("route: .appPermissions"))
        #expect(settings.contains("route: .storage"))
        #expect(settings.contains("navigator?.open(.personalization)"))
        #expect(settings.contains("route: .settings(.diagnostics)"))
        let router = try source("Alfonso/Navigation/RootRouter.swift")
        #expect(router.contains("diagnosticsPages.makeOverview("))
        #expect(router.contains("diagnosticsPages.makePage(for: route"))
        #expect(!router.contains("UIHostingController"))
    }
}
