import Foundation
import Observation
import SwiftUI
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// Manually advances poll deadlines; assertions count reads and sleeps, not time.
@MainActor final class PollSleeper {
    private(set) var durations: [Duration] = []
    private var waits: [CheckedContinuation<Void, Never>] = []
    private(set) var cancellations = 0
    private(set) var cancellationSignals = 0

    func sleep(_ duration: Duration) async {
        durations.append(duration)
        await withTaskCancellationHandler {
            await withCheckedContinuation { waits.append($0) }
        } onCancel: {
            Task { @MainActor in self.cancellationSignals += 1 }
        }
        if Task.isCancelled { cancellations += 1 }
    }

    func release() {
        let pending = waits
        waits.removeAll()
        for wait in pending { wait.resume() }
    }
}

private actor PollClient: ManagementClient {
    let projects = ProjectsFixtureClient()
    private let rooms = RoomsFixtureClient()
    private var addedRooms: [RoomsListRow] = []
    private var calls: [String: Int] = [:]
    private var held: Set<String> = []
    private var waits: [String: [UUID: CheckedContinuation<Void, Error>]] = [:]
    private let cancelsHeldCalls: Bool
    private let servesNotices: Bool
    private let hasConsent: Bool
    private var cancellations: [String: Int] = [:]

    init(cancelsHeldCalls: Bool = false, servesNotices: Bool = false, hasConsent: Bool = true) {
        self.cancelsHeldCalls = cancelsHeldCalls
        self.servesNotices = servesNotices
        self.hasConsent = hasConsent
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.noticeList.rawValue || servesNotices
    }

    func count(_ op: FedOperation) -> Int { calls[op.rawValue, default: 0] }
    /// Every operation that was answered, by name.
    func answered() -> Set<String> { Set(calls.keys) }
    func cancellationCount(_ op: FedOperation) -> Int { cancellations[op.rawValue, default: 0] }

    func hold(_ op: FedOperation) { held.insert(op.rawValue) }

    func addRoom(id: String) {
        addedRooms.append(RoomsListRow(room: RoomInfo(roomId: id, title: "Added room", state: "active")))
    }

    func release(_ op: FedOperation) {
        held.remove(op.rawValue)
        let pending = waits.removeValue(forKey: op.rawValue) ?? [:]
        for wait in pending.values { wait.resume() }
    }

    private func cancelWait(method: String, id: UUID) {
        waits[method]?.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func waitForRelease(method: String) async throws {
        let id = UUID()
        let cancelsHeldCalls = cancelsHeldCalls
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if cancelsHeldCalls && Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waits[method, default: [:]][id] = continuation
                    }
                }
                if cancelsHeldCalls { try Task.checkCancellation() }
            } onCancel: {
                if cancelsHeldCalls {
                    Task { await self.cancelWait(method: method, id: id) }
                }
            }
        } catch {
            if error is CancellationError { cancellations[method, default: 0] += 1 }
            throw error
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        // Capture the server's reply before holding its delivery. A fixture
        // change during the hold must not rewrite a read that already started.
        let data = try await response(method: method, params: params)
        calls[method, default: 0] += 1
        if held.contains(method) {
            try await waitForRelease(method: method)
        }
        return data
    }

    private func response(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half([], method: method)
        case FedOperation.consentListPending.rawValue:
            return ConsentFixture.list([ConsentFixture.record()])
        case FedOperation.consentGet.rawValue:
            guard hasConsent else {
                calls[method, default: 0] += 1
                throw ManagementCallError(message: "No such card", code: "elicitation_not_found")
            }
            return ConsentFixture.data(ConsentFixture.record())
        case FedOperation.noticeList.rawValue:
            return Data("{\"notices\":[]}".utf8)
        case FedOperation.roomsListForUser.rawValue:
            let data = try await rooms.call(method: method, params: params)
            let list = try JSONDecoder().decode(RoomsListResult.self, from: data)
            return try JSONEncoder().encode(["rooms": list.rooms + addedRooms])
        default:
            return try await projects.call(method: method, params: params)
        }
    }
}

@MainActor @Observable private final class PollScreenState {
    var visible = true
    var phase = ScenePhase.active
}

@MainActor private struct RoomsPollHost: View {
    let state: PollScreenState
    let model: RoomsViewModel
    var body: some View {
        TabView(selection: Binding(get: { state.visible }, set: { state.visible = $0 })) {
            Tab("Rooms", systemImage: "person.3", value: true) {
                NativeRoomsPollPage(model: model, visible: state.visible)
            }
            Tab("Other", systemImage: "folder", value: false) { Text("Other tab") }
        }
        .environment(\.scenePhase, state.phase)
    }
}

@MainActor private struct NativeRoomsPollPage: UIViewControllerRepresentable {
    let model: RoomsViewModel
    let visible: Bool
    func makeUIViewController(context: Context) -> RoomsListController {
        RoomsListController(model: model, isTabVisible: visible)
    }
    func updateUIViewController(_ controller: RoomsListController, context: Context) {
        controller.setTabVisible(visible)
    }
}

@MainActor private final class RoomsPollHomePages: HomePageProviding {
    func boardController(for _: String) -> UIViewController { UIViewController() }
    func chatController(for _: String) -> UIViewController { UIViewController() }
}

@MainActor private struct ScenePollHost<Content: View>: View {
    let state: PollScreenState
    let content: Content
    var body: some View { content.environment(\.scenePhase, state.phase) }
}

@Suite(.serialized) @MainActor struct PollLifetimeTests {
    private func environment(_ client: any ManagementClient) -> AppEnvironment {
        AppEnvironment(
            managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
    }

    private func mount(_ content: some View) throws -> UIWindow {
        try mount(UIHostingController(rootView: content))
    }

    private func mount(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return window
    }

    private func makeHome(_ client: PollClient, sleeper: PollSleeper,
                          activity: UserActivityMonitor = UserActivityMonitor()) -> HomeShellLiveController {
        HomeShellLiveController(environment: environment(client), activity: activity, sceneState: .foregroundActive,
            sleep: { await sleeper.sleep($0) }, push: { _ in }, pushConsent: { _ in }, openBoardNote: { _ in },
            pushRoom: { _ in }, pushTranscript: { _ in }, pushGraph: { _ in }, pushDetails: { _ in },
            pushPeerThread: { _ in }, openMenuDestination: { _ in }, attentionList: AttentionModel(),
            computersList: ComputersModel(), permissionsFleet: PermissionsFleetContext(), pushComputer: { _ in },
            openAddComputer: {}, agentMessageLink: nil, agentCallLink: nil, revealCallHome: {})
    }

    private func unmount(_ window: UIWindow) {
        window.rootViewController = nil
        window.isHidden = true
    }

    /// A bounded scheduling drain allows actor replies and SwiftUI updates to land.
    /// It does not advance the injected poll clock.
    private func drain() async {
        for _ in 0..<100 { await Task.yield() }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Waits for `condition` through scheduling drains, then for up to fifteen
    /// seconds of real time: on a busy machine a reply can reach the model only
    /// after every drain has run. Neither wait advances the injected poll clock.
    private func requireEventually(_ label: String = "", _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            await drain()
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("the expected poll or view transition did not run: \(label)")
        try #require(await condition())
    }

    @Test func dismissedHomeHostStopsPolling() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let home = makeHome(client, sleeper: sleeper)
        let window = try mount(home.container)
        defer { home.dismantle(); unmount(window); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.count(.agentFleetIdentity) == 1)
        home.dismantle()
        window.rootViewController = UIViewController()
        try await requireEventually { sleeper.cancellationSignals == 1 }
        sleeper.release()
        await drain()
        #expect(await client.count(.agentFleetIdentity) == 1)
        #expect(sleeper.durations.count == 1)
    }

    @Test func idleHomeSharesTheActivityAwarePollDeadline() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let started = Date()
        var time = started
        let activity = UserActivityMonitor(now: { time })
        time += 600
        let home = makeHome(client, sleeper: sleeper, activity: activity)
        let window = try mount(home.container)
        defer { home.dismantle(); unmount(window); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(sleeper.durations == [.seconds(30)])
        #expect(await client.count(.agentFleetIdentity) == 1)
        activity.noteActivity()
        try await requireEventually { sleeper.durations.count == 2 }
        #expect(sleeper.durations == [.seconds(30), .seconds(5)])
        #expect(await client.count(.agentFleetIdentity) == 2)
    }

    @Test func homeCoordinatorIsReleasedBetweenPolls() async throws {
        let sleeper = PollSleeper()
        var coordinator: HomeShellLiveCoordinator? = HomeShellLiveCoordinator(
            client: PollClient(), fleetCache: nil, sleep: { await sleeper.sleep($0) })
        weak var weakCoordinator = coordinator
        let controller = HomeViewController(pageProvider: coordinator!)
        coordinator?.attach(to: controller)
        coordinator?.setSceneState(.foregroundActive)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        try await requireEventually { sleeper.durations.count == 1 }
        coordinator = nil
        #expect(weakCoordinator == nil)
        sleeper.release()
        await drain()
        #expect(sleeper.durations.count == 1)
    }

    @Test func homePausesInBackgroundAndRefreshesOnReturn() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let home = makeHome(client, sleeper: sleeper)
        let window = try mount(home.container)
        defer { home.dismantle(); unmount(window); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        home.setSceneState(.background)
        await drain()
        sleeper.release()
        await drain()
        #expect(await client.count(.agentFleetIdentity) == 1)
        home.setSceneState(.foregroundActive)
        try await requireEventually { await client.count(.agentFleetIdentity) == 2 }
    }

    @Test(arguments: [UIScene.ActivationState.foregroundInactive, .background])
    func leavingActiveStopsBothRootPollsAndNextActivationReadsAgain(_ departure: UIScene.ActivationState) async throws {
        let client = PollClient(servesNotices: true)
        let projects = PollSleeper()
        let notices = PollSleeper()
        let polls = RootSurfacePolls(environment: environment(client), activity: UserActivityMonitor(),
            attention: AttentionModel(), sleep: projects.sleep, noticeSleep: notices.sleep)
        defer { polls.cancel(); projects.release(); notices.release() }
        polls.updateState(.foregroundActive)
        try await requireEventually { projects.durations.count == 1 && notices.durations.count == 1 }
        #expect(await client.count(.askListPendingForUser) == 1)
        #expect(await client.count(.noticeList) == 1)

        polls.updateState(departure)
        try await requireEventually { projects.cancellationSignals == 1 && notices.cancellationSignals == 1 }
        projects.release()
        notices.release()
        await drain()
        #expect(await client.count(.askListPendingForUser) == 1)
        #expect(await client.count(.noticeList) == 1)

        polls.updateState(.foregroundActive)
        polls.updateState(.foregroundActive)
        try await requireEventually { projects.durations.count == 2 && notices.durations.count == 2 }
        #expect(await client.count(.askListPendingForUser) == 2)
        #expect(await client.count(.noticeList) == 2)
    }

    @Test func hiddenRoomsTabStopsListReadsAndRefreshesOnReturn() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let state = PollScreenState()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        let window = try mount(RoomsPollHost(state: state, model: model).environment(environment(client)))
        defer { unmount(window); model.stopPolling(); sleeper.release() }
        try await requireEventually("Rooms initial sleep") { sleeper.durations.count == 1 }
        #expect(await client.count(.roomsListForUser) == 1)
        state.visible = false
        await drain()
        // Releasing these sleeper ticks while the tab is hidden would trigger
        // another list read if background polling had survived.
        for _ in 0..<8 { sleeper.release(); await drain() }
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(sleeper.durations.count == 1)
        state.visible = true
        try await requireEventually("Rooms return read") { await client.count(.roomsListForUser) == 2 }
        #expect(await client.count(.roomsListForUser) == 2)
    }

    /// The fleet model's poll reads only what waits on the reader: the asks
    /// and the approval cards. Nothing on screen shows the rest of the fleet,
    /// so reading it would spend the reader's battery and data for nothing.
    @Test func projectsPollReadsOnlyWhatWaitsOnTheReader() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let environment = environment(client)
        let model = environment.projects
        let polls = RootSurfacePolls(
            environment: environment,
            activity: UserActivityMonitor(),
            attention: AttentionModel(),
            sleep: { await sleeper.sleep($0) })
        polls.updateState(.foregroundActive)
        defer { polls.cancel(); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        let answered = await client.answered()
        #expect(answered.contains(FedOperation.askListPendingForUser.rawValue))
        #expect(answered.isSubset(of: [
            FedOperation.askListPendingForUser.rawValue,
            FedOperation.consentListPending.rawValue,
        ]), "the poll read more than the asks and the cards: \(answered.sorted())")
        #expect(model.pendingAsks.count == 4)
        await client.projects.addAsk(id: "new", session: "sess_a1", question: "New question")
        sleeper.release()
        try await requireEventually { model.pendingAsks.count == 5 }
    }

    @Test func releasedRoomOwnerEndsItsLoop() async throws {
        let sleeper = PollSleeper()
        var model: RoomsViewModel? = RoomsViewModel(client: PollClient(), sleep: { await sleeper.sleep($0) })
        weak var weakModel = model
        let task = model!.startPolling()
        try await requireEventually { sleeper.durations.count == 1 }
        model = nil
        #expect(weakModel == nil)
        sleeper.release()
        await drain()
        #expect(sleeper.durations.count == 1)
        task.cancel()
        sleeper.release()
        await task.value
    }

    @Test func cancelledRoomsStartIssuesNoRead() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        var finished = false
        var loop: Task<Void, Never>?
        let owner = Task {
            // A view identity change replaces the screen's task. A start from
            // an already-cancelled task must issue no read.
            withUnsafeCurrentTask { $0?.cancel() }
            let task = model.startPolling()
            loop = task
            await task.value
            finished = true
        }
        try await requireEventually { finished || !sleeper.durations.isEmpty }
        loop?.cancel()
        sleeper.release()
        await owner.value
        #expect(await client.count(.roomsListForUser) == 0)
        #expect(sleeper.durations.isEmpty)
    }

    @Test func replacementRoomsTaskDoesNotRepeatInFlightFirstRead() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.roomsListForUser)
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        defer {
            model.stopPolling(); sleeper.release()
            Task { await client.release(.roomsListForUser) }
        }
        let first = model.startPolling()
        var firstFinished = false
        let completion = Task { await first.value; firstFinished = true }
        try await requireEventually { await client.count(.roomsListForUser) == 1 }
        // Start a replacement after the request has crossed onto the client
        // actor, but before it replies. Real transport calls fail when their
        // calling task is cancelled; the fixture reproduces that behavior. The
        // shared read must run in a model-owned task so it can finish and apply
        // its reply even after the loop that started it has been cancelled.
        let replacement = model.startPolling()
        try await requireEventually("cancelled Rooms waiter exits before the reply") { firstFinished }
        #expect(sleeper.durations.isEmpty)
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(await client.cancellationCount(.roomsListForUser) == 0)
        await client.release(.roomsListForUser)
        try await requireEventually("Rooms reply applied without advancing the poll clock") { !model.rooms.isEmpty }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(await client.cancellationCount(.roomsListForUser) == 0)
        #expect(model.status == .live)
        model.stopPolling()
        sleeper.release()
        await completion.value
        await replacement.value
    }

    @Test func replacementProjectsTaskDoesNotRepeatInFlightFirstRead() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.askListPendingForUser)
        let sleeper = PollSleeper()
        let model = ProjectsViewModel(client: client)
        defer {
            model.stopPolling(); sleeper.release()
            Task { await client.release(.askListPendingForUser) }
        }
        let first = model.startPolling(sleep: { await sleeper.sleep($0) })
        var firstFinished = false
        let completion = Task { await first.value; firstFinished = true }
        try await requireEventually { await client.count(.askListPendingForUser) == 1 }
        let replacement = model.startPolling(sleep: { await sleeper.sleep($0) })
        try await requireEventually("cancelled Projects waiter exits before the reply") { firstFinished }
        #expect(sleeper.durations.isEmpty)
        #expect(await client.count(.askListPendingForUser) == 1)
        #expect(await client.cancellationCount(.askListPendingForUser) == 0)
        await client.release(.askListPendingForUser)
        try await requireEventually("ask reply applied without advancing the poll clock") { model.pendingAsks.count == 4 }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.count(.askListPendingForUser) == 1)
        #expect(await client.cancellationCount(.askListPendingForUser) == 0)
        model.stopPolling()
        sleeper.release()
        await completion.value
        await replacement.value
    }

    @Test func replacementRoomsViewJoinsReadAndAppliesReply() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.roomsListForUser)
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        let departing = RoomsListController(model: model)
        let arriving = RoomsListController(model: model)
        let pages = RoomsPollHomePages()
        let attention = AttentionModel()
        let container = HomeShellContainerViewController(
            makePhone: { HomeViewController(pageProvider: pages) },
            makePad: { PadShellViewController(pageProvider: pages, attention: attention, openAsk: { _ in }) },
            configure: { shell, selection in
                let rooms = shell is HomeViewController ? departing : arriving
                if rooms === arriving {
                    #expect(!departing.ownsPollForTesting, "The outgoing Rooms poll must stop before the new shell mounts Rooms")
                }
                shell.makeSectionPage = { $0 == .rooms ? rooms : nil }
                if let selection { shell.restoreSelection(selection) }
            })
        container.traitOverrides.horizontalSizeClass = .compact
        let window = try mount(container)
        defer {
            container.shell?.releasePages(); unmount(window); sleeper.release()
            Task { await client.release(.roomsListForUser) }
        }
        let phone = try #require(container.shell as? HomeViewController)
        phone.show(.rooms)
        try await requireEventually("the departing Rooms read is held") { await client.count(.roomsListForUser) == 1 }
        try #require(departing.ownsPollForTesting)

        // Keep the first reply held while the UIKit shell replaces Rooms.
        // The outgoing page must stop polling before the incoming page appears.
        container.traitOverrides.horizontalSizeClass = .regular
        container.updateShell()
        try await requireEventually("the replacement Rooms page owns the poll") {
            container.shell is PadShellViewController && arriving.ownsPollForTesting
        }
        #expect(!departing.ownsPollForTesting)
        #expect(model.rooms.isEmpty)
        #expect(sleeper.durations.isEmpty)
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(await client.cancellationCount(.roomsListForUser) == 0)
        await client.release(.roomsListForUser)
        try await requireEventually("replacement Rooms reply and first sleep") {
            !model.rooms.isEmpty && !sleeper.durations.isEmpty
        }
        #expect(sleeper.durations.count == 1)
        #expect(model.status == .live)
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(await client.cancellationCount(.roomsListForUser) == 0)
    }

    @Test func departingRoomsPageReleasesThePollBeforeItsTransitionEnds() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.roomsListForUser)
        let sleeper = PollSleeper()
        let startGate = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        let departing = RoomsListController(model: model)
        let window = try mount(departing)
        defer {
            unmount(window)
            sleeper.release()
            startGate.release()
            Task { await client.release(.roomsListForUser) }
        }
        try await requireEventually { await client.count(.roomsListForUser) == 1 }
        try #require(departing.ownsPollForTesting)
        departing.beginAppearanceTransition(false, animated: true)
        defer { departing.endAppearanceTransition() }
        #expect(!departing.ownsPollForTesting, "The outgoing screen must release its poll before the next screen appears")

        let arriving = RoomsListController(model: model)
        arriving.beforePollForTesting = { await startGate.sleep(.zero) }
        arriving.beginAppearanceTransition(true, animated: true)
        defer {
            arriving.endAppearanceTransition()
            arriving.beginAppearanceTransition(false, animated: false)
            arriving.endAppearanceTransition()
        }
        try #require(arriving.ownsPollForTesting)
        try await requireEventually("the arriving loop is held before joining") { startGate.durations == [.zero] }
        await client.release(.roomsListForUser)
        try await requireEventually("the old read has finished before the arriving loop runs") {
            model.listRead && !model.listReadInFlightForTesting
        }
        startGate.release()
        try await requireEventually("the replacement consumes the one held reply") { !model.rooms.isEmpty && sleeper.durations.count == 1 }
        #expect(await client.count(.roomsListForUser) == 1)
        #expect(await client.cancellationCount(.roomsListForUser) == 0)
    }

    @Test func reservingWithoutAnInFlightReadStillStartsTheInitialPoll() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        let id = UUID()
        #expect(model.reserveInitialListRead(id) == nil)
        #expect(await client.count(.roomsListForUser) == 0)

        let run = model.makePollingLoop(initialReadID: id)
        let task = Task { await run() }
        defer { task.cancel(); sleeper.release() }
        try await requireEventually("the first list read runs without advancing the clock") {
            model.listRead && sleeper.durations.count == 1
        }
        #expect(await client.count(.roomsListForUser) == 1)
    }

    @Test func replacementRoomsLoopRestartsListCadence() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        defer { model.stopPolling(); sleeper.release() }
        let first = model.startPolling()
        try await requireEventually { sleeper.durations.count == 1 }
        sleeper.release()
        try await requireEventually { sleeper.durations.count == 2 }
        #expect(await client.count(.roomsListForUser) == 1)
        let replacement = model.startPolling()
        try await requireEventually { sleeper.durations.count == 3 }
        // Rooms refreshes the list only every fourth tick. A replacement starts
        // at tick zero and refreshes the list immediately instead of inheriting
        // the old loop's tick count and waiting for a later list-refresh tick.
        #expect(await client.count(.roomsListForUser) == 2)
        model.stopPolling()
        sleeper.release()
        await first.value
        await replacement.value
    }

    @Test func heldPollClientFailsCancelledCall() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.roomsListForUser)
        let task = Task { try await client.roomsList() }
        try await requireEventually { await client.count(.roomsListForUser) == 1 }
        task.cancel()
        let result = await task.result
        await client.release(.roomsListForUser)
        switch result {
        case .failure(let error): #expect(error is CancellationError)
        case .success: Issue.record("a cancelled held transport call must fail")
        }
        #expect(await client.cancellationCount(.roomsListForUser) == 1)
    }

    @Test func projectsRefreshWaitsForPostRequestAskRead() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.askListPendingForUser)
        let sleeper = PollSleeper()
        let model = ProjectsViewModel(client: client)
        defer {
            model.stopPolling(); sleeper.release()
            Task { await client.release(.askListPendingForUser) }
        }
        let poll = model.startPolling(sleep: { await sleeper.sleep($0) })
        try await requireEventually { await client.count(.askListPendingForUser) == 1 }
        await client.projects.addAsk(id: "arrived_during_read", session: "sess_a1", question: "New question")
        var requested = 0
        var completed = 0
        var sawNewAsk: [Bool] = []
        // Each deliberate refresh issues a newer read immediately, even while
        // the old dial is held. Neither may use that old reply.
        let first = Task {
            requested += 1
            await model.refresh()
            sawNewAsk.append(model.pendingAsks.contains { $0.requestID == "arrived_during_read" })
            completed += 1
        }
        let second = Task {
            requested += 1
            await model.refresh()
            sawNewAsk.append(model.pendingAsks.contains { $0.requestID == "arrived_during_read" })
            completed += 1
        }
        try await requireEventually { requested == 2 }
        #expect(completed == 0)
        try await requireEventually { await client.count(.askListPendingForUser) == 3 }
        await client.release(.askListPendingForUser)
        try await requireEventually { completed == 2 }
        #expect(sawNewAsk == [true, true])
        #expect(await client.count(.askListPendingForUser) == 3)
        model.stopPolling()
        sleeper.release()
        await poll.value
        await first.value
        await second.value
    }

    @Test func roomsRefreshWaitsForPostRequestRoomRead() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.hold(.roomsListForUser)
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        defer {
            model.stopPolling(); sleeper.release()
            Task { await client.release(.roomsListForUser) }
        }
        let poll = model.startPolling()
        try await requireEventually { await client.count(.roomsListForUser) == 1 }
        await client.addRoom(id: "arrived_during_read")
        var requested = 0
        var completed = 0
        var sawNewRoom: [Bool] = []
        let first = Task {
            requested += 1
            await model.refreshRooms()
            sawNewRoom.append(model.rooms.contains { $0.id == "arrived_during_read" })
            completed += 1
        }
        let second = Task {
            requested += 1
            await model.refreshRooms()
            sawNewRoom.append(model.rooms.contains { $0.id == "arrived_during_read" })
            completed += 1
        }
        try await requireEventually { requested == 2 }
        #expect(completed == 0)
        try await requireEventually { await client.count(.roomsListForUser) == 3 }
        await client.release(.roomsListForUser)
        try await requireEventually { completed == 2 }
        #expect(sawNewRoom == [true, true])
        #expect(await client.count(.roomsListForUser) == 3)
        model.stopPolling()
        sleeper.release()
        await poll.value
        await first.value
        await second.value
    }

    @Test func roomsPollJoinsInFlightPublicRefresh() async throws {
        let client = PollClient(cancelsHeldCalls: true)
        await client.addRoom(id: "before_public_refresh")
        await client.hold(.roomsListForUser)
        let sleeper = PollSleeper()
        let model = RoomsViewModel(client: client, sleep: { await sleeper.sleep($0) })
        defer {
            model.stopPolling(); sleeper.release()
            Task { await client.release(.roomsListForUser) }
        }
        let fresh = Task { await model.refreshRooms() }
        try await requireEventually { await client.count(.roomsListForUser) == 1 }
        let poll = model.startPolling()
        await drain()
        #expect(await client.count(.roomsListForUser) == 1)
        await client.release(.roomsListForUser)
        await fresh.value
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(model.rooms.contains { $0.id == "before_public_refresh" })
        #expect(await client.count(.roomsListForUser) == 1)
        model.stopPolling()
        sleeper.release()
        await poll.value
    }

    @Test func cancelledProjectsStartIssuesNoRead() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let model = ProjectsViewModel(client: client)
        var finished = false
        var loop: Task<Void, Never>?
        let owner = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let task = model.startPolling(sleep: { await sleeper.sleep($0) })
            loop = task
            await task.value
            finished = true
        }
        try await requireEventually { finished || !sleeper.durations.isEmpty }
        loop?.cancel()
        sleeper.release()
        await owner.value
        #expect(await client.count(.askListPendingForUser) == 0)
        #expect(sleeper.durations.isEmpty)
    }

    @Test func releasedAskOwnerEndsItsLoop() async throws {
        let sleeper = PollSleeper()
        var model: AskListViewModel? = AskListViewModel(client: PollClient(), sleep: { await sleeper.sleep($0) })
        weak var weakModel = model
        let task = model!.startPolling()
        try await requireEventually { sleeper.durations.count == 1 }
        model = nil
        #expect(weakModel == nil)
        sleeper.release()
        await drain()
        #expect(sleeper.durations.count == 1)
        task.cancel()
        sleeper.release()
        await task.value
    }

    @Test func releasedProjectsOwnerEndsItsLoop() async throws {
        let sleeper = PollSleeper()
        var model: ProjectsViewModel? = ProjectsViewModel(client: PollClient())
        weak var weakModel = model
        let task = model!.startPolling(sleep: { await sleeper.sleep($0) })
        try await requireEventually { sleeper.durations.count == 1 }
        model = nil
        #expect(weakModel == nil)
        sleeper.release()
        await drain()
        #expect(sleeper.durations.count == 1)
        task.cancel()
        sleeper.release()
        await task.value
    }

    @Test func returningFromIdleInterruptsTheDeadlineWithoutTimerSlices() async throws {
        var now = Date(timeIntervalSince1970: 0)
        let activity = UserActivityMonitor(now: { now })
        now.addTimeInterval(600)
        let sleeper = PollSleeper()
        var completed = false
        let task = Task {
            await ProjectsViewModel.waitForNextPoll(idleSeconds: { activity.idleSeconds }, sleep: {
                await activity.waitForPoll($0, sleep: { await sleeper.sleep($0) })
            })
            completed = true
        }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(sleeper.durations == [.seconds(30)])
        #expect(!completed)
        activity.noteActivity()
        try await requireEventually { completed }
        #expect(sleeper.durations.count == 1)
        sleeper.release()
        await task.value
    }

    @Test func activeTouchesDoNotTriggerAReadPerTouch() async throws {
        let activity = UserActivityMonitor()
        let sleeper = PollSleeper()
        var completed = false
        let task = Task {
            await activity.waitForPoll(.seconds(5), sleep: { await sleeper.sleep($0) })
            completed = true
        }
        try await requireEventually { sleeper.durations.count == 1 }
        activity.noteActivity()
        await drain()
        #expect(!completed)
        sleeper.release()
        await task.value
        #expect(completed)
    }

    @Test func cancellationInterruptsAnActivityWait() async throws {
        let activity = UserActivityMonitor()
        let sleeper = PollSleeper()
        var completed = false
        let task = Task {
            await activity.waitForPoll(.seconds(30), sleep: { await sleeper.sleep($0) })
            completed = true
        }
        try await requireEventually { sleeper.durations.count == 1 }
        task.cancel()
        try await requireEventually { completed }
        sleeper.release()
        await task.value
        #expect(sleeper.durations.count == 1)
    }

    @Test func idleProjectsSleepsOncePerPoll() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let model = ProjectsViewModel(client: client)
        defer { model.stopPolling(); sleeper.release() }
        model.startPolling(idleSeconds: { 600 }, sleep: { await sleeper.sleep($0) })
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(sleeper.durations == [.seconds(30)])
        #expect(await client.count(.askListPendingForUser) == 1)
        sleeper.release()
        try await requireEventually { sleeper.durations.count == 2 }
        #expect(sleeper.durations == [.seconds(30), .seconds(30)])
        #expect(await client.count(.askListPendingForUser) == 2)
    }

    @Test func idleAskFloorSleepsOncePerPoll() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let env = environment(client)
        _ = env.projects
        env.liveHub.focus("ask_a1")
        let task = Task {
            await AskPollFloor.run(hub: env.liveHub, requestID: "ask_a1",
                                   idleSeconds: { 600 }, sleep: { await sleeper.sleep($0) })
        }
        defer { task.cancel(); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(sleeper.durations == [.seconds(30)])
        #expect(await client.count(.askGet) == 0)
        sleeper.release()
        try await requireEventually { sleeper.durations.count == 2 }
        #expect(sleeper.durations == [.seconds(30), .seconds(30)])
        #expect(await client.count(.askGet) == 1)
        task.cancel()
        sleeper.release()
        await task.value
        #expect(await client.count(.askGet) == 1)
    }

    @Test func consentDetailPausesInBackgroundAndReadsOnReturn() async throws {
        // The desk reads a request that is shown. The page itself asks again only for one that it couldn't read.
        let client = PollClient(hasConsent: false)
        let sleeper = PollSleeper()
        let store = ElicitationStore(client: client, now: { Date(timeIntervalSince1970: 1_700_000_100) })
        let page = ElicitationScreen(elicitationID: "eli_1", store: store, sleep: { await sleeper.sleep($0) })
        let window = try mount(page)
        defer { unmount(window); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        page.setSceneState(.background)
        await drain()
        sleeper.release()
        await drain()
        #expect(await client.count(.consentGet) == 1)
        page.setSceneState(.foregroundActive)
        try await requireEventually { await client.count(.consentGet) == 2 }
    }

    @Test func askDetailPausesInBackgroundAndReadsOnReturn() async throws {
        let client = PollClient()
        let sleeper = PollSleeper()
        let env = environment(client)
        let ask = try #require(try await client.pendingAsks().asks.first)
        let page = AskDetailView(model: env.projects.askEngine, ask: ask, environment: env,
            activity: UserActivityMonitor(), pollSleep: { await sleeper.sleep($0) })
        let window = try mount(AskScreenFixture(page))
        defer { unmount(window); sleeper.release() }
        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.count(.askGet) == 1)
        page.setSceneState(.background)
        await drain()
        sleeper.release()
        await drain()
        #expect(await client.count(.askGet) == 1)
        page.setSceneState(.foregroundActive)
        try await requireEventually { await client.count(.askGet) == 2 }
    }

    @Test func aClosedAskPageStaysOpenAndRefreshesSilentlyOnPoll() async throws {
        let id = "ask_history"
        let closed = LiveUpdateTestRecords.resolved(id: id, canceledAt: 2_000)
        let client = LiveUpdateTestClient(recordJSON: closed)
        let sleeper = PollSleeper()
        let env = environment(client)
        let model = env.projects.askEngine
        env.liveHub.setActive(true)
        var closeCount = 0
        let page = AskDetailView(model: model, ask: LiveUpdateTestRecords.decode(closed), environment: env,
            activity: UserActivityMonitor(), pollSleep: { await sleeper.sleep($0) }, close: { closeCount += 1 })
        let window = try mount(AskScreenFixture(page))
        defer { page.setSceneState(.background); unmount(window); sleeper.release() }

        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.getCalls == 1)
        #expect(!model.canAnswer(page.current))
        #expect(page.current.answer == nil)

        await client.setRecord(LiveUpdateTestRecords.resolved(id: id, answeredAt: 3_000))
        sleeper.release()
        try await requireEventually { sleeper.durations.count == 2 }
        await drain()

        #expect(await client.getCalls == 2)
        #expect(closeCount == 0)
        #expect(env.toasts.presentations == 0)
        #expect(page.current.answer == "An answer.")
        #expect(!model.canAnswer(page.current))
    }

    enum PendingAskOutcome: CaseIterable {
        case answered, withdrawn, proceededOnExpiry

        func result(id: String) -> (record: String, text: String, headline: String) {
            switch self {
            case .answered:
                (LiveUpdateTestRecords.resolved(id: id, answeredAt: 2_000),
                 "This ask was answered elsewhere.", "Answered elsewhere")
            case .withdrawn:
                (LiveUpdateTestRecords.resolved(id: id, canceledAt: 2_000),
                 "This ask was withdrawn.", "Withdrawn")
            case .proceededOnExpiry:
                (LiveUpdateTestRecords.resolved(id: id, autoProceededAt: 2_000),
                 "This ask proceeded without an answer.", "Went ahead without an answer")
            }
        }
    }

    @Test(arguments: PendingAskOutcome.allCases)
    func aPendingAskPageClosesWithThePolledOutcome(_ outcome: PendingAskOutcome) async throws {
        let id = "ask_pending"
        let pending = LiveUpdateTestRecords.pending(id: id)
        let client = LiveUpdateTestClient(recordJSON: pending)
        let sleeper = PollSleeper()
        let env = environment(client)
        let model = env.projects.askEngine
        env.liveHub.setActive(true)
        var closeCount = 0
        let page = AskDetailView(model: model, ask: LiveUpdateTestRecords.decode(pending), environment: env,
            activity: UserActivityMonitor(), pollSleep: { await sleeper.sleep($0) }, close: { closeCount += 1 })
        let window = try mount(AskScreenFixture(page))
        defer { page.setSceneState(.background); unmount(window); sleeper.release() }

        try await requireEventually { sleeper.durations.count == 1 }
        #expect(await client.getCalls == 1)
        #expect(model.canAnswer(page.current))

        let result = outcome.result(id: id)
        await client.setRecord(result.record)
        sleeper.release()
        try await requireEventually { closeCount == 1 }

        #expect(await client.getCalls == 2)
        #expect(env.toasts.presentations == 1)
        #expect(env.toasts.current?.text == result.text)
        #expect(env.toasts.current?.subject?.headline == result.headline)
    }
}
