import Foundation
import Intents
import SwiftUI
import Testing
import UIKit
import SubcChatAskSupport
import OSLog
import AvatarKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The home screen with two paired computers: each agent's board and chat are
/// read from the computer running it, and an agent that moves to the other
/// computer is read from its new one.
@MainActor
struct HomeSeveralComputersTests {
    @Test(arguments: ["kim", "unknown"])
    func aCallActivityStartsOnlyAKnownAgentCall(_ requestedID: String) async throws {
        let (studio, vm) = computers()
        let (coordinator, controller) = home(studio, vm)
        let link = PendingLink<String>()
        var calls: [String] = []
        coordinator.startActivityCall = { calls.append($0.session) }
        coordinator.watchAgentCalls(link)
        defer { coordinator.watchAgentCalls(nil) }

        let intent = INStartCallIntent(
            callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
            destinationType: .normal, contacts: [
                NotificationPicture.person(agentID: requestedID, agentName: "Old name", picture: nil),
                NotificationPicture.person(agentID: "ada", agentName: "Ada", picture: nil),
            ], callCapability: .audioCall)
        let activity = NSUserActivity(activityType: AgentCallActivity.type)
        let id = try #require(AgentCallActivity.agentID(from: activity) { _ in
            INInteraction(intent: intent, response: nil)
        })
        link.value = id
        controller.onVisibilityChanged?(true)

        #expect(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually { link.value == nil })
        if requestedID == "kim" {
            try #require(await WatchTestSupport.eventually { !calls.isEmpty })
            #expect(controller.focusedAgentID == "kim")
            #expect(calls == [kim])
        } else {
            #expect(calls.isEmpty)
        }
    }

    /// The call button goes by what the computer last said until it says so again, and a tap in between still calls.
    @Test func aFonsoThatCouldBeCalledKeepsItsCallButtonWhileItsChatOpens() async throws {
        let suite = "callable-fonsos-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!CallableFonsos(defaults: defaults).offers("kim", answer: nil))
        #expect(CallableFonsos(defaults: defaults).offers("kim", answer: true))

        let (studio, vm) = computers()
        let (coordinator, controller) = home(studio, vm, callableFonsos: CallableFonsos(defaults: defaults))
        var calls: [String] = []
        coordinator.startActivityCall = { calls.append($0.session) }
        controller.onVisibilityChanged?(true)
        #expect(await coordinator.pollOnce())
        #expect(coordinator.offersCall(with: "kim") && !coordinator.offersCall(with: "ada"))

        _ = controller.openChat("kim")
        let chat = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        #expect(chat.computerTakesCalls == nil && coordinator.offersCall(with: "kim"))
        coordinator.call("kim")
        try #require(await WatchTestSupport.eventually { !calls.isEmpty })
        #expect(calls == [kim])

        let opened = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        opened.computerOffersCallToken = true
        #expect(coordinator.offersCall(with: "kim"))
        opened.sessionStop.onMessageTool?("respond")
        #expect(!coordinator.offersCall(with: "kim"))
        #expect(!CallableFonsos(defaults: defaults).offers("kim", answer: nil), "the new answer counts from now on")
        opened.sessionStop.onMessageTool?("say")
        #expect(coordinator.offersCall(with: "kim") && CallableFonsos(defaults: defaults).offers("kim", answer: nil))
    }

    @Test func departedAgentsReleaseTheirDetachedPageControllers() async throws {
        let computer = ReadTestComputer("old")
        let coordinator = HomeShellLiveCoordinator(client: computer, fleetCache: nil)
        let pad = PadShellViewController(pageProvider: coordinator, attention: AttentionModel(), openAsk: { _ in })
        coordinator.attach(to: pad)
        pad.loadViewIfNeeded()
        #expect(await coordinator.pollOnce())
        #expect(pad.focusedAgentID == "old")
        weak var board = coordinator.boardController(for: "old")
        weak var details = coordinator.detailsController(for: "old")
        try #require(board != nil && details != nil)

        await computer.rename("new")
        #expect(await coordinator.pollOnce())
        #expect(pad.focusedAgentID == "new")
        #expect(board == nil && details == nil, "departed, detached pages are still retained")
    }

    @Test(arguments: [false, true])
    func aDetachedPageRestoresTheSameCachedCreature(showDetails: Bool) async throws {
        try await withCreaturePage(showDetails: showDetails) { fixture in
            let sharpCreature = try #require(fixture.drawnCreature)

            fixture.focus(1)
            try #require(fixture.isDetached)
            #expect(fixture.pageCreature === sharpCreature, "a dock neighbour keeps its page-size creature")
            fixture.focus(2)
            try #require(await WatchTestSupport.eventually { fixture.pageCreature === fixture.dockCreature })
            #expect(fixture.drawnCreature === fixture.dockCreature, "the detached page must release the large picture")
            await WatchTestSupport.settle()

            // The picture can return to the source while the page is still detached.
            fixture.focus(1)
            try #require(await WatchTestSupport.eventually { fixture.pageCreature === sharpCreature })
            try #require(fixture.isDetached)
            await WatchTestSupport.settle()
            fixture.focus(0)
            try #require(fixture.page.parent === fixture.home, "the same cached controller must remount")
            #expect(await WatchTestSupport.eventually {
                fixture.page.view.layoutIfNeeded()
                return fixture.drawnCreature === sharpCreature
            }, "the returned page still shows the stretched dock picture")
        }
    }

    @Test(arguments: [false, true])
    func aCreaturePictureChangeDoesNotPreparePageRows(showDetails: Bool) async throws {
        try await withCreaturePage(showDetails: showDetails) { fixture in
            let anchor = try #require(fixture.anchor)
            let sharpCreature = try #require(anchor.image)
            let frame = anchor.frame
            let snapshots = fixture.page.snapshotsApplied
            fixture.page.source.setPageCreatures(board: nil, details: nil)
            fixture.page.refresh()
            #expect(fixture.page.preparationSettled, "a new picture must not start row preparation")
            #expect(anchor.image === fixture.dockCreature)

            fixture.page.source.setPageCreatures(board: showDetails ? nil : sharpCreature,
                                                 details: showDetails ? sharpCreature : nil)
            try #require(await WatchTestSupport.eventually { anchor.image === sharpCreature })
            #expect(fixture.page.preparationSettled)
            #expect(fixture.page.snapshotsApplied == snapshots)
            #expect(anchor.frame == frame)
        }
    }

    @Test(arguments: [false, true])
    func detachedPageDoesNotRetainTheReleasedRaster(showDetails: Bool) async throws {
        try await withCreaturePage(showDetails: showDetails) { fixture in
            weak var raster = fixture.drawnCreature
            try #require(raster != nil)

            fixture.focus(1)
            try #require(fixture.isDetached)
            fixture.focus(2)
            try #require(await WatchTestSupport.eventually { fixture.pageCreature === fixture.dockCreature })
            #expect(fixture.drawnCreature === fixture.dockCreature)
            fixture.resources.removeAll()
            #expect(await WatchTestSupport.eventually { raster == nil }, "the retained page still pins the raster")
        }
    }

    private func withCreaturePage(
        showDetails: Bool, exercise: (HomeCreatureTestFixture) async throws -> Void
    ) async throws {
        let ids = ["ada", "kim", "sam"]
        let genome = try String(contentsOf: TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v1/wild-port-0007.hex"), encoding: .utf8)
        let computer = HomeProfileComputer(base: HostedComputer(id: "creatures", agents: ids, running: [:]), genome: genome)
        let resources = AvatarRenderResources(notificationCenter: NotificationCenter())
        let coordinator = HomeShellLiveCoordinator(client: computer, fleetCache: nil,
                                                   avatarRenderer: AvatarRenderer(resources: resources))
        let home = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: home)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            coordinator.stopPolling()
            coordinator.stopWatches()
            coordinator.releaseToasts()
        }
        try #require(await coordinator.pollOnce())
        home.view.layoutIfNeeded()

        home.dock.focus(index: 0, animated: false, notify: true)
        let agent = try #require(home.focusedAgentID)
        let page: any HomeCreatureTestPage
        if showDetails {
            home.openDetails(agent)
            page = try #require(coordinator.detailsController(for: agent) as? AgentDetailsPageController)
        } else {
            page = try #require(coordinator.boardController(for: agent) as? AgentBoardPageController)
        }
        let dockCreature = try #require(page.source.creature)
        let fixture = HomeCreatureTestFixture(home: home, page: page, role: showDetails ? .details : .board,
                                             dockCreature: dockCreature, resources: resources)
        try #require(await WatchTestSupport.eventually {
            home.view.layoutIfNeeded()
            page.view.layoutIfNeeded()
            let image = fixture.drawnCreature
            return page.parent === home && page.preparationSettled && image != nil
                && image !== dockCreature && image === fixture.pageCreature
        }, "the page did not initially draw its page-size creature")
        try await exercise(fixture)
    }

    @Test func aDisplayScaleChangeRefreshesFacesWithoutFleetChanges() async {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        var scale: CGFloat = 2
        let coordinator = HomeShellLiveCoordinator(client: studio, fleetCache: nil, displayScale: { scale })
        #expect(await coordinator.pollOnce())
        let adoptions = coordinator.fleetAdoptionCount
        let indexed = coordinator.faceIndexRowVisits
        #expect(adoptions == 1)
        #expect(indexed == 1)
        #expect(await coordinator.pollOnce())
        #expect(coordinator.fleetAdoptionCount == adoptions)

        scale = 3
        #expect(await coordinator.pollOnce())
        #expect(coordinator.fleetAdoptionCount == adoptions + 1)
        #expect(coordinator.faceIndexRowVisits == indexed + 1)
        #expect(await coordinator.pollOnce())
        #expect(coordinator.fleetAdoptionCount == adoptions + 1)
        #expect(coordinator.faceIndexRowVisits == indexed + 1)
    }

    @Test func aMessageQueuedAfterFleetAdoptionUsesTheVerifiedDestination() async throws {
        let (studio, vm) = computers()
        await vm.serveHead(of: "kim")
        let rig = SendingRig()
        let destination = PretendSendingComputer(vm.id)
        destination.comes()
        rig.computers.follow([rig.studio, destination])
        let (coordinator, controller) = home(studio, vm, outbox: rig.driver)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); coordinator.releaseToasts() }
        try #require(await coordinator.pollOnce())

        let letter = SendingRig.letter("queued after adoption", to: "kim")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))

        let operation = "session.enqueue_user_message"
        try #require(await rig.eventually { destination.asked(operation).count == 1 })
        let request = try #require(destination.asked(operation).first)
        #expect(request["session"] as? String == kim && request["text"] as? String == letter.text)
        #expect(rig.studio.asked(operation).isEmpty)
        withExtendedLifetime(controller) {}
    }

    /// Opt-in fixture for a Time Profiler recording, not a timing assertion.
    @Test func profileFortyAgentsAndOneHundredFiftyAsks() async throws {
        guard ProcessInfo.processInfo.environment["ALFONSO_HOME_PROFILE"] == "1" else { return }
        let ids = (0..<40).map { "profile-\($0)" }
        let sessions = Dictionary(uniqueKeysWithValues: ids.map { ($0, "ses_\($0)") })
        let genome = try String(contentsOf: TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v1/wild-port-0007.hex"), encoding: .utf8)
        let computer = HomeProfileComputer(base: HostedComputer(id: "profile", agents: ids, running: sessions), genome: genome)
        let asks = try (0..<150).map { index in
            try JSONDecoder().decode(AskRequest.self, from: FleetTestReplies.data([
                "requestID": "profile-ask-\(index)", "askerSessionID": sessions[ids[index % 40]]!,
                "question": "Which next step for this work?", "askedAt": index,
                "blocking": index % 5 == 0,
            ]))
        }
        let pictures = FileManager.default.temporaryDirectory.appendingPathComponent("home-profile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: pictures) }
        let coordinator = HomeShellLiveCoordinator(client: computer, attention: { (asks, []) },
            notificationPictures: NotificationPictureWriter(folder: pictures), fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); coordinator.releaseToasts() }
        await coordinator.pollOnce()
        for id in ids { _ = coordinator.boardController(for: id) }
        for _ in 0..<22 { await coordinator.pollOnce() }
        coordinator.setSceneState(.foregroundInactive)
        #expect(await WatchTestSupport.eventually { await computer.opened })
        let log = OSLog(subsystem: "io.cortexkit.alfonso.profile", category: .pointsOfInterest)
        try await Task.sleep(for: .seconds(10))
        for index in 0..<6 {
            let signpost = OSSignpostID(log: log)
            print("HOME_PROFILE poll \(index) begin \(Date().timeIntervalSince1970)")
            os_signpost(.begin, log: log, name: "HomePoll", signpostID: signpost)
            await coordinator.pollOnce()
            os_signpost(.end, log: log, name: "HomePoll", signpostID: signpost)
            print("HOME_PROFILE poll \(index) end \(Date().timeIntervalSince1970)")
            try await Task.sleep(for: .seconds(5))
        }
        for index in 0..<6 {
            let signpost = OSSignpostID(log: log)
            print("HOME_PROFILE notice \(index) begin \(Date().timeIntervalSince1970)")
            os_signpost(.begin, log: log, name: "HomeNotice", signpostID: signpost)
            await computer.send(index: index)
            try await Task.sleep(for: .milliseconds(500))
            os_signpost(.end, log: log, name: "HomeNotice", signpostID: signpost)
            print("HOME_PROFILE notice \(index) end \(Date().timeIntervalSince1970)")
            try await Task.sleep(for: .seconds(2))
        }
    }

    @Test func anUnchangedPollDoesNotAdoptTheFleetAgain() async {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        let coordinator = HomeShellLiveCoordinator(client: studio, fleetCache: nil)
        #expect(await coordinator.pollOnce())
        let first = coordinator.fleetAdoptionCount
        #expect(first == 1)
        #expect(await coordinator.pollOnce())
        #expect(coordinator.fleetAdoptionCount == first)
    }

    @Test func faceLookupsDoNotRescanTheFleet() async {
        let ids = (0..<40).map { "face-\($0)" }
        let studio = HostedComputer(id: "studio", agents: ids,
            running: Dictionary(uniqueKeysWithValues: ids.map { ($0, "ses_\($0)") }))
        let coordinator = HomeShellLiveCoordinator(client: studio, fleetCache: nil)
        await coordinator.pollOnce()
        let indexed = coordinator.faceIndexRowVisits
        #expect(indexed == ids.count)
        for id in ids {
            _ = coordinator.boardController(for: id)
            _ = coordinator.detailsController(for: id)
        }
        #expect(coordinator.faceIndexRowVisits == indexed)
        await coordinator.pollOnce()
        #expect(coordinator.faceIndexRowVisits == indexed)
    }

    @Test func aChangedApprovalWithTheSameIDRefreshesItsNote() async throws {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        func card(_ prompt: String) throws -> ElicitationRecord {
            var wire = ConsentFixture.record(id: "same-card", head: "ada")
            wire["prompt"] = prompt
            wire["expiresAtMs"] = Int64(Date().timeIntervalSince1970 * 1_000) + 3_600_000
            return try ElicitationRecord(wire: wire)
        }
        var cards = [try card("First question")]
        let coordinator = HomeShellLiveCoordinator(client: studio, attention: { ([], cards) }, fleetCache: nil)
        await coordinator.pollOnce()
        cards = [try card("Changed question")]
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.approvals.first?.question == "Changed question")
        let page = try #require(coordinator.boardController(for: "ada") as? AgentBoardPageController)
        #expect(page.source.needsYou?.first?.question == "Changed question")
    }

    /// Sessions unique to each run, so a chat never opens on a conversation
    /// another test left in the phone's conversation cache.
    private let ada = "ses_ada_\(UUID().uuidString)"
    private let kim = "ses_kim_\(UUID().uuidString)"

    /// Two computers that both list Ada and Kim. The studio runs Ada, the
    /// virtual machine runs Kim.
    private func computers() -> (studio: HostedComputer, vm: HostedComputer) {
        (HostedComputer(id: "studio", agents: ["ada", "kim"], running: ["ada": ada]),
         HostedComputer(id: "vm", agents: ["ada", "kim"], running: ["kim": kim]))
    }

    @Test func theTitleTapUsesTheFocusedAgentsPullDetailsRouteBeforeItsChatMounts() async throws {
        let (studio, vm) = computers()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var routes: [DetailsRoute] = []
        let coordinator = HomeShellLiveCoordinator(
            client: studio, fleetClients: [studio, vm], pushDetails: { routes.append($0) },
            boardSnapshots: BoardSnapshotStore(directory: directory), fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        controller.view.layoutIfNeeded()
        coordinator.attach(to: controller)
        defer {
            coordinator.stopPolling()
            coordinator.stopWatches()
            coordinator.releaseToasts()
        }
        await coordinator.pollOnce()
        for (agentID, computer, session, name) in [("ada", "studio", ada, "Ada"), ("kim", "vm", kim, "Kim")] {
            // Focus changes before the deferred chat mount; the title must not
            // open the previous agent's session in that interval.
            controller.openBoard(agentID)
            routes.removeAll()
            controller.agentTitleButton.sendActions(for: .touchUpInside)
            let tapped = try #require(routes.first)
            #expect(routes.count == 1)
            #expect(tapped.computerKey == computer)
            #expect(tapped.session == session)
            #expect(tapped.harness == "opencode")
            #expect(tapped.agentName == name)
            #expect(tapped.agentID == agentID)
            #expect(tapped.requestedTab == nil)
            let chat = try #require(coordinator.chatController(for: agentID) as? AlfonChatViewController)
            controller.revealChat(animated: false)
            controller.agentTitleButton.sendActions(for: .touchUpInside)
            chat.openAgentDetails?()
            #expect(routes == [tapped, tapped, tapped], "the title and the chat pull opened different details")
            chat.openAgentContext?()
            var context = tapped
            context.requestedTab = .context
            #expect(routes.last == context)
        }
    }

    @Test func theSameCardNumberOnAnotherComputerNeverOpensInThisChat() async throws {
        let (studio, vm) = computers()
        var wire = try SpendingMediaCardTestsHelpers.served(.ruleAsk)
        var scope = try #require(wire["scope"] as? [String: Any])
        scope["agent_id"] = "kim"
        wire["scope"] = scope
        func card(_ computer: Int) throws -> ElicitationRecord {
            var record = try ElicitationRecord(wire: wire)
            record.computer = computer
            try #require(record.spendingMedia?.agentID == "kim")
            return record
        }
        var cards = [try card(0), try card(1)]
        var routes: [ElicitationRoute] = []
        await vm.linkApproval("el_1", agent: "kim")
        let lookup = SecretTestGate()
        await vm.holdRoute(until: lookup)
        defer { Task { await lookup.release() } }
        let coordinator = HomeShellLiveCoordinator(client: studio, fleetClients: [studio, vm],
            pushConsent: { routes.append($0) }, attention: { ([], cards) }, routeRegistry: SessionRouteRegistry(), fleetCache: nil,
            now: { Date(timeIntervalSince1970: 10) })
        coordinator.setSceneState(.foregroundActive)
        defer { coordinator.setSceneState(.background) }
        await coordinator.pollOnce()
        let loaded = await WatchTestSupport.eventually {
            (coordinator.chatController(for: "kim") as? AlfonChatViewController)?.chatApprovals.count == 1
        }
        try #require(loaded)
        // The feed can fill before Home knows who runs the chat. The route
        // reply replaces that provisional controller, even on the same computer.
        let provisional = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        let first = try #require(provisional.chatApprovals.first)
        await lookup.release()
        try #require(await WatchTestSupport.eventually {
            let current = coordinator.chatController(for: "kim") as? AlfonChatViewController
            return current?.sessionRoute == .occipital && current?.sessionRunner == "broca" && current?.chatApprovals.count == 1
        })
        #expect(!provisional.routeIsActive)
        provisional.openChatApproval?(first)
        await provisional.approvalOpen?.value
        #expect(routes.isEmpty)
        let chat = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { chat }) { _, _ in
            try #require(await WatchTestSupport.eventually { chat.chatPageAppeared })
            let tap = try #require(chat.chatApprovals.first)
            chat.openChatApproval?(tap)
            await chat.approvalOpen?.value
            #expect(routes == [ElicitationRoute(elicitationID: "el_1", verifiedComputerID: "vm")])
            cards.removeLast()
            chat.openChatApproval?(tap)
            await chat.approvalOpen?.value
            #expect(routes.count == 1)
            await coordinator.pollOnce()
            #expect(chat.chatApprovals.isEmpty)
            cards.append(try card(1))
            await coordinator.pollOnce()
            try #require(await WatchTestSupport.eventually { chat.chatApprovals.count == 1 })
            await vm.setAnswering(false)
            await coordinator.pollOnce()
            #expect(chat.chatApprovals.isEmpty)
            chat.openChatApproval?(tap)
            await chat.approvalOpen?.value
            #expect(routes.count == 1)
        }

        // Replay the captured destination against two isolated clients. With
        // no cached record, the page must fetch the card from the right one.
        let destination = try #require(routes.first)
        let firstClient = ConfigConsentClient(computerID: studio.id)
        let secondClient = ConfigConsentClient(computerID: vm.id)
        let filedAt = SpendingMediaCardTestsHelpers.filedAt
        let store = ElicitationStore(clients: [firstClient, secondClient], now: { filedAt })
        let reply = try JSONSerialization.data(withJSONObject: ["result": wire])
        await secondClient.script(.consentGet, .body(reply))
        await secondClient.script(.consentGet, .body(reply))
        let page = ElicitationScreen(elicitationID: destination.elicitationID, store: store,
            verifiedComputerID: destination.verifiedComputerID, clock: { filedAt })
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return page.view.subviews.contains { $0 is ApprovalPageView && !$0.bounds.isEmpty }
                    && store.desk.showing.page?.id == destination.elicitationID
            })
            let expected = try card(1)
            #expect(store.desk.open == store.deskRequest(for: expected))
            let isOrdinary = if case .consent? = store.desk.showing.page?.what?.kind { true } else { false }
            #expect(isOrdinary)
            #expect(store.record(id: destination.elicitationID, verifiedComputerID: destination.verifiedComputerID) == expected)
            #expect(expected.spendingMedia?.output == "one 10-second video")
            #expect(await firstClient.calls(.consentGet).isEmpty)
            // The route reads the kind first; the shared page checks it again before taking an answer.
            try #require(await WatchTestSupport.eventually { await secondClient.calls(.consentGet).count >= 2 })
            #expect(await secondClient.calls(.consentGet).map { $0["elicitationId"] as? String } == ["el_1", "el_1"])
            #expect(await firstClient.calls(.consentAnswer).isEmpty)
            #expect(await secondClient.calls(.consentAnswer).isEmpty)
        }
    }

    @Test func aPeerWakeOpensOnItsChatsComputer() async throws {
        let (studio, vm) = computers()
        var routes: [PeerThreadRoute] = []
        let coordinator = HomeShellLiveCoordinator(client: studio, fleetClients: [studio, vm],
            pushPeerThread: { routes.append($0) }, fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()

        let chat = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        let wake = ReceivedPeerMessage(id: "pm_example",
            sender: .init(id: "ada", displayName: nil), recipient: .init(id: "kim", displayName: nil),
            arrivedAt: 1_000, excerpt: "A message for Kim")
        chat.linkScope.openPeerThread?(wake)

        let route = try #require(routes.first)
        #expect(routes.count == 1)
        #expect(route.computerKey == "vm")
        #expect(route.agentID == "kim" && route.otherAgentID == "ada")
        #expect(route.agentName == "Kim" && route.messageID == "pm_example")
    }

    /// Optional review images use the real chat page, with an offline fleet.
    /// The test runner passes TEST_RUNNER_MOCK_RENDER_DIR as MOCK_RENDER_DIR.
    @Test func renderTheTitleCapsuleOnChatAndASectionInBothAppearances() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (studio, vm) = computers()
        let (coordinator, controller) = home(studio, vm)
        defer {
            coordinator.stopPolling()
            coordinator.stopWatches()
            coordinator.releaseToasts()
        }
        await coordinator.pollOnce()
        controller.openBoard("ada")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setAttention(count: 2, showsBell: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            for (example, name) in [("short", "CORAL"), ("long", "An agent with a very long name"), ("section", "Rooms")] {
                controller.show(.alfonsos)
                controller.setFleet([
                    DockItem(agentID: "ada", displayName: name, avatar: nil, waitingCount: 0, isBlocking: false),
                ], focusedID: "ada", mainAgentID: "ada")
                window.layoutIfNeeded()
                controller.revealChat(animated: false)
                if example == "section" {
                    controller.makeSectionPage = { section in
                        guard section == .rooms else { return nil }
                        return UIHostingController(rootView: Text("No rooms yet").foregroundStyle(.secondary))
                    }
                    controller.show(.rooms)
                }
                try await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(data.count > 10_000)
                let url = directory.appendingPathComponent("title-capsule-\(example)-\(style == .dark ? "dark" : "light").png")
                try data.write(to: url, options: .atomic)
                print("title capsule render: \(url.path)")
            }
        }
    }

    @Test func noChatExplainsAnEndAndUpdatesWhenTheAgentMoves() async throws {
        let (coordinator, home, computer) = await endedChatHome()
        try #require(await coordinator.pollOnce())
        #expect(home.openChat("ada") == nil)
        let pane = coordinator.chatController(for: "ada")
        expectNoChat(pane, state: "Not running · ended 2h ago")

        await computer.release("ada", reason: "moved", atMs: ReleasedHereSamples.atMs)
        try #require(await coordinator.pollOnce())
        #expect(coordinator.chatController(for: "ada") === pane)
        expectNoChat(pane, state: "Moved to another computer · 2h ago")
        #expect(await computer.transcriptReads.isEmpty)
    }

    @Test func noChatNamesTheHolderAndTheMountedPaneBecomesAChat() async throws {
        let (coordinator, home, vm) = unknownChatHome()
        try #require(await coordinator.pollOnce())
        expectNoChat(coordinator.chatController(for: "kim"), state: "Location unknown")
        await vm.claim("kim")
        try #require(await coordinator.pollOnce())
        #expect(home.openChat("kim") == nil)
        let pane = coordinator.chatController(for: "kim")
        #expect(pane.parent === home)
        expectNoChat(pane, state: "On Test VM · status unknown")
        // A request of it still has its name.
        #expect(AgentCreatureDirectory.shared.namesByAgentID["kim"] == "Kim")

        let session = "ses_no_chat_\(UUID().uuidString)"
        await vm.start("kim", session: session)
        try #require(await coordinator.pollOnce())
        let chat = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        #expect(chat.session == session)
        #expect(chat.parent === home)
        // With the chat page showing, the pane stays on screen above the chat
        // until the chat has drawn what it holds.
        #expect(await ChatScreenSupport.eventually(seconds: 8) { pane.parent == nil },
                "the pane stayed after the chat drew")
    }

    @Test func noFleetRowKeepsTheBareChatPlaceholder() async throws {
        let session = "ses_no_fleet_row_\(UUID().uuidString)"
        let computer = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": session])
        let (coordinator, _) = home([computer])
        let pane = coordinator.chatController(for: "ada")
        let labels = pane.view.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
        #expect(labels.map(\.text) == ["Chat"])
        #expect(labels.map(\.accessibilityLabel) == ["Chat"])

        try #require(await coordinator.pollOnce())
        let chat = try #require(coordinator.chatController(for: "ada") as? AlfonChatViewController)
        #expect(chat.session == session)
    }

    @Test func renderNoChatPanes() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["NO_CHAT_PANE_RENDER_DIR"] ?? environment["TEST_RUNNER_NO_CHAT_PANE_RENDER_DIR"],
              !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let (ended, endedHome, _) = await endedChatHome()
        try #require(await ended.pollOnce())
        try captureChatPane(endedHome, agentID: "ada", at: directory.appendingPathComponent("not-running-light.png"))

        let (unknown, unknownHome, vm) = unknownChatHome()
        await vm.claim("kim")
        try #require(await unknown.pollOnce())
        try captureChatPane(unknownHome, agentID: "kim", at: directory.appendingPathComponent("status-unknown-light.png"))
    }

    @Test func aMovedAgentOpensItsDirectoryHeadOnTheNewHolder() async throws {
        let id = "agent_0000000000000101"
        let previous = HostedComputer(id: "directory-move-source", agents: [id], running: [id: "old-chat"])
        let holder = HostedComputer(id: "directory-move-holder", agents: [id], running: [:])
        await holder.serveDirectoryChats(.success(try directoryChatsSample("sessions-open.json")),
                                         agent: id, runners: ["broca-live": "broca"])
        let (coordinator, home) = home([previous, holder], names: ["Source", "Destination"])
        try #require(await coordinator.pollOnce())
        let original = try #require(home.openChat(id))
        #expect(original.session == "old-chat")

        await previous.stop(id)
        await holder.claim(id)
        try #require(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually {
            let chat = coordinator.chatController(for: id) as? AlfonChatViewController
            return chat?.sessionRoute == .occipital && chat?.sessionRunner == "broca"
        })
        let chat = try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
        #expect(chat.session == "broca-live")
        #expect(chat.harness == "broca")
        #expect(chat.computerName == "Destination")
        #expect(chat.sessionRunner == "broca")
        #expect(chat.parent === home)
        #expect(original.parent == nil)
        await chat.refreshWhileHidden()
        #expect(await holder.waitForTranscriptRead(of: "broca-live"))
        #expect(await !previous.transcriptReads.contains("broca-live"))
        #expect(await previous.directoryChatRequests.isEmpty)
        let requests = await holder.directoryChatRequests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(Set(request.keys) == ["agent_id", "open", "limit"])
        #expect(request["agent_id"] as? String == id)
        #expect(request["open"] as? Bool == true)
        #expect(request["limit"] as? Int == 20)

        await holder.start(id, session: "new-fleet-chat")
        try #require(await coordinator.pollOnce())
        let fleetChat = try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
        #expect(fleetChat.session == "new-fleet-chat")
        #expect(fleetChat.parent === home)
        #expect(await holder.directoryChatRequests.count == 1)
    }

    @Test func delegatedDirectoryRowsDoNotOpenAChat() async throws {
        let id = "agent_0000000000000101"
        let holder = HostedComputer(id: "directory-delegated", agents: [id], running: [:])
        await holder.claim(id)
        await holder.serveDirectoryChats(.success(try directoryChatsSample("sessions-delegated.json")), agent: id)
        let (coordinator, home) = home([holder], names: ["Destination"])
        try #require(await coordinator.pollOnce())
        let pane = coordinator.chatController(for: id)
        try #require(await WatchTestSupport.eventually { coordinator.directoryChatLookupCount == 0 })
        #expect(await holder.directoryChatRequests.count == 1)
        #expect(coordinator.chatController(for: id) === pane)
        try #require(await WatchTestSupport.eventually { pane.parent === home })
        expectNoChat(pane, state: "On Destination · status unknown")
    }

    @Test func newestOfTwoOpenHeadsWinsAndLogsOnce() async throws {
        let id = "agent_0000000000000301"
        let holder = HostedComputer(id: "directory-two-heads", agents: [id], running: [:])
        await holder.claim(id)
        await holder.serveDirectoryChats(.success(try directoryChatsSample("sessions-head-runners.json")), agent: id)
        let (coordinator, home) = home([holder], names: ["Destination"])
        var loggedCounts: [Int] = []
        coordinator.logMultipleHeadChats = { loggedCounts.append($0) }
        try #require(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually {
            home.children.contains { ($0 as? AlfonChatViewController)?.session == "head-core-plugin" }
        })
        let chat = try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
        #expect(chat.session == "head-core-plugin")
        #expect(chat.harness == "opencode")
        #expect(chat.parent === home)
        try #require(await coordinator.pollOnce())
        #expect(loggedCounts == [2])
        #expect(await holder.directoryChatRequests.count == 1)
    }

    @Test(arguments: [false, true])
    func anEmptyOrRefusedDirectoryReadKeepsTheEmptyPane(refused: Bool) async throws {
        let id = "agent_0000000000000101"
        let holder = HostedComputer(id: "directory-no-head-\(refused)", agents: [id], running: [:])
        await holder.claim(id)
        if refused {
            await holder.serveDirectoryChats(.failure(ManagementCallError(message: "refused", code: "forbidden")),
                                             agent: id)
        }
        let (coordinator, home) = home([holder], names: ["Destination"])
        try #require(await coordinator.pollOnce())
        let pane = coordinator.chatController(for: id)
        try #require(await WatchTestSupport.eventually { coordinator.directoryChatLookupCount == 0 })
        #expect(await holder.directoryChatRequests.count == 1)
        #expect(coordinator.chatController(for: id) === pane)
        try #require(await WatchTestSupport.eventually { pane.parent === home })
        expectNoChat(pane, state: "On Destination · status unknown")

        await holder.serveDirectoryChats(.success(try directoryChatsSample("sessions-open.json")), agent: id)
        try #require(await coordinator.pollOnce())
        #expect(await holder.directoryChatRequests.count == 1)
        await holder.start(id, session: "brief-fleet-chat")
        try #require(await coordinator.pollOnce())
        await holder.stop(id)
        try #require(await coordinator.pollOnce())
        if refused {
            try #require(await WatchTestSupport.eventually {
                (coordinator.chatController(for: id) as? AlfonChatViewController)?.session == "broca-live"
            })
            #expect(await holder.directoryChatRequests.count == 2)
        } else {
            #expect(coordinator.directoryChatLookupCount == 0)
            #expect(await holder.directoryChatRequests.count == 1)
            expectNoChat(coordinator.chatController(for: id), state: "On Destination · status unknown")
        }
    }

    @Test func aResidenceSessionSkipsTheDirectoryList() async throws {
        let id = "agent_0000000000000101"
        let holder = HostedComputer(id: "directory-fleet-first", agents: [id], running: [id: "fleet-chat"])
        await holder.serveDirectoryChats(.success(try directoryChatsSample("sessions-open.json")), agent: id)
        let (coordinator, home) = home([holder])
        try #require(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually {
            home.children.contains { ($0 as? AlfonChatViewController)?.session == "fleet-chat" }
        })
        let chat = try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
        #expect(chat.session == "fleet-chat")
        #expect(chat.parent === home)
        #expect(coordinator.directoryChatLookupCount == 0)
        #expect(await holder.directoryChatRequests.isEmpty)
    }

    @Test func aHolderChangeForgetsTheDirectoryAnswerEvenWhenTheAgentReturns() async throws {
        let id = "agent_0000000000000101"
        let first = HostedComputer(id: "directory-return-first", agents: [id], running: [:])
        let second = HostedComputer(id: "directory-return-second", agents: [id], running: [:])
        await first.claim(id)
        await first.serveDirectoryChats(.success(try directoryChatsSample("sessions-open.json")), agent: id)
        let (coordinator, home) = home([first, second], names: ["First", "Second"])
        try #require(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually {
            (coordinator.chatController(for: id) as? AlfonChatViewController)?.session == "broca-live"
        })

        await first.unclaim(id)
        await second.claim(id)
        try #require(await coordinator.pollOnce())
        let empty = coordinator.chatController(for: id)
        try #require(await WatchTestSupport.eventually { coordinator.directoryChatLookupCount == 0 })
        #expect(await second.directoryChatRequests.count == 1)
        try #require(await WatchTestSupport.eventually { empty.parent === home })
        expectNoChat(empty, state: "On Second · status unknown")

        await first.serveDirectoryChats(.success(try directoryChatsSample("sessions-open.json", record: 1)), agent: id)
        await second.unclaim(id)
        await first.claim(id)
        try #require(await coordinator.pollOnce())
        try #require(await WatchTestSupport.eventually {
            (coordinator.chatController(for: id) as? AlfonChatViewController)?.session == "pi-session-001"
        })
        #expect(await first.directoryChatRequests.count == 2)
    }

    private func directoryChatsSample(_ name: String, record index: Int = 0) throws -> Data {
        let records = try EntorhinalSamples.records(EntorhinalSamples.sessions, name)
        try #require(records.indices.contains(index))
        return try EntorhinalSamples.served(records[index], method: FedOperation.agentSessions.rawValue)
    }

    private func endedChatHome() async -> (HomeShellLiveCoordinator, HomeViewController, HostedComputer) {
        let computer = HostedComputer(id: "studio", agents: ["ada"], running: [:])
        await computer.release("ada", reason: "registration_lost", atMs: ReleasedHereSamples.atMs)
        let (coordinator, controller) = home([computer], now: { ReleasedHereSamples.twoHoursLater })
        return (coordinator, controller, computer)
    }

    private func unknownChatHome() -> (HomeShellLiveCoordinator, HomeViewController, HostedComputer) {
        let studio = HostedComputer(id: "studio", agents: ["kim"], running: [:])
        let vm = HostedComputer(id: "vm", agents: ["kim"], running: [:])
        let (coordinator, controller) = home([studio, vm], names: ["Studio", "Test VM"])
        return (coordinator, controller, vm)
    }

    private func expectNoChat(_ pane: UIViewController, state: String) {
        let labels = pane.view.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
        #expect(labels.map(\.text) == ["No chat to show", state])
        #expect(labels.filter(\.isAccessibilityElement).map(\.accessibilityLabel) == ["No chat to show. \(state)"])
    }

    private func captureChatPane(_ home: HomeViewController, agentID: String, at url: URL) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        #expect(home.openChat(agentID) == nil)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try data.write(to: url, options: .atomic)
        print("no chat pane render: \(url.path)")
    }

    private func home(
        _ studio: HostedComputer, _ vm: HostedComputer,
        outbox: OutboxDriver = .scratch(), callableFonsos: CallableFonsos? = nil
    ) -> (HomeShellLiveCoordinator, HomeViewController) {
        home([studio, vm], outbox: outbox, callableFonsos: callableFonsos)
    }

    /// The home screen over `computers`, named `names` in the same order.
    /// `asksStale` stands in for the ask engine's failing asks lists.
    private func home(
        _ computers: [HostedComputer], names: [String] = [], now: @escaping @Sendable () -> Date = { Date() },
        asksStale: @escaping @MainActor () -> [Int: Bool] = { [:] },
        outbox: OutboxDriver = .scratch(),
        compositions: ChatCompositionCache = .shared, callableFonsos: CallableFonsos? = nil
    ) -> (HomeShellLiveCoordinator, HomeViewController) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("home-several-\(UUID().uuidString)", isDirectory: true)
        let coordinator = HomeShellLiveCoordinator(
            client: computers[0], fleetClients: computers, computerNames: names, asksStale: asksStale,
            boardSnapshots: BoardSnapshotStore(directory: directory), outbox: outbox, compositions: compositions,
            fleetCache: nil, now: now, callableFonsos: callableFonsos)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        return (coordinator, controller)
    }

    /// Each computer is asked for the versions of the boards it runs, and a
    /// changed board is read from the computer running its agent.
    @Test func boardsAreCheckedAndReadOnTheComputerRunningThem() async throws {
        let (studio, vm) = computers()
        let (coordinator, controller) = home(studio, vm)
        await coordinator.pollOnce()
        let focus = try #require(controller.focusedAgentID)
        let visible = try #require(coordinator.boardController(for: focus) as? AgentBoardPageController)
        // This controller isn't in a window. Start the page's own poll just as
        // it would start on screen, so the background pass can leave it alone.
        visible.source.setPolling(true)
        defer { visible.source.setPolling(false) }
        try #require(await WatchTestSupport.eventually { visible.source.board?.heldVersion != nil })
        let previousStudioReads = await studio.stateReads.count
        let previousVMReads = await vm.stateReads.count
        await coordinator.refreshBoardsInBackground()

        #expect(await studio.versionChecks == [["ada"]])
        #expect(await vm.versionChecks == [["kim"]])
        // The focused agent's page reads its own board, so only the other
        // agent's changed board is read here, from its computer.
        let other = focus == "ada" ? "kim" : "ada"
        let reads = await Array(studio.stateReads.dropFirst(previousStudioReads))
            + Array(vm.stateReads.dropFirst(previousVMReads))
        #expect(reads == [other])
        #expect(await studio.stateReads.allSatisfy { $0 == "ada" })
        #expect(await vm.stateReads.allSatisfy { $0 == "kim" })
    }

    /// The Fonso's chat once the computer has said which runner serves it. The
    /// one that stands there until then reads nothing.
    private func routedChat(of agentID: String, _ coordinator: HomeShellLiveCoordinator) async -> AlfonChatViewController? {
        func chat() -> AlfonChatViewController? { coordinator.chatController(for: agentID) as? AlfonChatViewController }
        guard await WatchTestSupport.eventually({ chat()?.sessionRoute != nil }) else { return nil }
        return chat()
    }

    /// An agent's chat reads its conversation from the computer running it.
    @Test func aChatReadsFromTheComputerRunningItsAgent() async throws {
        let (studio, vm) = computers()
        let (coordinator, _) = home(studio, vm)
        await coordinator.pollOnce()

        let chat = try #require(await routedChat(of: "kim", coordinator))
        chat.loadViewIfNeeded()
        await chat.refreshWhileHidden()
        #expect(await vm.waitForTranscriptRead(of: kim), "Kim's chat didn't read from the computer running Kim")
        let studioReadKim = await studio.transcriptReads.contains(kim)
        #expect(!studioReadKim, "the studio, which doesn't run Kim, was asked for Kim's chat")
    }

    /// Notes on a document that a computer refused go to the computer holding
    /// the Fonso now, which the last poll may not know yet.
    @Test func refusedNotesFindTheComputerTheirFonsoMovedTo() async throws {
        let (studio, vm) = computers()
        let (coordinator, _) = home(studio, vm)
        await coordinator.pollOnce()
        #expect(await coordinator.reviewHolder(of: "ada", refusedBy: "studio") == "studio")

        await studio.stop("ada")
        #expect(await coordinator.reviewHolder(of: "ada", refusedBy: "studio") == nil, "a computer nobody named was guessed")
        await vm.start("ada", session: ada)
        #expect(await coordinator.reviewHolder(of: "ada", refusedBy: "studio") == "vm")
    }

    /// When the agent the screen shows moves to the other computer, keeping
    /// its session id, its mounted chat is replaced by one that reads from
    /// the new computer, and its page reads its board from there too.
    @Test func aMovedAgentsChatIsBuiltAgainForItsNewComputer() async throws {
        let (studio, vm) = computers()
        let (coordinator, controller) = home(studio, vm)
        await coordinator.pollOnce()
        let moving = try #require(controller.focusedAgentID)
        let session = moving == "ada" ? ada : kim
        let old = try #require(controller.openChat(moving))
        #expect(controller.children.contains { $0 === old }, "the focused agent's chat wasn't mounted")

        // The agent moves: the computer that ran it lets it go, and the
        // other runs it under the same session id.
        let (from, to) = moving == "ada" ? (studio, vm) : (vm, studio)
        await from.stop(moving)
        await to.start(moving, session: session)
        await coordinator.pollOnce()

        let new = try #require(await routedChat(of: moving, coordinator))
        #expect(new !== old, "the moved agent kept the chat built for its old computer")
        #expect(controller.children.contains { $0 === new }, "the new chat wasn't mounted in place")
        #expect(!controller.children.contains { $0 === old }, "the old chat stayed mounted")
        new.loadViewIfNeeded()
        await new.refreshWhileHidden()
        #expect(await to.waitForTranscriptRead(of: session), "the new chat didn't read from the new computer")

        let page = try #require(coordinator.boardController(for: moving) as? AgentBoardPageController)
        let boardReadsBefore = await from.stateReads.count
        await page.source.board?.refresh()
        #expect(await to.stateReads.contains(moving), "the page didn't read its board from the new computer")
        #expect(await from.stateReads.count == boardReadsBefore, "the page still read its board from the old computer")
    }

    /// A runner switch gives an agent a new session on the computer it already
    /// runs on. What the reader hadn't sent yet goes to the new chat, and the
    /// keyboard stays up over it.
    @Test func aRunnerSwitchKeepsTheUnsentMessageAndTheKeyboard() async throws {
        let (studio, vm) = computers()
        let (coordinator, controller) = home([studio, vm], compositions: ChatCompositionCache())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        await coordinator.pollOnce()
        let agent = try #require(controller.focusedAgentID)
        let (session, computer) = agent == "ada" ? (ada, studio) : (kim, vm)
        let switched = "ses_switched_\(UUID().uuidString)"
        func settledChat(_ session: String) async throws -> AlfonChatViewController {
            try #require(await WatchTestSupport.eventually {
                let chat = coordinator.chatController(for: agent) as? AlfonChatViewController
                return chat?.session == session && chat?.sessionRoute == .occipital && coordinator.sessionRouteLookupCount == 0
            })
            return try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        }

        _ = controller.openChat(agent)
        let old = try await settledChat(session)
        window.layoutIfNeeded()
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        let photo = StagedComposerAttachment(attachment: MessageAttachment(mime: "image/png", filename: "photo.png", data: pixel))
        old.stagedAttachments = [photo]
        old.synchronizePreparedAttachmentCache()
        old.updateComposer()
        old.appendQuote("Kept passage")
        old.composerField.insertText("Half a thought")
        let written: [ChatComposerPart] = [.quote("Kept passage"), .text("Half a thought")]
        try #require(old.composerField.quoteParts == written)
        try #require(old.composerField.isFirstResponder)

        await computer.start(agent, session: switched)
        await coordinator.pollOnce()

        // The chat is built once for the new session and again once its
        // route is known. Neither may lose the message or the keyboard.
        let first = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        #expect(first !== old)
        #expect(first.session == switched)
        let settled = try await settledChat(switched)
        for chat in [first, settled] {
            #expect(chat.composerField.quoteParts == written)
            #expect(chat.stagedAttachments.map(\.id) == [photo.id])
        }
        #expect(settled.composerField.isFirstResponder, "the keyboard went away with the old chat")
        #expect(ChatCompositionCache.shared.composition(for: session, on: computer.id).attachments.isEmpty)
    }

    /// A Fonso moved to another computer, with the app closed or open, and its
    /// chat wasn't opened since. Its unsent words are already in the new place,
    /// so removing the old computer doesn't take them along.
    @Test(arguments: [true, false])
    func unsentWordsMoveWithTheFonsoBeforeItsChatOpens(whileClosed: Bool) async throws {
        let (studio, vm) = computers()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // The Fonso whose chat Home doesn't load by itself.
        let drafts = UnsentDraftStore(directory: directory)
        let compositions = ChatCompositionCache(savedDrafts: drafts)
        let (coordinator, controller) = home([studio, vm], compositions: compositions)
        await coordinator.pollOnce()
        let agent = controller.focusedAgentID == "ada" ? "kim" : "ada"
        let (session, from, to) = agent == "ada" ? (ada, studio, vm) : (kim, vm, studio)
        compositions.noteAgent(agent, for: session, on: from.id)
        compositions.setDraft("Half a thought", for: session, on: from.id)
        await drafts.settledForTesting()
        await from.stop(agent)
        await to.start(agent, session: session)

        var unsent = compositions
        if whileClosed {
            unsent = ChatCompositionCache(savedDrafts: UnsentDraftStore(directory: directory))
            let (relaunched, _) = home([studio, vm], compositions: unsent)
            await relaunched.pollOnce()
        } else {
            await coordinator.pollOnce()
        }

        #expect(unsent.composition(for: session, on: to.id).draft == "Half a thought")
        await unsent.forget(computer: from.id)
        #expect(unsent.composition(for: session, on: to.id).draft == "Half a thought")
    }

    /// An unsent message moves only into an empty chat of the same agent on
    /// the same computer.
    @Test func aChangedSessionNeverOverwritesNewerWordsOrCrossesComputers() async throws {
        let (studio, vm) = computers()
        let cache = ChatCompositionCache()
        let (coordinator, controller) = home([studio, vm], compositions: cache)
        await coordinator.pollOnce()
        let agent = try #require(controller.focusedAgentID)
        let (session, from, to) = agent == "ada" ? (ada, studio, vm) : (kim, vm, studio)
        let second = "ses_second_\(UUID().uuidString)", third = "ses_third_\(UUID().uuidString)"
        _ = controller.openChat(agent)
        cache.setDraft("Older words", for: session, on: from.id)
        cache.setDraft("Newer words", for: second, on: from.id)

        await from.start(agent, session: second)
        await coordinator.pollOnce()
        let switched = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        #expect(switched.session == second)
        #expect(switched.draft == "Newer words")
        #expect(cache.composition(for: session, on: from.id).draft == "Older words")

        await from.stop(agent)
        await to.start(agent, session: third)
        await coordinator.pollOnce()
        let moved = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        #expect(moved.session == third)
        #expect(moved.draft.isEmpty)
        #expect(cache.composition(for: second, on: from.id).draft == "Newer words")
        #expect(cache.composition(for: agent == "ada" ? kim : ada, on: to.id).draft.isEmpty)
    }

    enum ChatLeaving: CaseIterable { case anotherAgent, board, rooms, drawer }

    /// A tapped message opens Kim's chat before the app knows which service
    /// reads it. Once the reader has gone somewhere else, neither a fleet
    /// update nor the answer brings the chat back.
    @Test(arguments: ChatLeaving.allCases)
    func aTappedMessageNeverPullsTheReaderBackToItsChat(_ leaving: ChatLeaving) async throws {
        let (studio, vm) = computers()
        let routeGate = SecretTestGate()
        await vm.holdRoute(until: routeGate)
        let (coordinator, controller) = home(studio, vm)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        await coordinator.pollOnce()

        let link = PendingLink<AgentMessageRoute>()
        coordinator.watchAgentMessageLinks(link)
        defer { coordinator.watchAgentMessageLinks(nil) }
        link.value = AgentMessageRoute(agentID: "kim", callKey: "call", sessionID: kim)
        try #require(await WatchTestSupport.eventually {
            controller.focusedAgentID == "kim" && controller.selection.pane == .chat
        }, "the tap didn't open Kim's chat")
        let opened = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        try #require(opened.routeIsRetrying)

        switch leaving {
        case .anotherAgent: controller.openBoard("ada")
        case .board: controller.pager.setContentOffset(.zero, animated: false)
        case .rooms: controller.show(.rooms)
        case .drawer: controller.onMenu?()
        }
        // Ada's new session is a fleet change that Home applies.
        await studio.start("ada", session: "ses_changed_\(UUID().uuidString)")
        await coordinator.pollOnce()
        // A drawer being closed leaves only when its animation ends.
        if leaving == .drawer { try await Task.sleep(for: .milliseconds(700)) }
        func expectStillAway() {
            switch leaving {
            case .anotherAgent: #expect(controller.focusedAgentID == "ada")
            case .board: #expect(controller.selection.pane == .board)
            case .rooms: #expect(controller.section == .rooms)
            case .drawer: #expect(controller.children.contains { $0 is MenuDrawerViewController })
            }
        }
        expectStillAway()

        await routeGate.release()
        try #require(await WatchTestSupport.eventually {
            let chat = coordinator.chatController(for: "kim") as? AlfonChatViewController
            return chat?.sessionRoute == .occipital && coordinator.sessionRouteLookupCount == 0
        })
        let answered = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        #expect(answered.agentMessageRouteTask == nil, "the chat still scrolls to a message the reader left")
        expectStillAway()
    }

    /// A tap that launches the app arrives before the agent list, and the
    /// dock's filter may hide the agent. Its chat still opens, and it goes to
    /// the message once the app knows which service reads the chat.
    @Test func aTappedMessageOpensOnAColdLaunchAndReachesItsMessage() async throws {
        let (studio, vm) = computers()
        let routeGate = SecretTestGate()
        await vm.holdRoute(until: routeGate)
        let (coordinator, controller) = home(studio, vm)
        controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        controller.view.layoutIfNeeded()
        coordinator.chooseFilter(FleetFilter(workspaces: ["Elsewhere"]))
        let link = PendingLink<AgentMessageRoute>()
        link.value = AgentMessageRoute(agentID: "kim", callKey: "call", sessionID: kim)
        coordinator.watchAgentMessageLinks(link)
        defer { coordinator.watchAgentMessageLinks(nil) }

        await coordinator.pollOnce()
        #expect(coordinator.filter.isEmpty)
        #expect(controller.focusedAgentID == "kim")
        #expect(controller.selection.pane == .chat)
        #expect(link.value == nil, "an opened tap must not open its chat again")
        let opened = try #require(coordinator.chatController(for: "kim") as? AlfonChatViewController)
        #expect(opened.routeIsRetrying)
        #expect(opened.agentMessageRouteTask == nil)

        await studio.start("ada", session: "ses_changed_\(UUID().uuidString)")
        await coordinator.pollOnce()
        await routeGate.release()
        try #require(await WatchTestSupport.eventually {
            let chat = coordinator.chatController(for: "kim") as? AlfonChatViewController
            return chat?.sessionRoute == .occipital && chat?.agentMessageRouteTask != nil
        }, "the chat never went to the tapped message")
        #expect(controller.selection.pane == .chat)
    }

    /// A Fonso that keeps its session on another computer is still the same
    /// conversation, so its unsent message goes along, as it does when the
    /// move happened while the app was closed.
    @Test(arguments: [false, true])
    func anUnsentMessageFollowsItsFonsoToAnotherComputer(whileClosed: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (studio, vm) = computers()
        let drafts = UnsentDraftStore(directory: directory)
        let cache = ChatCompositionCache(savedDrafts: drafts)
        let (coordinator, _) = home([studio, vm], compositions: cache)
        await coordinator.pollOnce()
        let first = try #require(coordinator.chatController(for: "ada") as? AlfonChatViewController)
        #expect(first.draft.isEmpty)
        cache.setDraft("Half a thought", for: ada, on: studio.id)
        await drafts.settledForTesting()

        await studio.stop("ada")
        await vm.start("ada", session: ada)
        let afterCache = whileClosed ? ChatCompositionCache(savedDrafts: UnsentDraftStore(directory: directory)) : cache
        let after = whileClosed ? home([studio, vm], compositions: afterCache).0 : coordinator
        await after.pollOnce()
        let moved = try #require(after.chatController(for: "ada") as? AlfonChatViewController)
        #expect(moved.client.computerID == vm.id)
        #expect(moved.draft == "Half a thought")
        #expect(afterCache.composition(for: ada, on: studio.id).draft.isEmpty, "the message is in two chats")
    }

    /// A runner switch that happened while the app was closed is found through
    /// the Fonso its saved draft belongs to. Another Fonso with the same
    /// session id on another computer keeps its own.
    @Test func aClosedAppsRunnerSwitchKeepsEachFonsosOwnMessage() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let studio = HostedComputer(id: "studio", agents: ["ada", "kim"], running: ["ada": ada])
        let vm = HostedComputer(id: "vm", agents: ["ada", "kim"], running: ["kim": ada])
        let drafts = UnsentDraftStore(directory: directory)
        let cache = ChatCompositionCache(savedDrafts: drafts)
        let (coordinator, _) = home([studio, vm], compositions: cache)
        await coordinator.pollOnce()
        for agent in ["ada", "kim"] { _ = coordinator.chatController(for: agent) }
        cache.setDraft("For Ada", for: ada, on: studio.id)
        cache.setDraft("For Kim", for: ada, on: vm.id)
        await drafts.settledForTesting()

        let switched = "ses_switched_\(UUID().uuidString)"
        await studio.start("ada", session: switched)
        let afterCache = ChatCompositionCache(savedDrafts: UnsentDraftStore(directory: directory))
        let (after, _) = home([studio, vm], compositions: afterCache)
        await after.pollOnce()
        let forAda = try #require(after.chatController(for: "ada") as? AlfonChatViewController)
        let forKim = try #require(after.chatController(for: "kim") as? AlfonChatViewController)
        #expect(forAda.session == switched)
        #expect(forAda.draft == "For Ada")
        #expect(forKim.draft == "For Kim")
        #expect(afterCache.composition(for: ada, on: studio.id).draft.isEmpty)
    }

    @Test func aWaitingMessageFollowsItsConversationToTheComputerRunningIt() async throws {
        let (studio, vm) = computers()
        await vm.serveHead(of: "kim")
        let rig = SendingRig()
        let destination = PretendSendingComputer(vm.id)
        let operation = "session.enqueue_user_message"
        rig.fonsos["kim"] = .at(chat: .init(computer: studio.id, harness: "opencode", session: kim))
        rig.studio.answers(operation, .notRun("session_lost_before_write"))
        rig.studio.comes()
        destination.comes()
        rig.computers.follow([rig.studio, destination])
        let letter = SendingRig.letter("hello", to: "kim")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try await rig.showsWaits(after: operation)
        try #require(await rig.eventually {
            guard case .waiting(_, _, false)? = rig.driver.message(letter.id)?.state else { return false }
            return true
        })
        // It can't be tried there once more while the app finds out where the Fonso runs.
        rig.studio.goes()
        let tries = rig.studio.asked(operation).count

        let (coordinator, controller) = home(studio, vm, outbox: rig.driver)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); coordinator.releaseToasts() }
        try #require(await coordinator.pollOnce())

        try #require(await rig.eventually { destination.asked(operation).count == 1 })
        let request = try #require(destination.asked(operation).first)
        #expect(request["clientMessageId"] as? String == letter.id && request["session"] as? String == kim)
        #expect(request["text"] as? String == letter.text)
        #expect(rig.studio.asked(operation).count == tries)
        withExtendedLifetime(controller) {}
    }

    /// An agent's page reads its board from the computer now running the
    /// agent once it moves, even though its session id stays the same.
    @Test func aPagesBoardFollowsItsAgentToTheOtherComputer() async throws {
        let (studio, vm) = computers()
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "displayName": "Ada", "tag": "ada", "role": "head", "labels": [],
        ]))
        let core = try JSONDecoder().decode(AgentFleetCoreRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "residence": ["harness": "opencode", "state": "active", "session": ada],
        ]))
        let row = AgentFleetRow(identity: identity, core: core)
        let source = AgentPageSource(row: row, client: studio)

        source.update(row: row, needsYou: nil, creature: nil, client: vm)
        await source.board?.refresh()
        #expect(await vm.stateReads == ["ada"])
        #expect(await studio.stateReads.isEmpty)
    }

    /// The poll that first names an agent's new computer can come before the
    /// one that carries its session. The page's board still moves to the new
    /// computer once the session arrives, though the session id is the one
    /// the board already had.
    @Test func aPagesBoardFollowsItsAgentWhenTheSessionArrivesAfterTheMove() async throws {
        let (studio, vm) = computers()
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "displayName": "Ada", "tag": "ada", "role": "head", "labels": [],
        ]))
        let running = try JSONDecoder().decode(AgentFleetCoreRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "residence": ["harness": "opencode", "state": "active", "session": ada],
        ]))
        // How the computer serves an agent it doesn't know a place for.
        let placeless = try JSONDecoder().decode(AgentFleetCoreRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "residence": NSNull(),
        ]))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = AgentPageSource(
            row: AgentFleetRow(identity: identity, core: running), client: studio,
            snapshots: BoardSnapshotStore(directory: directory))

        source.update(row: AgentFleetRow(identity: identity, core: placeless),
                      needsYou: nil, creature: nil, client: vm)
        source.update(row: AgentFleetRow(identity: identity, core: running),
                      needsYou: nil, creature: nil, client: vm)
        await source.board?.refresh()
        #expect(await vm.stateReads == ["ada"], "the board wasn't read from the computer now running Ada")
        #expect(await studio.stateReads.isEmpty, "the board was still read from Ada's old computer")
    }

    /// The Computers page lists each paired computer from the home screen's
    /// polls: still being checked before the first, then whether it answers
    /// and how many agents it runs.
    @Test func theComputersPageFollowsThePolls() async throws {
        let (studio, vm) = computers()
        let (coordinator, _) = home(studio, vm)
        #expect(coordinator.computersList.computers.map(\.state) == [.checking, .checking])
        await coordinator.pollOnce()
        #expect(coordinator.computersList.computers.map(\.state) == [.answering, .answering])
        #expect(coordinator.computersList.computers.map(\.agentCount) == [1, 1])
        await vm.setAnswering(false)
        await coordinator.pollOnce()
        #expect(coordinator.computersList.computers.first?.state == .answering)
        guard case .notAnswering = coordinator.computersList.computers.last?.state else {
            Issue.record("the computer that stopped answering wasn't listed as not answering")
            return
        }
    }

    /// The first computer answers while the other one is still being called. Nothing says then that the other one is connected, and
    /// once it's known that it can't be reached, nothing says that it was seen a moment ago.
    @Test func aComputerThatHasNotAnsweredYetIsStillBeingChecked() async throws {
        let (studio, vm) = computers()
        let line = SecretTestGate()
        await vm.holdCalls(until: line)
        let time = LockedValue(Date(timeIntervalSince1970: 1_800_000_000))
        let (coordinator, _) = home([studio, vm], now: { time.withLock { $0 } })
        await coordinator.pollOnce()
        #expect(coordinator.computersList.computers.map(\.state) == [.answering, .checking])

        await vm.setAnswering(false)
        await line.release()
        try await readTestProgress("the silent computer wasn't noticed") {
            await coordinator.pollOnce()
            return coordinator.unreachableComputers == [1]
        }
        time.withLock { $0 += 300 }
        await coordinator.pollOnce()
        #expect(coordinator.computersList.computers.last?.state == .notAnswering(lastAnswered: nil))
    }

    /// With one computer: after a good poll, a poll that reads nothing lists
    /// the computer as not answering behind the bell, and its agents' pages
    /// say so with when it last answered; both go once it answers again. The
    /// agent list keeps its last rows when its reads fail instead of
    /// failing, so this follows which computers answered each poll, not
    /// whether the poll threw.
    @Test func oneComputerThatCantBeReadIsSaid() async throws {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        let (coordinator, _) = home([studio])
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.isEmpty)
        #expect(try reach(onPageOf: "ada", coordinator) == .answering)

        await studio.setAnswering(false)
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.map(\.title) == ["A computer isn't answering"])
        #expect(coordinator.attentionList.badgeCount == 1)
        guard case let .silent(lastAnswered) = try reach(onPageOf: "ada", coordinator) else {
            Issue.record("ada's page didn't say its computer isn't answering")
            return
        }
        #expect(lastAnswered != nil, "the page didn't keep when the computer last answered")

        await studio.setAnswering(true)
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.isEmpty, "the problem stayed after the computer answered again")
        #expect(try reach(onPageOf: "ada", coordinator) == .answering)
    }

    /// A computer that answers its agent list while its asks list keeps
    /// failing is listed by what the ask engine reports, here a list never
    /// read: its asks "can't be read", and it isn't called not answering.
    @Test func aComputerWhoseAsksCantBeReadIsListedAsSuch() async throws {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        let (coordinator, _) = home([studio], names: ["Studio"], asksStale: { [0: false] })
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.map(\.title) == ["Asks from Studio can't be read"])
    }

    /// A computer that hasn't answered once since the app started is listed
    /// too, though its first poll fails outright rather than keeping old rows.
    @Test func aComputerThatNeverAnsweredIsListed() async throws {
        let studio = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        await studio.setAnswering(false)
        let (coordinator, _) = home([studio], names: ["Studio"])
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.map(\.title) == ["Studio isn't answering"])
    }

    /// With two computers, the bell's list names the computer that can't be
    /// read, and only the agents it runs say so on their pages. With neither
    /// read, both are listed.
    @Test func aComputerThatCantBeReadIsNamedAndOnlyItsAgentsSaySo() async throws {
        let (studio, vm) = computers()
        let (coordinator, _) = home([studio, vm], names: ["Studio", "Test VM"])
        await coordinator.pollOnce()
        await vm.setAnswering(false)
        await coordinator.pollOnce()

        #expect(coordinator.attentionList.problems.map(\.title) == ["Test VM isn't answering"])
        #expect(try reach(onPageOf: "ada", coordinator) == .answering,
                "an agent the studio runs said its computer isn't answering")
        guard case .silent = try reach(onPageOf: "kim", coordinator) else {
            Issue.record("kim's page didn't say Test VM isn't answering")
            return
        }

        await studio.setAnswering(false)
        await coordinator.pollOnce()
        #expect(coordinator.attentionList.problems.map(\.title)
            == ["Studio isn't answering", "Test VM isn't answering"])
    }

    /// A busy agent looks busy only while its computer answers.
    @Test func aSilentComputersAgentStopsLookingBusy() async throws {
        let (studio, vm) = computers()
        await studio.setBusy("ada")
        await vm.setBusy("kim")
        let (coordinator, _) = home([studio, vm], names: ["Studio", "Test VM"])
        func moods(are ada: Mood, _ kim: Mood) async -> Bool {
            await WatchTestSupport.eventually {
                coordinator.creatureMoodForTesting("ada") == ada && coordinator.creatureMoodForTesting("kim") == kim
            }
        }
        await coordinator.pollOnce()
        #expect(await moods(are: .working, .working))
        await vm.setAnswering(false)
        await coordinator.pollOnce()
        #expect(await moods(are: .working, .neutral))
        await vm.setAnswering(true)
        await coordinator.pollOnce()
        #expect(await moods(are: .working, .working))
    }

    /// With two computers, each agent's page names the computer running it;
    /// with one, no page names one.
    @Test func eachPageNamesTheComputerRunningItsAgent() async throws {
        let (studio, vm) = computers()
        let (coordinator, _) = home([studio, vm], names: ["Studio", "Test VM"])
        await coordinator.pollOnce()
        #expect(try computerName(onPageOf: "ada", coordinator) == "Studio")
        #expect(try computerName(onPageOf: "kim", coordinator) == "Test VM")

        let alone = HostedComputer(id: "studio", agents: ["ada"], running: ["ada": ada])
        let (single, _) = home([alone], names: ["Studio"])
        await single.pollOnce()
        #expect(try computerName(onPageOf: "ada", single) == nil)
    }

    @Test func aHolderWithNoCoreRowIsNamedOnTheAgentPage() async throws {
        let agentID = "TRIALPROBE-B"
        let studio = HostedComputer(id: "studio", agents: [agentID], running: [:])
        let vm = HostedComputer(id: "vm", agents: [agentID], running: [:])
        let (coordinator, _) = home([studio, vm], names: ["Studio", "Test VM"])
        #expect(await coordinator.pollOnce())
        let page = try #require(coordinator.boardController(for: agentID) as? AgentBoardPageController)
        let source = page.source
        let now = Date.now
        #expect(source.stateLine(now: now) == .init(text: "Location unknown", tone: .away))
        #expect(source.emptyBoardText == "Nothing posted yet.")

        await vm.claim(agentID)
        #expect(await coordinator.pollOnce())
        #expect(source.row.state == .unknown, "the holder's core does not list the agent yet")
        #expect(source.stateLine(now: now) == .init(text: "On Test VM · status unknown", tone: .away))
        #expect(source.emptyBoardText == "No board from Test VM yet.")

        await vm.start(agentID, session: "ses_trialprobe")
        #expect(await coordinator.pollOnce())
        #expect(source.stateLine(now: now) == .init(text: "Idle", tone: .quiet))
        #expect(source.emptyBoardText == "Nothing posted yet.")
    }

    /// A holder with no saved name is still named on the agent's page, by the
    /// same short pairing-key label the rest of the app gives a nameless
    /// computer, so the reader can match it with the Computers page.
    @Test func aNamelessHolderWithNoCoreRowIsStillKnown() async throws {
        let key = "studio"
        let studio = HostedComputer(id: key, agents: ["ada"], running: [:])
        await studio.claim("ada")
        let (coordinator, _) = home([studio], names: [" "])
        #expect(await coordinator.pollOnce())
        let page = try #require(coordinator.boardController(for: "ada") as? AgentBoardPageController)
        let source = page.source
        let label = "Computer · Key \(key.prefix(8))"
        #expect(source.stateLine(now: .now) == .init(text: "On \(label) · status unknown", tone: .away))
        #expect(source.emptyBoardText == "No board from \(label) yet.")
    }

    /// The computer name on an agent's page, as the page's header reads it.
    private func computerName(onPageOf agentID: String, _ coordinator: HomeShellLiveCoordinator) throws -> String? {
        let page = try #require(coordinator.boardController(for: agentID) as? AgentBoardPageController)
        return page.source.computerName
    }

    /// Whether an agent's page says its computer answers.
    private func reach(
        onPageOf agentID: String, _ coordinator: HomeShellLiveCoordinator
    ) throws -> AgentPagePresentation.ComputerReach {
        let page = try #require(coordinator.boardController(for: agentID) as? AgentBoardPageController)
        return page.source.reach
    }
}

/// One paired computer: the agents its directory lists, the agents it runs
/// and their sessions, and every board and conversation read it receives.
/// Replies are shaped as `FedManagementClient` returns them.
private actor HostedComputer: ModuleRoutingClient {
    nonisolated let id: String
    nonisolated var computerID: String? { id }
    private let agents: [String]
    private var running: [String: String]
    private var claimed: Set<String> = []
    private var directoryChats: [String: Result<Data, ManagementCallError>] = [:]
    private var directoryRunners: [String: (agent: String, runner: String)] = [:]
    private(set) var directoryChatRequests: [[String: any Sendable]] = []
    private var released: [String: (reason: String, atMs: Int64)] = [:]
    /// The sessions of each `board.versions` call, in order.
    private(set) var versionChecks: [[String]] = []
    /// The session of each full `board.state` read, in order.
    private(set) var stateReads: [String] = []
    /// The session of each conversation read, in order.
    private(set) var transcriptReads: [String] = []
    /// While false, every call fails as a computer that can't be reached.
    private var answering = true
    private var busy: Set<String> = []
    private var linkedApproval: (id: String, agent: String)?
    private var routeGate: SecretTestGate?
    private var callGate: SecretTestGate?

    /// Every call waits, like one to a computer that is still being dialed.
    func holdCalls(until gate: SecretTestGate) { callGate = gate }
    func linkApproval(_ id: String, agent: String) { linkedApproval = (id, agent) }
    func holdRoute(until gate: SecretTestGate) { routeGate = gate }

    init(id: String, agents: [String], running: [String: String]) {
        self.id = id
        self.agents = agents
        self.running = running
    }

    func stop(_ agentID: String) { running[agentID] = nil }
    func start(_ agentID: String, session: String) { running[agentID] = session }
    func release(_ agentID: String, reason: String, atMs: Int64) {
        running[agentID] = nil
        released[agentID] = (reason, atMs)
    }
    /// Claim the agent in the location reply without adding it to the status reply.
    func claim(_ agentID: String) { claimed.insert(agentID) }
    func unclaim(_ agentID: String) { claimed.remove(agentID) }
    /// The directory lists the chat that this computer runs for the agent.
    func serveHead(of agent: String) {
        directoryChats[agent] = .success(FleetTestReplies.data(["incarnation": "fixture", "nextCursor": NSNull(), "sessions": [[
            "session": running[agent] ?? "", "harness": "opencode", "runner": "broca", "ref": "ref", "refKind": "opencode-session",
            "liveness": "active", "network": "no", "projectRoot": "/fixture", "registeredAtMs": 700, "endedAtMs": NSNull(),
        ]]]))
    }

    func serveDirectoryChats(_ result: Result<Data, ManagementCallError>, agent: String, runners: [String: String] = [:]) {
        directoryChats[agent] = result
        for (session, runner) in runners { directoryRunners[session] = (agent, runner) }
    }
    func setAnswering(_ on: Bool) { answering = on }
    func setBusy(_ agentID: String) { busy.insert(agentID) }

    /// Whether a conversation read of `session` arrives within two seconds.
    func waitForTranscriptRead(of session: String) async -> Bool {
        for _ in 0..<200 {
            if transcriptReads.contains(session) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return transcriptReads.contains(session)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let callGate { await callGate.wait() }
        guard answering else {
            throw UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))
        }
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            let rows = agents.map { id -> [String: Any] in
                var row: [String: Any] = ["agentId": id, "displayName": id.capitalized]
                if let session = running[id] {
                    row["residence"] = ["harness": "opencode", "state": "active", "session": session]
                }
                if busy.contains(id) { row["activity"] = "busy" }
                return row
            }
            let reply = FleetTestReplies.half(rows, method: method)
            guard method == FedOperation.fleetStatus.rawValue, !released.isEmpty else { return reply }
            var status = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            let live = try #require(status["agents"] as? [[String: Any]])
            status["agents"] = live + released.compactMap { id, release -> [String: Any]? in
                guard running[id] == nil else { return nil }
                return ["agentId": id, "residence": NSNull(),
                        "releasedHere": ["reason": release.reason, "atMs": release.atMs]]
            }
            return FleetTestReplies.data(status)
        case FedOperation.agentWhereMany.rawValue:
            let ids = params["agentIds"] as? [String] ?? []
            return FleetTestReplies.data(["agents": ids.map { id -> [String: Any] in
                // An agent whose chat has ended is still there.
                let hasStopped = released[id].map { !["moved", "held_elsewhere"].contains($0.reason) } ?? false
                let holds = claimed.contains(id) || running[id] != nil || hasStopped
                return ["agentId": id, "known": true, "status": holds ? "held_here" : "held_elsewhere",
                        "epoch": 1, "stale": false, "readAtMs": 1]
            }])
        case FedOperation.agentAvatarRead.rawValue:
            return FleetTestReplies.data(["avatars": []])
        case FedOperation.agentSessions.rawValue:
            directoryChatRequests.append(params)
            if let agent = params["agent_id"] as? String, let reply = directoryChats[agent] {
                return try reply.get()
            }
            return FleetTestReplies.data(["incarnation": "fixture", "sessions": [], "nextCursor": NSNull()])
        case FedOperation.agentSessionForHarness.rawValue:
            if let routeGate { await routeGate.wait() }
            if let session = params["session"] as? String, let found = directoryRunners[session] {
                return FleetTestReplies.data(["agentId": found.agent, "runner": found.runner])
            }
            guard let session = params["session"] as? String,
                  let agent = running.first(where: { $0.value == session })?.key else {
                throw ManagementCallError(message: "no row", code: "not_found")
            }
            return FleetTestReplies.data(["agentId": agent, "runner": "broca"])
        case FedOperation.awaitedApprovals.rawValue:
            guard let link = linkedApproval, let session = running[link.agent] else {
                return FleetTestReplies.data(["seq": 1, "rows": []])
            }
            let row: [String: Any] = ["agentId": link.agent, "chat": ["harness": "opencode", "session": session],
                "from": ["kind": "head"], "job": ["module": "colliculus", "key": "clip"],
                "cardId": link.id, "openedAtMs": 5_000]
            return FleetTestReplies.data(["seq": 1, "rows": [row]])
        case FedOperation.boardVersions.rawValue:
            let agents = params["agentIds"] as? [String] ?? []
            versionChecks.append(agents)
            return FleetTestReplies.data(["boards": agents.map { agent -> [String: Any] in
                guard let session = running[agent] else {
                    return ["agentId": agent, "session": NSNull(), "error": ["code": "not_found"]]
                }
                return ["agentId": agent, "session": session, "version": "v1"]
            }])
        case FedOperation.boardState.rawValue:
            let agent = params["agentId"] as? String ?? ""
            stateReads.append(agent)
            guard let session = running[agent] else {
                throw ManagementCallError(message: "No fixture board for this Fonso", code: "not_found")
            }
            return FleetTestReplies.data([
                "agentId": agent, "roomId": "rm_\(session)", "sessionId": session, "vocabulary": "v1",
                "servedSeq": 1, "version": "v1", "lanes": ["status"],
                "blocks": [[
                    "blockId": "status.main", "lane": "status", "kind": "status", "rev": 1,
                    "props": ["text": "Working"], "digest": ["title": "Working"],
                ]],
            ])
        default:
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        if answering, method == FedOperation.sessionChatWatch.rawValue { transcriptReads.append(params["session"] as? String ?? "") }
        throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
    }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        guard module == "occipital" else { throw ManagementCallError(message: "unexpected module") }
        return try await watch(method: method, params: params)
    }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        guard module == "occipital" else { throw ManagementCallError(message: "unexpected module") }
        return try await call(method: method, params: params)
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool { module == "occipital" }
}

private actor HomeProfileComputer: ManagementClient {
    let base: HostedComputer
    let genome: String
    let status = ScriptedWatch()
    private(set) var opened = false

    init(base: HostedComputer, genome: String) { self.base = base; self.genome = genome }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.agentAvatarRead.rawValue {
            return FleetTestReplies.data(["avatars": (params["agentIds"] as? [String] ?? []).map {
                ["agentId": $0, "genome": genome, "type": wildAvatarType, "version": 1] as [String: Any]
            }])
        }
        let data = try await base.call(method: method, params: params)
        if method == FedOperation.agentFleetIdentity.rawValue {
            var reply = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            reply["agents"] = (reply["agents"] as! [[String: Any]]).map { row in
                var row = row
                row["avatar"] = ["fingerprint": "home-profile-wild-\(row["agentId"]!)", "type": wildAvatarType, "version": 1] as [String: Any]
                return row
            }
            return FleetTestReplies.data(reply)
        }
        return data
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.fleetStatusWatch.rawValue else { throw ManagementWatchEnd(reason: "not_watch") }
        opened = true
        return status
    }

    func send(index: Int) {
        status.send(WatchTestSupport.notice([
            "kind": "changes", "cursor": "profile-\(index)", "final": true,
            "agents": [["agentId": "profile-0", "latestActivityMs": index + 1]],
        ]))
    }
}

@MainActor
private protocol HomeCreatureTestPage: UIViewController {
    var source: AgentPageSource { get }
    var preparationSettled: Bool { get }
    var snapshotsApplied: Int { get }
    func refresh()
}

extension AgentBoardPageController: HomeCreatureTestPage {}

extension AgentDetailsPageController: HomeCreatureTestPage {}

@MainActor
private struct HomeCreatureTestFixture {
    let home: HomeViewController
    let page: any HomeCreatureTestPage
    let role: CreatureAnchor.Role
    let dockCreature: UIImage
    let resources: AvatarRenderResources

    var anchor: CreatureAnchor? { CreatureAnchor.find(role, in: page.view) }
    var drawnCreature: UIImage? { anchor?.image }
    var pageCreature: UIImage? { role == .board ? page.source.boardCreature : page.source.detailsCreature }
    var isDetached: Bool { page.parent == nil && page.view.window == nil }

    func focus(_ index: Int) {
        home.dock.focus(index: index, animated: false, notify: true)
        home.view.setNeedsLayout()
        home.view.layoutIfNeeded()
    }
}

extension HomeSeveralComputersTests: AsyncPredicateTestWaits {}
