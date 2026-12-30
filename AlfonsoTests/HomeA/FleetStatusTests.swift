import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct FleetStatusReducerTests {
    @Test func aHiredAgentWithoutStatusKeepsItsResidence() throws {
        let data = try FleetStatusSamples.data([
            "token": "older-fleet", "unchanged": false, "agents": [[
                "agentId": "agent_00000004", "activity": "unknown", "supervisorAgentId": "agent_00000002",
                "residence": ["harness": "opencode2", "session": "ses_hire_00000004", "state": "active"],
            ]],
        ])
        let reply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: data)
        let row = try #require(reply.agents?.first)
        #expect(row.chatStartStatus == nil)
        #expect(row.residence?.session == "ses_hire_00000004")
        #expect(row.supervisorAgentId == "agent_00000002")
    }

    @Test func aFailedHireKeepsTheWholeServedReasonInTheJoinedRow() throws {
        let id = "agent_5f00000000000002"
        let identity = try FleetStatusSamples.data([
            "incarnation": "id", "generation": 1, "token": "identity", "unchanged": false,
            "agents": [["agentId": id, "displayName": "Ada", "tag": "ada", "labels": [], "role": "assistant"]],
        ])
        let core = try FleetStatusSamples.data([
            "token": "opaque-view-token", "unchanged": false, "agents": [[
                "agentId": id, "activity": "unknown",
                "project": ["id": "project-reef", "roots": ["/work/hire-app/project"], "working_root": "/work/hire-app/project"],
                "residence": ["harness": "opencode2", "session": "ses_hire_5f00000000000002", "state": "active"],
                "status": ChatStartSamples.failed,
            ]],
        ])
        var cache = AgentFleetJoinCache()
        let snapshot = try cache.update(identity: .success(identity), residence: .success(core))
        let row = try #require(snapshot.rows.first)
        #expect(row.chatStartStatus?.state == .failed)
        #expect(row.chatStartStatus?.text == ChatStartSamples.failedText)
        #expect(row.residence?.session == "ses_hire_5f00000000000002")
        #expect(row.project?.id == "project-reef")
        let restored = try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(row))
        #expect(restored.chatStartStatus == row.chatStartStatus)
    }

    /// The recorded states of a Fonso whose persona needs a module that the person hasn't allowed.
    @Test func aFonsoHeldForAModuleSaysSoInTheFleetAndInItsDetails() throws {
        let folder = ServedSampleFolder(name: "held-for-module-v1", manifest: "9cceb47d82b2e0e5fb355bbc1fb4bf325422dde8c2be643fa7729c23a0ef23d0")
        try folder.checkManifest()
        for (name, sentence) in [
            ("waiting-for-permission", "This Fonso needs key-guard in its chat. Allow it on the card in Approvals."),
            ("not-allowed", "This Fonso needs key-guard, and you haven't allowed it in your chats. You can change that on the Permissions page."),
            ("runs-again", nil as String?),
        ] {
            let fleet = try JSONSerialization.data(withJSONObject: folder.object("samples", ["fleet-\(name)", "reply", "result"]))
            let row = try #require(try JSONDecoder().decode(AgentFleetResidenceReply.self, from: fleet).agents?.first)
            let details = try JSONSerialization.data(withJSONObject: folder.object("samples", ["details-\(name)", "reply", "result"]))
            let page = try JSONDecoder().decode(AgentDetailsPage.self, from: details)
            #expect(row.chatStartStatus?.text == sentence && page.chatStartStatus == row.chatStartStatus)
            #expect(row.chatStartStatus?.waitsForAPermission == (sentence == nil ? nil : true))
        }
    }

    /// The recorded states of a Fonso that takes no messages after a restore, or after another computer took this one's place.
    @Test func aFonsoThatIsNotConfirmedHereSaysSoInTheFleetAndInItsDetails() throws {
        let folder = ServedSampleFolder(name: "not-confirmed-here-v1", manifest: "01f7e1824d8e48ba32b905111a15ef02334de91f87248ac742dfdcd86f35fd37")
        try folder.checkManifest()
        let expected: [(name: String, agent: Int, state: AgentChatStartStatus.State?, code: String?, line: String?)] = [
            ("computer-replaced", 0, .failed, "computer_replaced", "Can't take messages"),
            ("residence-pending", 0, .waiting, "residence_pending", "Can't take messages yet"),
            ("works-again", 0, nil, nil, nil), ("first-start-failed", 1, .failed, "runner_unsupported", "Chat didn't start"),
        ]
        let ada = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: Data(#"{"agentId":"ada","displayName":"Ada","tag":"ada","labels":[],"role":"assistant"}"#.utf8))
        for (name, agent, state, code, line) in expected {
            let fleet = try JSONSerialization.data(withJSONObject: folder.object("samples", ["fleet-\(name)", "reply", "result"]))
            let rows = try #require(try JSONDecoder().decode(AgentFleetResidenceReply.self, from: fleet).agents)
            let details = try JSONSerialization.data(withJSONObject: folder.object("samples", ["details-\(name)", "reply", "result"]))
            let page = try JSONDecoder().decode(AgentDetailsPage.self, from: details)
            #expect(rows[agent].chatStartStatus?.state == state && rows[agent].chatStartStatus?.code == code, "\(name)")
            #expect(rows[agent].chatStartStatus?.waitsForAPermission != true)
            #expect(page.chatStartStatus == rows[agent].chatStartStatus, "\(name)")
            guard let status = page.chatStartStatus else { continue }
            #expect(status.admissionReason == (agent == 0 ? code : nil), "\(name)")
            #expect(try JSONDecoder().decode(AgentChatStartStatus.self, from: JSONEncoder().encode(status)) == status, "\(name)")
            let row = AgentFleetRow(identity: ada, core: rows[agent])
            #expect(AgentPagePresentation.stateLine(for: row, now: .now).text == line, "\(name)")
        }
    }

    @Test func aPausedFonsoIsReadFromTheRecordedReplyAndAPatchEndsThePause() throws {
        let reply = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("fleet-paused-0115-pretag/response.paused.json"))
        let row = try #require(try JSONDecoder().decode(AgentFleetResidenceReply.self, from: reply).agents?.first)
        #expect(row.paused?.reason == "account_limit" && row.paused?.nextMs == 1_700_000_060_000)

        var watch = FleetStatusWatch()
        let agents = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])["agents"] as? [[String: Any]]
        let first = try watch.apply(FleetStatusSamples.data(["kind": "resync", "cursor": "a", "final": true, "agents": #require(agents)]))
        #expect(first?.first?.paused == row.paused)
        let other = try watch.apply(FleetStatusSamples.data(["kind": "changes", "cursor": "b", "final": true,
                                                             "agents": [["agentId": "agent-a", "activity": "busy"]]]))
        #expect(other?.first?.paused == row.paused)
        let ended = try watch.apply(FleetStatusSamples.data(["kind": "changes", "cursor": "c", "final": true,
                                                             "agents": [["agentId": "agent-a", "paused": NSNull()]]]))
        #expect(ended?.first?.paused == nil && ended?.first?.activity == "busy")
    }

    @Test func aStateThatThisAppDoesntKnowReadsLikeAWait() throws {
        let data = Data(#"{"agentId":"ada","residence":null,"status":{"state":"later","text":"A reason"}}"#.utf8)
        let status = try #require(try JSONDecoder().decode(AgentFleetCoreRow.self, from: data).chatStartStatus)
        #expect(status.state == .waiting && status.text == "A reason" && !status.waitsForAPermission)
    }

    @Test(arguments: [#"{"state":"failed"}"#, #"{"state":"waiting","text":" \u0000 "}"#])
    func anUnreadableChatStartStatusDoesNotLoseItsFleetRow(_ status: String) throws {
        let data = Data(#"{"agentId":"ada","residence":null,"activity":"unknown","status":\#(status)}"#.utf8)
        let row = try JSONDecoder().decode(AgentFleetCoreRow.self, from: data)
        #expect(row.chatStartStatus == nil)
        #expect(row.agentId == "ada")
        #expect(row.activity == "unknown")
    }

    @Test func waitingStatusCleansControlsAndBoundsWholeCharacters() throws {
        let safe = String(repeating: "👩‍🔬", count: 500)
        let data = try FleetStatusSamples.data([
            "agentId": "ada", "residence": NSNull(),
            "status": ["state": "waiting", "text": " \u{202E}\u{0000}\n\(safe)Extra"],
        ])
        let row = try JSONDecoder().decode(AgentFleetCoreRow.self, from: data)
        #expect(row.chatStartStatus?.state == .waiting)
        #expect(row.chatStartStatus?.text == safe)
    }

    @Test func aSingleChangedAgentDoesNotDecodeEveryHeldStatusRow() throws {
        var state = FleetStatusWatch()
        let agents = (0..<400).map { ["agentId": "agent-\($0)", "residence": NSNull()] as [String: Any] }
        _ = try state.apply(FleetStatusSamples.data([
            "kind": "resync", "cursor": "base", "final": true, "agents": agents,
        ]))
        state.countRowDecodesForTesting = true
        let applied = try state.apply(FleetStatusSamples.data([
            "kind": "changes", "cursor": "changed", "final": true,
            "agents": [["agentId": "agent-399", "pendingAskCount": 7]],
        ]))
        let rows = try #require(applied)
        #expect(rows.count == agents.count)
        #expect(rows.last?.pendingAskCount == 7)
        #expect(state.rowDecodesForTesting == 1)
    }

    @Test func aPollCannotRebaseRowsHeldAtAWatchCursor() throws {
        var state = FleetStatusWatch()
        _ = try state.apply(FleetStatusSamples.watch("resync"))
        try state.seed(FleetStatusSamples.data([
            "token": "newer-poll", "unchanged": false,
            "agents": [["agentId": "agent_fdc3c6eb4b068f4f", "residence": NSNull(),
                        "work": ["campaigns": 99]]],
        ]))
        let resumed = try state.apply(FleetStatusSamples.data([
            "kind": "changes", "cursor": "00000000000000000000000000000000:8", "final": true, "agents": [],
        ]))
        #expect(resumed?.first?.work?.campaigns == 0)
        #expect(resumed?.first?.residence?.session == "ses_caller")
        #expect(state.cursor == "00000000000000000000000000000000:8")
    }

    @Test func lateListReadKeepsNewerWatchRowsAndTheirResumeCursor() throws {
        let identity = Data(#"{"incarnation":"id","generation":1,"token":"id:1","unchanged":false,"agents":[{"agentId":"agent_fdc3c6eb4b068f4f","displayName":"Ada","tag":"ada","labels":[],"role":"assistant"}]}"#.utf8)
        let core = Data(#"{"token":"core:1","unchanged":false,"agents":[{"agentId":"agent_fdc3c6eb4b068f4f","residence":null}]}"#.utf8)
        var current = AgentFleetJoinCache()
        _ = try current.update(identity: .success(identity), residence: .success(core))
        var pendingRead = current
        _ = try current.applyStatusNotice(FleetStatusSamples.watch("resync"))
        _ = try current.applyStatusNotice(FleetStatusSamples.watch("changes"))
        _ = try pendingRead.update(identity: .success(identity), residence: .success(core))
        pendingRead.keepWatchedCore(from: current)
        #expect(pendingRead.snapshot?.rows.first?.board?.statusText == "Watching")
        #expect(pendingRead.snapshot?.rows.first?.residence?.session == "ses_caller")
        #expect(pendingRead.statusWatchRequest["cursor"] as? String == "00000000000000000000000000000000:2")
    }

    @Test func samplesReplacePatchAndRemoveWithoutLosingHeldFields() throws {
        var state = FleetStatusWatch()
        let initialRows = try state.apply(FleetStatusSamples.watch("resync"))
        let initial = try #require(initialRows)
        #expect(initial.count == 1)
        let changedRows = try state.apply(FleetStatusSamples.watch("changes"))
        let changed = try #require(changedRows)
        #expect(changed[0].residence?.session == "ses_caller")
        #expect(changed[0].board?.statusText == "Watching")
        #expect(changed[0].latestActivityMs == 1_700_000_000_000)
        #expect(changed[0].work?.campaigns == 0)
        #expect(state.cursor == "00000000000000000000000000000000:2")
        #expect(try state.apply(FleetStatusSamples.watch("removed"))?.isEmpty == true)
        #expect(state.cursor == "00000000000000000000000000000000:3")
        #expect(try state.apply(FleetStatusSamples.watch("resync"))?.count == 1)
    }

    @Test func nullClearsFieldsFullRowsEnterAndResyncReplaces() throws {
        var state = FleetStatusWatch()
        _ = try state.apply(FleetStatusSamples.watch("resync"))
        let patchedRows = try state.apply(FleetStatusSamples.data([
            "kind": "changes", "cursor": "epoch:4", "final": true,
            "agents": [["agentId": "agent_fdc3c6eb4b068f4f", "residence": NSNull(),
                        "board": NSNull(), "work": NSNull(), "pendingAskCount": NSNull()],
                       ["agentId": "entered", "residence": ["harness": "opencode", "state": "active"],
                        "work": ["masons": 1, "sidekicks": 2, "consults": 3, "campaigns": 4]]],
        ]))
        let rows = try #require(patchedRows)
        #expect(rows.map(\.agentId) == ["agent_fdc3c6eb4b068f4f", "entered"])
        #expect(rows[0].residence == nil)
        #expect(rows[0].board == nil)
        #expect(rows[0].work == nil)
        #expect(rows[0].pendingAskCount == nil)
        #expect(rows[0].activity == "unknown")
        #expect(rows[1].work?.campaigns == 4)
        #expect(try state.apply(FleetStatusSamples.watch("resync"))?.map(\.agentId) == ["agent_fdc3c6eb4b068f4f"])
    }

    @Test func splitSampleCommitsOnlyTheFinalChunkAndReconnectReplaysTheBatch() throws {
        let chunks = try #require(JSONSerialization.jsonObject(with: FleetStatusSamples.watch("split")) as? [[String: Any]])
        #expect(chunks.count > 1)
        let total = chunks.reduce(0) { $0 + ($1["agents"] as! [Any]).count }
        var state = FleetStatusWatch()
        _ = try state.apply(FleetStatusSamples.watch("resync"))
        let heldCursor = state.cursor
        #expect(try state.apply(FleetStatusSamples.data(chunks[0])) == nil)
        #expect(state.cursor == heldCursor)
        state.reconnect()
        #expect(state.request["cursor"] as? String == heldCursor)
        for chunk in chunks.dropLast() {
            #expect(try state.apply(FleetStatusSamples.data(chunk)) == nil)
            #expect(state.cursor == heldCursor)
        }
        let completedRows = try state.apply(FleetStatusSamples.data(chunks.last!))
        let complete = try #require(completedRows)
        #expect(complete.count == total + 1)
        #expect(Set(complete.map(\.agentId)).count == total + 1)
        #expect(complete.first?.agentId == "agent_fdc3c6eb4b068f4f")
        #expect(state.cursor == chunks.last?["cursor"] as? String)
    }

    @Test func servedJoinMatchesEveryProducerFieldAndUnchangedKeepsRows() throws {
        let success = try #require(FleetStatusSamples.object("join")["success"] as? [String: Any])
        var cache = AgentFleetJoinCache()
        let identity = try FleetStatusSamples.data(success["identityReply"]!)
        let full = try cache.update(identity: .success(identity), residence: .success(FleetStatusSamples.data(success["coreReply"]!)))
        #expect(try FleetStatusSamples.canonical(JSONEncoder().encode(full.rows)) == FleetStatusSamples.data(success["expectedJoinedRows"]!))
        let core = try #require(FleetStatusSamples.object("core-served")["unchanged"] as? [String: Any])
        let unchanged = try FedManagementClient.decodeReply(body: FleetStatusSamples.data(core), method: FedOperation.fleetStatus.rawValue)
        let next = try cache.update(identity: .success(identity), residence: .success(unchanged))
        #expect(next.rows == full.rows)
        #expect(cache.request(for: .residence)["token"] as? String == "ece4b0dd8da49ef5:1")
    }
}

private actor StatusComputer: ManagementClient {
    private var coreRefuses = false
    private var queued: [String: [ScriptedWatch]] = [:]
    private(set) var calls: [String] = []
    private(set) var params: [[String: String]] = []
    private(set) var opens: [String] = []
    private(set) var cursors: [String?] = []

    func refuseCore() { coreRefuses = true }
    func queue(_ watch: ScriptedWatch, _ operation: FedOperation) {
        queued[operation.rawValue, default: []].append(watch)
    }
    func call(method: String, params: [String: any Sendable]) throws -> Data {
        calls.append(method)
        self.params.append(params.compactMapValues { $0 as? String })
        if method == FedOperation.agentFleetIdentity.rawValue {
            return Data(#"{"incarnation":"id","generation":1,"token":"id:1","unchanged":false,"agents":[{"agentId":"agent_fdc3c6eb4b068f4f","displayName":"Ada","tag":"ada","labels":[],"role":"assistant"}]}"#.utf8)
        }
        if method == FedOperation.agentWhereMany.rawValue { return Data(#"{"agents":[]}"#.utf8) }
        guard method == FedOperation.fleetStatus.rawValue else {
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
        if coreRefuses { throw ManagementCallError(message: "not available", code: "not_exposed") }
        if params["token"] as? String == "core:1" {
            return Data(#"{"token":"core:1","unchanged":true}"#.utf8)
        }
        return Data(#"{"token":"core:1","unchanged":false,"agents":[{"agentId":"agent_fdc3c6eb4b068f4f","residence":null}]}"#.utf8)
    }
    func watch(method: String, params: [String: any Sendable]) throws -> any ManagementWatch {
        opens.append(method)
        if method == FedOperation.fleetStatusWatch.rawValue { cursors.append(params["cursor"] as? String) }
        guard queued[method]?.isEmpty == false else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return queued[method]!.removeFirst()
    }
}

@MainActor struct FleetStatusStoreTests {
    @Test(arguments: [false, true])
    func watchStatusChangesTheOpenPageWithoutReplacingItsChat(hasChat: Bool) async throws {
        let computer = StatusComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch, .fleetStatusWatch)
        let coordinator = HomeShellLiveCoordinator(client: computer, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        home.view.layoutIfNeeded()
        coordinator.attach(to: home)
        try #require(await coordinator.pollOnce())
        coordinator.setSceneState(.foregroundInactive)
        defer { coordinator.setSceneState(.background) }
        try #require(await WatchTestSupport.eventually { await computer.cursors.count == 1 })

        let id = "agent_fdc3c6eb4b068f4f"
        let residence: Any = hasChat ? ["harness": "opencode", "session": "old-chat", "state": "active"] : NSNull()
        watch.send(WatchTestSupport.notice([
            "kind": "resync", "cursor": "start:1", "final": true,
            "agents": [["agentId": id, "residence": residence]],
        ]))
        // Mount the chat after the initial watch row has replaced the poll's row.
        let board = try #require(coordinator.boardController(for: id) as? AgentBoardPageController)
        let originalState = hasChat ? "Idle" : "Not running"
        try #require(await WatchTestSupport.eventually { board.source.stateLine(now: .now).text == originalState })
        home.revealChat(animated: false)
        try #require(await WatchTestSupport.eventually {
            home.children.contains { $0 is EmptyChatPane || $0 is AlfonChatViewController }
                && coordinator.sessionRouteLookupCount == 0
                && coordinator.directoryChatLookupCount == 0
        })
        let chat = coordinator.chatController(for: id)
        if hasChat { #expect((chat as? AlfonChatViewController)?.session == "old-chat") }
        else { #expect(chat is EmptyChatPane) }
        func dockLabel() -> String? {
            home.dock.subviews.flatMap(\.subviews).first { $0.isAccessibilityElement }?.accessibilityLabel
        }

        watch.send(WatchTestSupport.notice([
            "kind": "changes", "cursor": "start:2", "final": true,
            "agents": [["agentId": id, "status": ChatStartSamples.failed]],
        ]))
        try #require(await WatchTestSupport.eventually { board.source.stateLine(now: .now).text == "Chat didn't start" })
        try #require(await WatchTestSupport.eventually { dockLabel() == "Ada, Chat didn't start" })
        #expect(coordinator.chatController(for: id) === chat)
        if let mounted = chat as? AlfonChatViewController {
            #expect(mounted.chatStartStatus?.state == .failed)
        } else {
            #expect(ChatScreenSupport.words(in: chat.view) == ["Its chat didn't start", ChatStartSamples.failedText])
        }

        watch.send(WatchTestSupport.notice([
            "kind": "changes", "cursor": "start:3", "final": true,
            "agents": [["agentId": id, "status": NSNull()]],
        ]))
        try #require(await WatchTestSupport.eventually { board.source.stateLine(now: .now).text == originalState })
        try #require(await WatchTestSupport.eventually { dockLabel() == "Ada" })
        #expect(coordinator.chatController(for: id) === chat)
        #expect(chat.parent === home)
        if let mounted = chat as? AlfonChatViewController {
            #expect(mounted.chatStartStatus == nil)
        } else {
            #expect(ChatScreenSupport.words(in: chat.view) == ["No chat to show", "Not running"])
        }
    }

    /// The mark is this phone's own: its chat was opened here, or it wasn't.
    @Test func aFailedReplyStandsOnTheFonsosLineUntilItsChatIsOpened() async throws {
        let computer = StatusComputer(), watch = ScriptedWatch(), settings = MemorySettings()
        await computer.queue(watch, .fleetStatusWatch)
        let coordinator = HomeShellLiveCoordinator(client: computer, routeRegistry: SessionRouteRegistry(), fleetCache: nil,
                                                   failedTurnsSeen: FailedTurnsSeen(defaults: settings))
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        home.view.layoutIfNeeded()
        coordinator.attach(to: home)
        try #require(await coordinator.pollOnce())
        coordinator.setSceneState(.foregroundInactive)
        defer { coordinator.setSceneState(.background) }
        try #require(await WatchTestSupport.eventually { await computer.cursors.count == 1 })

        let id = "agent_fdc3c6eb4b068f4f", stopped = "Stopped by an error"
        var sent = 0
        func send(_ members: [String: Any], kind: String = "changes") {
            sent += 1
            watch.send(WatchTestSupport.notice(["kind": kind, "cursor": "failed:\(sent)", "final": true,
                                                "agents": [members.merging(["agentId": id]) { $1 }]]))
        }
        func failed(at ms: Int) -> [String: Any] {
            ["last_turn_failed": ["at_ms": ms, "code": "model_error", "in_a_row": 1, "message": "Fixture error"]]
        }
        send(["residence": ["harness": "opencode", "session": "chat", "state": "active"]].merging(failed(at: 1_000)) { $1 },
             kind: "resync")
        let board = try #require(coordinator.boardController(for: id) as? AgentBoardPageController)
        func line() -> String { board.source.stateLine(now: .now).text }
        func dockLabel() -> String? {
            home.dock.subviews.flatMap(\.subviews).first { $0.isAccessibilityElement }?.accessibilityLabel
        }
        try #require(await WatchTestSupport.eventually { line() == stopped && dockLabel() == "Ada, \(stopped)" })

        let chat = try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
        #expect(line() == stopped, "a chat that was only made isn't open")
        chat.showPage(true)
        try #require(await WatchTestSupport.eventually { line() == "Idle" && dockLabel() == "Ada" })
        chat.showPage(false)

        // The next reply failed as well, and the one after it didn't.
        send(failed(at: 2_000))
        try #require(await WatchTestSupport.eventually { line() == stopped })
        send(["activity": "busy"])
        try #require(await WatchTestSupport.eventually { line() == "Working" })
        send(["activity": "idle", "last_turn_failed": NSNull()])
        try #require(await WatchTestSupport.eventually { line() == "Idle" })

        // One in the chat that is open is seen at once, also after a restart.
        chat.showPage(true)
        send(failed(at: 3_000))
        try #require(await WatchTestSupport.eventually {
            FailedTurnsSeen(defaults: settings).hasSeen(AgentTurnFailure(atMs: 3_000), of: id)
        })
        #expect(line() == "Idle")
        #expect(!FailedTurnsSeen(defaults: settings).hasSeen(AgentTurnFailure(atMs: 3_001), of: id))
    }

    @Test func anUnavailableStatusReadKeepsWarmRowsMarkedStale() async throws {
        let computer = StatusComputer()
        let store = AgentFleetStore(client: computer)
        let full = try await store.fetch()
        await computer.refuseCore()
        let stale = try await store.fetch()
        #expect(stale.rows == full.rows)
        #expect(stale.staleSources == [.residence])
        let calls = await computer.calls
        #expect(calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count == 2)
        #expect(calls.filter { $0 == FedOperation.agentFleetIdentity.rawValue }.count == 2)
        #expect(calls.filter { $0 == FedOperation.agentWhereMany.rawValue }.count == 2)
        #expect(calls.count == 6)
    }

    @Test func anOverlappingWatchLifetimeDoesNotResumeTheStatusPollEarly() async throws {
        let computer = StatusComputer()
        await computer.queue(ScriptedWatch(), .fleetStatusWatch)
        await computer.queue(ScriptedWatch(), .fleetStatusWatch)
        let store = AgentFleetStore(client: computer)
        _ = try await store.fetch()
        let first = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await computer.cursors.count == 1 })
        let second = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await computer.cursors.count == 2 })
        await WatchTestSupport.settle()
        first.cancel()
        await first.value
        let before = await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count
        _ = try await store.fetch()
        #expect(await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count == before)
        second.cancel()
        await second.value
        _ = try await store.fetch()
        #expect(await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count == before + 1)
    }

    @Test func aRefusedStatusWatchKeepsPollingStatusWithItsToken() async throws {
        let computer = StatusComputer()
        let store = AgentFleetStore(client: computer)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await computer.opens.contains(FedOperation.fleetStatusWatch.rawValue) })
        await WatchTestSupport.settle()
        _ = try await store.fetch()
        let calls = await computer.calls
        let params = await computer.params
        let status = calls.indices.filter { calls[$0] == FedOperation.fleetStatus.rawValue }
        #expect(status.count == 2)
        let last = try #require(status.last)
        #expect(params[last]["token"] == "core:1")
        task.cancel()
        await task.value
    }

    @Test func watchPausesStatusPollResumesCursorAndFallsBackOnlyToStatus() async throws {
        let computer = StatusComputer()
        let first = ScriptedWatch(), second = ScriptedWatch()
        await computer.queue(first, .fleetStatusWatch)
        await computer.queue(second, .fleetStatusWatch)
        let store = AgentFleetStore(client: computer)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await computer.cursors.count == 1 })
        first.send(.notice(try FleetStatusSamples.watch("resync")))
        first.send(.notice(try FleetStatusSamples.watch("changes")))
        #expect(await WatchTestSupport.eventually { store.snapshot?.rows.first?.board?.statusText == "Watching" })
        let before = await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count
        _ = try await store.fetch()
        #expect(await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count == before)
        #expect(store.snapshot?.rows.first?.board?.statusText == "Watching")
        first.send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost))
        #expect(await WatchTestSupport.eventually { await computer.cursors.count == 2 })
        #expect(await computer.cursors == [nil, "00000000000000000000000000000000:2"])
        second.send(WatchTestSupport.ended(ManagementWatchEnd.notExposed))
        await WatchTestSupport.settle()
        _ = try await store.fetch()
        #expect(await computer.calls.filter { $0 == FedOperation.fleetStatus.rawValue }.count == before + 1)
        #expect(store.snapshot?.rows.first?.board?.statusText == "Watching")
        task.cancel()
        await task.value
    }
}
