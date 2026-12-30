import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct SendMovedTests: AsyncPredicateTestWaits {
    @Test func aMoveRefusalRefreshesThePlaceEvenWithOnePairedComputer() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let rig = SendingRig()
        rig.computers.follow([computer])
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: rig.driver,
            sentMessages: .scratch(), routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        try #require(await coordinator.pollOnce())
        let place = await rig.driver.hands.place(SendMovedFleetComputer.agentID)
        let address = SendingRig.Rules.Address(computer: "first", harness: "opencode", session: session)
        #expect(place == .at(chat: address))
        let reads = await computer.locationReads
        await computer.setLocation("held_elsewhere", epoch: 2)
        await computer.setSendReplies([.failure(.moduleError(code: "session_held_elsewhere"))])
        let letter = SendingRig.letter("Are you there?", to: SendMovedFleetComputer.agentID)
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { await computer.locationReads > reads })
        #expect(await computer.enqueues.map(\.id) == [letter.id])
    }

    @Test func theLastAdvertisedChatCannotAuthorizeANewSendWithoutAnOpenHead() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        await computer.closeHead()
        let rig = SendingRig()
        rig.computers.follow([computer])
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: rig.driver,
            sentMessages: .scratch(), routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        try #require(await coordinator.pollOnce())
        let place = await rig.driver.hands.place(SendMovedFleetComputer.agentID)
        #expect(place == nil)
        #expect(await computer.headReads > 0)
        let letter = SendingRig.letter("Wait for the new head", to: SendMovedFleetComputer.agentID)
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        #expect(await computer.enqueues.isEmpty)
    }

    @Test func movedReadKeepsRowsAndChecksLocationOnceWithoutRetryingTheRefusedRoute() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        computer.chat.put(.person("An earlier message", message: 1))
        let outbox = OutboxDriver.scratch()
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: outbox, sentMessages: .scratch(),
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let chat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually {
            ChatScreenSupport.rowTexts(in: window).contains("A held row")
        })
        let heldRows = chat.drawnRows.map(\.id)
        let watch = try #require(computer.chat.watches.last)
        let callsBeforeRefusal = computer.chat.chatCalls.count
        await computer.setReadRefusal(try readRefusal("01-page-runner-moved"))
        let locationReads = await computer.locationReads

        await askForChat(on: chat)
        try #require(await eventually { await computer.locationReads == locationReads + 1 && chat.readsHaveMoved })

        #expect(await eventually { watch.cancelCalled })
        #expect(chat.drawnRows.map(\.id) == heldRows)
        #expect(ChatScreenSupport.rowTexts(in: window).contains("An earlier message"))
        #expect(chat.readProblem == "Ada moved to another computer.")
        chat.reopenList()
        await askForChat(on: chat)
        #expect(computer.chat.chatCalls.count == callsBeforeRefusal + 1)
        #expect(await computer.locationReads == locationReads + 1)
    }

    @Test func thePairedLocationNamesTheMoveAndTheOldChatWaitsForTheNewService() async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "second", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        let outbox = OutboxDriver.scratch()
        let coordinator = HomeShellLiveCoordinator(client: first, fleetClients: [first, second],
            computerNames: ["Desk", "Workshop"], outbox: outbox, sentMessages: .scratch(), routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let oldChat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(oldChat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually {
            ChatScreenSupport.rowTexts(in: window).contains("A held row")
        })
        await first.setLocation("held_elsewhere", epoch: 2)
        await second.setLocation("held_here", epoch: 2)
        await second.holdRouteLookup(true)
        let callsBeforeRefusal = first.chat.chatCalls.count
        await first.setReadRefusal(try readRefusal("03-page-runner-moved-holder"))
        await askForChat(on: oldChat)

        let namesDestinationWhileWaiting = await eventually {
            await second.routeReads == 1 && oldChat.readProblem == "Ada moved to Workshop."
        }
        let keptOldChat = coordinator.chatController(for: SendMovedFleetComputer.agentID) === oldChat
        let heldRows = oldChat.heldMessages.map(\.text)
        await second.holdRouteLookup(false)
        #expect(namesDestinationWhileWaiting)
        #expect(keptOldChat)
        #expect(heldRows == ["A held row"])
        try #require(await eventually {
            let chat = coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController
            return chat?.client.computerID == second.computerID && chat?.sessionRoute == .occipital
        })
        #expect(first.chat.chatCalls.count == callsBeforeRefusal + 1)
    }

    @Test(arguments: ["01-page-runner-moved", "02-details-runner-moved", "03-page-runner-moved-holder"])
    func recordedReadRefusalsDecodeAsMoved(_ sample: String) async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let details = sample == "02-details-runner-moved"
        await computer.setReadRefusal(try readRefusal(sample), details: details)
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital)
        var moved = 0
        let reader = binding.reader(over: computer, onReadMoved: { moved += 1 })
        do {
            if details {
                _ = try await reader.call(method: FedOperation.sessionDetails.rawValue,
                                          params: SessionStop.detailsParams(session: session, harness: "opencode"))
            } else {
                _ = try await reader.call(method: FedOperation.sessionChatRead.rawValue,
                                          params: ["session": session, "harness": "opencode"])
            }
            Issue.record("expected the moved refusal to reach the reader")
        } catch {
            #expect(ChatLoadProblem(error) == .agentMoved)
        }
        #expect(moved == 1)
        #expect(binding.lifetime.readRefusedAfterMove)
        #expect(!binding.lifetime.permitsWatches)
    }

    @Test func aMovedWatchEndStopsReadsAndRefreshesLocation() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let outbox = OutboxDriver.scratch()
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: outbox, sentMessages: .scratch(),
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let chat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually { chat.list.drawing.openings == 1 })
        let baseWatch = try #require(computer.chat.watches.last)
        let callsBeforeRefusal = computer.chat.chatCalls.count
        let locationReads = await computer.locationReads
        computer.chat.endWatches(refusing: "session_held_elsewhere")
        try #require(await eventually { await computer.locationReads == locationReads + 1 })
        #expect(await eventually { baseWatch.cancelCalled })
        #expect(chat.readProblem == "Ada moved to another computer.")
        await askForChat(on: chat)
        #expect(computer.chat.chatCalls.count == callsBeforeRefusal)
    }

    private func askForChat(on chat: AlfonChatViewController) async {
        _ = try? await chat.client.call(method: FedOperation.sessionChatRead.rawValue,
                                        params: ["session": chat.session, "harness": chat.harness])
    }

    private func readRefusal(_ sample: String) throws -> Data {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-read-moved-v1")
        return try Data(contentsOf: folder.appendingPathComponent(sample + ".json"))
    }
}


private actor SendMovedFleetComputer: ModuleRoutingClient, SendingComputer {
    static let agentID = "agent_send_moved"
    nonisolated let computerID: String?
    nonisolated let chat = ChatListComputer([.passage("A held row", message: 2), .chat(isWorking: false)])
    private var session: String
    private var harness = "opencode"
    private var head: (session: String, harness: String)?
    private var location = "held_here"
    private var epoch = 1
    private(set) var locationReads = 0
    private(set) var routeReads = 0
    private(set) var headReads = 0
    struct Enqueue: Equatable, Sendable {
        let session: String
        let id: String
        let text: String
    }
    private var sendReplies: [Result<Data, FedFailure>] = []
    private(set) var enqueues: [Enqueue] = []
    private var sendHeld = false
    private var detailsRefusal: Data?
    private var routeLookupHeld = false
    private var present = true
    private var harnessMove: Data?
    private var openMove: (peer: String, waitedMs: Int)?

    init(id: String, session: String) {
        computerID = id
        self.session = session
        head = (session, "opencode")
    }

    func setLocation(_ status: String, epoch: Int) { location = status; self.epoch = epoch }
    func setReadRefusal(_ data: Data, details: Bool = false) {
        if details {
            detailsRefusal = data
        } else {
            chat.answer(.sessionChatRead) { _ in
                try FedManagementClient.decodeReply(body: data, method: FedOperation.sessionChatRead.rawValue)
            }
        }
    }
    func holdRouteLookup(_ held: Bool) { routeLookupHeld = held }
    func setSendReplies(_ replies: [Result<Data, FedFailure>]) { sendReplies = replies }
    func holdSend(_ held: Bool) { sendHeld = held }
    func closeHead() { head = nil }
    func depart() { present = false }
    func setHarnessMove(_ data: Data?) { harnessMove = data }
    func setOpenMove(to peer: String?, waitedMs: Int) { openMove = peer.map { ($0, waitedMs) } }
    func setHead(_ new: String, harness: String, publishInFleet: Bool) {
        head = (new, harness)
        if publishInFleet {
            session = new
            self.harness = harness
        }
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        AsyncStream { notices in notices.yield(()); notices.finish() }
    }

    func sendingSession() async -> SendingSession? { .init(serial: 1) }
    func reach() async {}

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params)
    }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        if method == FedOperation.sessionChatWatch.rawValue { return try await chat.watch(method: method, params: params) }
        throw URLError(.unsupportedURL)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            guard present else { return FleetTestReplies.half([], method: method) }
            if method == FedOperation.fleetStatus.rawValue, let harnessMove {
                return FleetTestReplies.data(["token": "core-with-harness-move", "unchanged": false, "agents": [[
                    "agentId": Self.agentID, "residence": ["harness": harness, "state": "active", "session": session],
                    "switch": try JSONSerialization.jsonObject(with: harnessMove),
                ]]])
            }
            return FleetTestReplies.half([[
                "agentId": Self.agentID, "displayName": "Ada",
                "residence": ["harness": harness, "state": "active", "session": session],
            ]], method: method)
        case FedOperation.agentWhereMany.rawValue:
            locationReads += 1
            #expect((params["agentIds"] as? [String])?.contains(Self.agentID) == true)
            var answer: [String: Any] = ["agentId": Self.agentID, "known": true, "status": location, "epoch": epoch, "stale": false]
            if let openMove {
                answer["moving"] = ["side": "source", "status": "waiting_for_target", "step": "published",
                                    "peerName": openMove.peer, "waitingMs": openMove.waitedMs] as [String: Any]
            }
            return FleetTestReplies.data(["agents": [answer]])
        case FedOperation.agentSessionForHarness.rawValue:
            routeReads += 1
            while routeLookupHeld { try await Task.sleep(for: .milliseconds(10)) }
            let wanted = params["harness"] as? String
            if let head, wanted == head.harness {
                return FleetTestReplies.data([
                    "agentId": Self.agentID, "harness": head.harness, "session": head.session, "runner": "broca",
                ])
            }
            return FleetTestReplies.data([
                "agentId": Self.agentID, "harness": harness, "session": session, "runner": "broca",
            ])
        case FedOperation.agentSessions.rawValue:
            headReads += 1
            #expect(params["agent_id"] as? String == Self.agentID)
            #expect(params["open"] as? Bool == true)
            return FleetTestReplies.data(["sessions": head.map { [["session": $0.session, "harness": $0.harness]] } ?? []])
        case FedOperation.sessionEnqueueUserMessage.rawValue:
            enqueues.append(Enqueue(session: params["session"] as? String ?? "", id: params["clientMessageId"] as? String ?? "",
                                    text: params["text"] as? String ?? ""))
            let reply = sendReplies.isEmpty ? .success(Data(#"{"result":{"ok":true}}"#.utf8)) : sendReplies.removeFirst()
            while sendHeld, sendReplies.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            return try FedManagementClient.decodeReply(body: reply.get(), method: method)
        case FedOperation.agentAvatarRead.rawValue: return Data(#"{"avatars":[]}"#.utf8)
        case FedOperation.sessionChatRead.rawValue: return try await chat.call(method: method, params: params)
        case FedOperation.sessionDetails.rawValue:
            if let detailsRefusal { return try FedManagementClient.decodeReply(body: detailsRefusal, method: method) }
            return Data("{}".utf8)
        default: return Data("{}".utf8)
        }
    }

}
