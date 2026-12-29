import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ChatLevelProfileTests: AsyncPredicateTestWaits {
    @Test func aWorkerGearPickIsSharedByTheNextTranscriptAndSurvivesRelaunch() throws {
        let computer = PairedComputer(peerPublicKeyHex: String(repeating: "14", count: 32), name: "Worker fixture")
        let transport = try FedManagementClient(computer: computer, account: FedSettings(), dialOverride: {
            throw URLError(.notConnectedToInternet)
        })
        let environment = makeEnvironment(client: transport, computers: [.init(computer: computer, client: transport)])
        let profile = UserProfileStore(computers: { [] })
        let suite = "WorkerChatLevels.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let table = try #require(ChatLevelsTable.load())
        let stores = ChatLevelWiring.Stores(table: table, defaults: defaults)
        let root = makeRoot(environment: environment, profile: profile, workTranscriptLevelStores: stores)
        defer { root.stop() }

        func openWorker(in root: RootRouter) throws -> ConversationScreenController {
            let navigation = UINavigationController(rootViewController: UIViewController())
            root.open(.workTranscript(.init(computerKey: computer.id, harness: "broca",
                session: "worker-\(UUID().uuidString)", title: "Worker")), in: navigation)
            return try #require(navigation.topViewController as? ConversationScreenController)
        }

        let first = try openWorker(in: root)
        first.loadViewIfNeeded()
        let gear = try #require(first.navigationItem.rightBarButtonItem)
        try #require(gear.isEnabled && (gear.customView as? UIButton)?.isEnabled == true)
        let wiring = first.chat.levelWiring
        #expect(wiring.level == "conversation")
        wiring.resolveAgentID("workerTranscripts")
        #expect(wiring.agentID == nil)
        let sheet = try #require(wiring.makeSheet(agentName: "Worker"))
        let stop = try #require(chatLevelControls(in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.level.everything" })
        stop.sendActions(for: .touchUpInside)
        #expect(wiring.level == "everything")
        let next = try openWorker(in: root)
        #expect(next.chat.levelWiring.level == "everything" && next.chat.levelWiring.agentID == nil)
        let head = ChatLevelWiring(agentID: "workerTranscripts", profile: profile, stores: stores)
        #expect(head.level == "conversation")

        let relaunched = makeRoot(environment: environment, profile: profile,
            workTranscriptLevelStores: .init(table: table, defaults: defaults))
        defer { relaunched.stop() }
        let reopened = try openWorker(in: relaunched)
        #expect(reopened.chat.levelWiring.level == "everything" && reopened.chat.levelWiring.agentID == nil)
    }

    @Test func homeAndPushedWorkFollowTheProfileEditedInPersonalization() async throws {
        let computer = PairedComputer(peerPublicKeyHex: String(repeating: "14", count: 32), name: "Profile fixture")
        let transport = try FedManagementClient(computer: computer, account: FedSettings(), dialOverride: {
            throw URLError(.notConnectedToInternet)
        })
        let client = ProfileComputer(read: profileBytes(2), operations: [.userGet, .userSet], write: .answer(profileBytes(3)))
        let profile = UserProfileStore(computers: { [.init(id: computer.id, client: client)] }, permitsWrites: true)
        let environment = makeEnvironment(client: transport, computers: [.init(computer: computer, client: transport)])
        let root = makeRoot(environment: environment, profile: profile)
        root.startHome()
        defer { root.stop() }
        // Starting Home, without opening Settings or Personalization, reads the paired profile.
        try #require(await eventually { profile.canEdit && profile.profile?.user.computerSavviness == 2 })
        #expect(await client.reads == [nil])

        let home = try #require(root.homeCoordinatorForTesting)
        let agent = "empty-chat-\(UUID().uuidString)"
        _ = home.chatController(for: agent)
        let empty = try #require(home.chatLevelWiring(for: agent))
        let pushed = UINavigationController(rootViewController: UIViewController())
        root.open(.workTranscript(.init(computerKey: computer.id, harness: "broca",
            session: "work-without-a-directory-entry-\(UUID().uuidString)", title: "Worker")), in: pushed)
        let work = try #require((pushed.topViewController as? ConversationScreenController)?.chat.levelWiring)
        #expect(!empty.gearEnabled && work.gearEnabled && work.agentID == nil)
        #expect(empty.level == "activity" && work.level == "activity")

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        root.open(.personalization, in: navigation)
        let page = try #require(navigation.topViewController as? PersonalizationPage)
        let technical = try #require(chatLevelControls(in: page.view).first { $0.accessibilityLabel == "How technical you are" })
        technical.sendActions(for: .touchUpInside)
        try #require(await eventually {
            page.presentedViewController is ProfileEditSheet && page.presentedViewController?.transitionCoordinator == nil
        })
        let sheet = try #require(page.presentedViewController)
        let controls = chatLevelControls(in: sheet.view)
        let hacker = try #require(controls.first { $0.accessibilityLabel == "Hacker" })
        hacker.sendActions(for: .touchUpInside)
        #expect(hacker.isSelected)
        let save = try #require(controls.compactMap { $0 as? UIButton }.first { $0.currentTitle == "Save" })
        save.sendActions(for: .touchUpInside)
        try #require(await eventually { empty.level == "everything" && work.level == "everything" })
        #expect(await client.writes.map(\.field) == ["computer_savviness"])
        #expect(!empty.gearEnabled && work.gearEnabled)

        await client.setRead(profileBytes(1))
        root.setSceneState(.foregroundActive)
        try #require(await eventually { empty.level == "conversation" && work.level == "conversation" })
        #expect(await client.reads == [nil, "u1:level-3"])
        try #require(await eventually { page.presentedViewController == nil })
    }

    @Test func pairingStartsAReadAndReachabilityRetriesTheOfflineProfile() async throws {
        let computer = PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "Profile recovery")
        let client = ProfileComputer(read: nil, operations: [.userGet])
        let profile = UserProfileStore(computers: { [.init(id: computer.id, client: client)] })
        let environment = makeEnvironment(client: FixtureManagementClient(), computers: [])
        let root = makeRoot(environment: environment, profile: profile)
        root.startHome()
        defer { root.stop() }
        #expect(!profile.refreshing && !profile.hasRead)
        #expect(await client.reads.isEmpty)

        try await withPairingPreferences {
            PairedComputerList.save([computer])
            await environment.applyConnectionSettings(account: FedSettings())
        }
        root.replaceHome()
        try #require(await eventually { profile.offline && !profile.refreshing })
        #expect(profile.profile == nil)
        #expect(await client.reads == [nil])

        let transport = try #require(environment.computerClients.first?.client as? FedManagementClient)
        try #require(await WatchTestSupport.eventually { await transport.reachabilityObserverCountForTesting > 0 })
        await client.setRead(profileBytes(3))
        let session = try await SealedDispatchPeer().session()
        defer { Task { await transport.disconnect() } }
        try #require(await transport.installClientForTesting(session))
        try #require(await eventually { profile.profile?.user.computerSavviness == 3 })
        #expect(!profile.offline)
        #expect(await client.reads == [nil, nil])
    }

    private func makeEnvironment(client: any ManagementClient, computers: [AppEnvironment.ComputerClient]) -> AppEnvironment {
        AppEnvironment(managementClient: client, transportDescription: "Profile fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true),
            computerClients: computers)
    }

    private func makeRoot(environment: AppEnvironment, profile: UserProfileStore,
                          workTranscriptLevelStores: ChatLevelWiring.Stores = .shared) -> RootRouter {
        RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, profile: profile, workTranscriptLevelStores: workTranscriptLevelStores,
            onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
    }
}
