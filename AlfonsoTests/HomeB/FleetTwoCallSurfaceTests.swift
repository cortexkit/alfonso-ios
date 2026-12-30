import AvatarKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private actor FleetSurfaceClient: ManagementClient {
    private let projects = ProjectsFixtureClient()
    private var reads: [String: [[String: any Sendable]]] = [:]
    private var failIdentity = false
    private let runningAgentID: String
    private var avatar: ResolvedAgentAvatar?
    private var activity: String?
    private var activityAtMs: Int64?

    init(runningAgentID: String = "running") {
        self.runningAgentID = runningAgentID
    }

    static func rows(runningAgentID: String) -> [[String: Any]] { [
        ["agentId": runningAgentID, "displayName": "Running", "labels": ["Work"],
         "project": ["id": "alpha", "name": "Alpha", "canonicalRoot": "/dev/alpha"],
         "residence": ["harness": "opencode", "state": "active", "session": "sess_a1"],
         "board": ["statusText": "Waiting", "statusState": "blocked"], "pendingAskCount": 1],
        ["agentId": "stopped", "displayName": "Stopped", "residence": NSNull()],
        ["agentId": "unknown", "displayName": "Unknown"],
    ] }

    func failNextIdentityReads() { failIdentity = true }
    func publishAvatar(_ avatar: ResolvedAgentAvatar) { self.avatar = avatar }
    func publishActivity(_ activity: String, at: Int64) {
        self.activity = activity
        activityAtMs = at
    }
    func requests(_ operation: FedOperation) -> [[String: any Sendable]] { reads[operation.rawValue] ?? [] }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reads[method, default: []].append(params)
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            if method == FedOperation.agentFleetIdentity.rawValue, failIdentity {
                throw ManagementCallError(message: "identity unavailable", code: "storage_unavailable")
            }
            var rows = Self.rows(runningAgentID: runningAgentID)
            rows[0]["activity"] = activity
            rows[0]["activityAtMs"] = activityAtMs
            if let avatar {
                rows[0]["avatar"] = ["fingerprint": avatar.fingerprint, "type": avatar.type, "version": avatar.version ?? 1] as [String: Any]
            }
            return FleetTestReplies.half(rows, method: method)
        case FedOperation.agentAvatarRead.rawValue:
            return try JSONEncoder().encode(AgentAvatarReadReply(avatars: avatar.map {
                [AgentAvatarReadRow(agentId: $0.agentId, genome: $0.genome, type: $0.type,
                                    version: $0.version, fingerprint: $0.fingerprint)]
            } ?? []))
        case FedOperation.consentListPending.rawValue:
            return ConsentFixture.list([
                ConsentFixture.record(id: "card-running", head: "running"),
                ConsentFixture.record(id: "card-stopped", head: "stopped"),
                ConsentFixture.record(id: "card-unknown", head: "unknown"),
            ])
        default:
            return try await projects.call(method: method, params: params)
        }
    }
}

/// What waits on the reader, held like the real stores hold it: observed, so
/// the home screen can follow a change between fleet polls.
@MainActor @Observable
private final class WaitingRequests {
    var asks: [AskRequest] = []
    var cards: [ElicitationRecord] = []
}

@MainActor
struct FleetTwoCallSurfaceTests {
    @Test func aFleetUpdateWithTheSameMoodDoesNotRenderAgain() async throws {
        let id = "mood-\(UUID().uuidString)"
        let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: id, genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
                                         type: classicAvatarType, version: 2)
        let client = FleetSurfaceClient(runningAgentID: id)
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        let home = HomeShellLiveCoordinator(client: client, fleetCache: nil, displayScale: { 3 }, avatarRenderer: renderer)
        let controller = HomeViewController(pageProvider: home)
        controller.loadViewIfNeeded()
        home.attach(to: controller)
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        await client.publishAvatar(avatar)
        await client.publishActivity("busy", at: now - 1_000)
        try #require(await home.pollOnce())
        func request(_ consumer: HomeShellLiveCoordinator.CreatureConsumer, _ mood: Mood) -> AvatarRenderer.Request {
            let side = consumer.pointSize
            return .init(avatar: avatar, size: CGSize(width: side, height: side), scale: 3,
                         mood: mood, withoutGroundShadow: consumer == .composer)
        }
        let original = try #require(controller.dock.focusedAvatar)
        #expect(original === renderer.cachedImage(request(.dock, .working)))
        func tile(in view: UIView, showing image: UIImage) -> CreatureImageView? {
            if let creature = view as? CreatureImageView, creature.image === image { return creature }
            return view.subviews.lazy.compactMap { tile(in: $0, showing: image) }.first
        }
        let mountedTile = try #require(tile(in: controller.dock, showing: original))
        let frame = mountedTile.frame
        try #require(await WatchTestSupport.eventually { renderer.cachedImage(request(.details, .working)) != nil
            && renderer.cachedImage(request(.board, .working)) != nil })
        let renders = tally.calls
        let adoptions = home.fleetAdoptionCount

        await client.publishActivity("busy", at: now)
        try #require(await home.pollOnce())
        #expect(home.fleetAdoptionCount > adoptions)
        #expect(controller.dock.focusedAvatar === original)
        #expect(tally.calls == renders)

        await client.publishActivity("idle", at: now)
        try #require(await home.pollOnce())
        let neutral = try #require(controller.dock.focusedAvatar)
        #expect(neutral !== original)
        #expect(neutral === renderer.cachedImage(request(.dock, .neutral)))
        #expect(tile(in: controller.dock, showing: neutral) === mountedTile)
        #expect(mountedTile.frame == frame)
        #expect(tally.calls > renders)
        #expect(tally.mainThreadCalls == 0)
    }

    @Test func anUnchangedFleetGetsSleepyWhenTheActivityBoundaryPasses() async throws {
        let id = "mood-\(UUID().uuidString)"
        let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: id, genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
                                         type: classicAvatarType, version: 2)
        let client = FleetSurfaceClient(runningAgentID: id)
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let home = HomeShellLiveCoordinator(client: client, fleetCache: nil, displayScale: { 3 }, avatarRenderer: renderer)
        let controller = HomeViewController(pageProvider: home)
        controller.loadViewIfNeeded()
        home.attach(to: controller)
        await client.publishAvatar(avatar)
        let start = Int64(Date().timeIntervalSince1970 * 1_000) - 86_400_000 + 5_000
        await client.publishActivity("idle", at: start)
        try #require(await home.pollOnce())
        let readCount = await client.requests(.fleetStatus).count
        let side = AlfonsoDockView.restingDiameter
        let size = CGSize(width: side, height: side)
        let neutral = try #require(renderer.cachedImage(.init(avatar: avatar, size: size, scale: 3)))
        #expect(controller.dock.focusedAvatar === neutral)
        let sleepy = AvatarRenderer.Request(avatar: avatar, size: size, scale: 3, mood: .sleepy)
        let deadline = ContinuousClock.now + .seconds(30)
        while controller.dock.focusedAvatar === neutral, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let ready = try #require(renderer.cachedImage(sleepy))
        #expect(controller.dock.focusedAvatar === ready)
        #expect(await client.requests(.fleetStatus).count == readCount)
    }

    @Test func cachedChatAndOpenCallPickUpTheLateAvatar() async throws {
        let agentID = "running"
        let fixture = TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v1/wild-port-0007.hex")
        let genome = try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let avatar = ResolvedAgentAvatar(agentId: agentID, fingerprint: UUID().uuidString,
                                        genome: genome, type: wildAvatarType, version: 1)
        let client = FleetSurfaceClient()
        let home = HomeShellLiveCoordinator(client: client, fleetCache: nil)
        let controller = HomeViewController(pageProvider: home)
        controller.loadViewIfNeeded()
        home.attach(to: controller)
        #expect(await home.pollOnce())
        let chatRouteSettled = await WatchTestSupport.eventually {
            guard let chat = home.chatController(for: agentID) as? AlfonChatViewController else { return false }
            return !chat.routeIsRetrying
        }
        try #require(chatRouteSettled)
        let chat = try #require(home.chatController(for: agentID) as? AlfonChatViewController)
        #expect(chat.callAvatar == nil)

        let presenter = UIViewController()
        let window = try MentionRenderTestsHelpers.window(style: .light)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        let fallback = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let calls = CallCoordinator.shared
        calls.start(agentID: agentID, name: "Running", creature: fallback, avatar: chat.callAvatar,
                    transport: RealtimeComputer(), askFor: { _ in }, from: presenter)
        let screen = try #require(calls.holdSystemStartForTesting())
        defer {
            screen.onHangup?()
            window.isHidden = true
            window.rootViewController = nil
        }
        let face = try #require(screen.view.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(face.image === fallback)

        await client.publishAvatar(avatar)
        #expect(await home.pollOnce())
        #expect(home.chatController(for: agentID) === chat)
        #expect(chat.callAvatar == avatar)
        let rendered = await WatchTestSupport.eventually {
            face.image?.cgImage?.width == 1080 && face.image?.scale == 3
        }
        #expect(rendered, "the open call kept the small fallback instead of requesting a 360 pt @3x creature")
    }

    @Test func aWildVersionChangeRedrawsTheDockAndNotificationPicture() async throws {
        let agentID = "running"
        let fixture = TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v2/wild-port-0022.hex")
        let genome = try String(contentsOf: fixture, encoding: .utf8)
        let client = FleetSurfaceClient(runningAgentID: agentID)
        let pictureName = NotificationPicture.fileName(agentID: agentID)
        var pictureWrites: [String] = []
        var fileSystem = NotificationPictureWriter.FileSystem()
        fileSystem.read = { _ in throw CocoaError(.fileReadNoSuchFile) }
        fileSystem.createDirectory = { _ in }
        fileSystem.write = { _, url in pictureWrites.append(url.lastPathComponent) }
        let writer = NotificationPictureWriter(
            folder: URL(fileURLWithPath: "/unused-notification-pictures", isDirectory: true), fileSystem: fileSystem)
        let home = HomeShellLiveCoordinator(
            client: client, notificationPictures: writer, fleetCache: nil, displayScale: { 3 })
        let controller = HomeViewController(pageProvider: home)
        controller.loadViewIfNeeded()
        home.attach(to: controller)

        func poll(version: Int) async throws -> UIImage {
            // Entorhinal hashes the genome, type and version into the fingerprint,
            // so a version change misses the genome cache even with the same genome.
            let avatar = ResolvedAgentAvatar(agentId: agentID, fingerprint: UUID().uuidString,
                                             genome: genome, type: wildAvatarType, version: version)
            await client.publishAvatar(avatar)
            try #require(await home.pollOnce())
            try #require(controller.dock.focusedAgentID == agentID)
            let image = try #require(controller.dock.focusedAvatar)
            let side = AlfonsoDockView.restingDiameter
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: side, height: side), scale: 3)
            #expect(AvatarRenderer.shared.cachedImage(request) === image)
            return image
        }

        let version1 = try await poll(version: 1)
        #expect(pictureWrites.filter { $0 == pictureName }.count == 1)
        let version2 = try await poll(version: 2)
        #expect(version1 !== version2, "the dock kept its previously drawn version 1 image")
        #expect(pictureWrites.filter { $0 == pictureName }.count == 2)
        let reads = await client.requests(.agentAvatarRead)
        #expect(reads.compactMap { $0["agentIds"] as? [String] } == [[agentID], [agentID]])
    }

    @Test func homeAssemblerReceivesIdentityOrderBoardStatusAndSessionAttribution() async throws {
        let client = FleetSurfaceClient()
        let rows = try await AgentFleetAvatarLoader(client: client).fetch().map(\.agent)
        #expect(rows.map(\.agentId) == ["running", "stopped", "unknown"])
        #expect(rows.map(\.state) == [.running, .notRunning, .unknown])
        let asks = try await client.pendingAsks().asks
        let assembled = HomeFleetAssembler.assemble(rows: rows, pendingAsks: asks,
            order: nil, filter: FleetFilter(), face: { _ in nil })
        #expect(Set(assembled.dockItems.map(\.agentID)) == ["running", "stopped", "unknown"])
        #expect(rows.first { $0.agentId == "running" }?.board?.statusState == "blocked")
        let running = try #require(assembled.dockItems.first { $0.agentID == "running" })
        #expect(running.waitingCount == asks.filter { $0.askerSessionID == "sess_a1" }.count)
        for id in ["stopped", "unknown"] {
            #expect(assembled.filterRows.first { $0.agentID == id }?.harness == nil)
            #expect(assembled.dockItems.first { $0.agentID == id }?.waitingCount == 0)
        }
    }

    /// Each poll lists every approval card in the bell's list and counts each
    /// on the bell: the card naming a listed agent, which that agent's page
    /// also shows, one naming an agent not in the fleet, and one naming no
    /// agent.
    @Test func homeCoordinatorListsEveryApprovalCardBehindTheBell() async throws {
        let cards = [
            try ElicitationRecord(wire: ConsentFixture.record(id: "card-running", head: "running")),
            try ElicitationRecord(wire: ConsentFixture.record(id: "card-gone", head: "gone")),
            try ElicitationRecord(wire: ConsentFixture.record(id: "card-none", head: nil)),
        ]
        let list = AttentionModel(
            defaults: try #require(UserDefaults(suiteName: "attention-\(UUID().uuidString)")))
        let coordinator = HomeShellLiveCoordinator(
            client: FleetSurfaceClient(), attention: { ([], cards) }, attentionList: list, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        #expect(Set(list.approvals.map(\.id)) == Set(cards.map { "consent:" + $0.id }))
        #expect(list.badgeCount == 3)
    }

    /// An approval card the stores drop, as when the reader answers it,
    /// leaves the bell's list, its agent's page and the dock's badge at once,
    /// not at the next fleet poll.
    @Test func homeCoordinatorDropsASettledCardWithoutWaitingForAPoll() async throws {
        let waiting = WaitingRequests()
        waiting.cards = [
            try ElicitationRecord(wire: ConsentFixture.record(id: "card-running", head: "running")),
            try ElicitationRecord(wire: ConsentFixture.record(id: "card-none", head: nil)),
        ]
        let list = AttentionModel(
            defaults: try #require(UserDefaults(suiteName: "attention-\(UUID().uuidString)")))
        let coordinator = HomeShellLiveCoordinator(
            client: FleetSurfaceClient(), attention: { (waiting.asks, waiting.cards) }, attentionList: list,
            fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        let page = try #require(coordinator.boardController(for: "running") as? AgentBoardPageController)
        #expect(list.approvals.count == 2)
        #expect(page.source.needsYou?.isEmpty == false, "the agent's page didn't show its card")

        waiting.cards.removeAll { $0.elicitationID == "card-running" }
        let dropped = await WatchTestSupport.eventually {
            list.approvals.count == 1 && page.source.needsYou?.isEmpty != false
        }
        #expect(dropped, "the settled card stayed until the next fleet poll")
    }

    /// An agent without a running session still gets its agent page, which
    /// says so; its chat, which needs a session, says there is none to show.
    @Test func homeCoordinatorRetainsDockOnFailureAndSessionlessRowsKeepTheirPage() async throws {
        let client = FleetSurfaceClient()
        let coordinator = HomeShellLiveCoordinator(client: client, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        #expect(controller.focusedAgentID == "running")
        #expect(coordinator.fleetStaleSources.isEmpty)
        for id in ["stopped", "unknown"] {
            let board = coordinator.boardController(for: id)
            let chat = coordinator.chatController(for: id)
            #expect(board is AgentBoardPageController)
            #expect(!(chat is AlfonChatViewController))
            let shown = chat.view.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }.map(\.text)
            #expect(shown.first == "No chat to show")
        }
        await client.failNextIdentityReads()
        await coordinator.pollOnce()
        #expect(controller.focusedAgentID == "running")
        #expect(coordinator.fleetStaleSources == [.identity])
        #expect(await client.requests(.agentFleetIdentity).count == 2)
        #expect(await client.requests(.fleetStatus).count == 2)
        #expect(await client.requests(.agentFleetIdentity).last?["token"] as? String == "identity-1")
        #expect(await client.requests(.fleetStatus).last?["token"] as? String == "core-1")
    }
}
