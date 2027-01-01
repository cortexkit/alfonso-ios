import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer running three agents, each with a board at a version the test
/// moves, and serving the board versions watch: each open takes the next
/// queued outcome, a watch or a refusal. A version check or a board read can
/// be held at the computer until the test releases it; its answer is the one
/// that stood when it arrived.
private actor WatchedBoardComputer: ManagementClient {
    static let sessionByAgent = ["a": "ses_a", "b": "ses_b", "c": "ses_c"]

    private var versions: [String: String]
    private var sendsNativeReplies = false
    private(set) var versionChecks = 0
    /// Every `board.state` call, answered `unchanged` or not.
    private(set) var stateReads = 0
    /// The session of every `board.state` call, answered `unchanged` or not,
    /// in the order the calls arrived.
    private(set) var readSessions: [String] = []
    /// The session of each `board.state` call answered with a whole board
    /// rather than `unchanged`, in the order the calls arrived.
    private(set) var fullReads: [String] = []
    /// The field names of each board watch's body, in order.
    private(set) var watchBodies: [[String]] = []
    private var outcomes: [Result<ScriptedWatch, ManagementWatchEnd>] = []
    private var failsNextCheck = false
    private var holdsNextCheck = false
    private var heldCheck: CheckedContinuation<Void, Never>?
    private var heldReadSession: String?
    private var heldRead: CheckedContinuation<Void, Never>?
    private var measuredReads: [String: Int]?
    private let projects = ProjectsFixtureClient()

    init(versions: [String: String] = ["ses_a": "v1", "ses_b": "v1", "ses_c": "v1"]) {
        self.versions = versions
    }

    func queue(_ watch: ScriptedWatch) { outcomes.append(.success(watch)) }
    func queueRefusal(_ reason: String) { outcomes.append(.failure(ManagementWatchEnd(reason: reason))) }
    func move(_ session: String, to version: String) { versions[session] = version }
    func switchToNativeReplies() { sendsNativeReplies = true }
    func failNextCheck() { failsNextCheck = true }
    func holdNextCheck() { holdsNextCheck = true }
    var checkIsHeld: Bool { heldCheck != nil }
    func releaseCheck() { heldCheck?.resume(); heldCheck = nil }
    func holdNextRead(of session: String) { heldReadSession = session }
    var readIsHeld: Bool { heldRead != nil }
    func releaseRead() { heldRead?.resume(); heldRead = nil }

    func beginMeasuringReads() { measuredReads = [:] }
    func endMeasuringReads() -> [String: Int] {
        defer { measuredReads = nil }
        return measuredReads ?? [:]
    }

    func reads(of session: String) -> Int { fullReads.filter { $0 == session }.count }
    /// Every read of the session's board, including those answered
    /// `unchanged`.
    func allReads(of session: String) -> Int { readSessions.filter { $0 == session }.count }

    static func reply(session: String, version: String) -> Data {
        let seq = Int(version.dropFirst()) ?? 0
        return FleetTestReplies.data([
            "roomId": "rm_\(session)", "sessionId": session, "vocabulary": "v1",
            "servedSeq": seq, "version": version, "lanes": ["status"],
            "blocks": [[
                "blockId": "status.main", "lane": "status", "kind": "status", "rev": seq,
                "props": ["text": "Working \(seq)"], "digest": ["title": "Working"],
            ]],
        ])
    }

    private static var rows: [[String: Any]] {
        sessionByAgent.keys.sorted().map { agent in
            ["agentId": agent, "displayName": agent.uppercased(),
             "residence": ["harness": "opencode", "state": "active", "session": sessionByAgent[agent]!]]
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if FedManagementClient.moduleSource(for: method).isPrefrontal {
            measuredReads?[method, default: 0] += 1
        }
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(Self.rows, method: method)
        case FedOperation.boardVersions.rawValue:
            versionChecks += 1
            if failsNextCheck {
                failsNextCheck = false
                throw ManagementCallError(message: "the check didn't reach the computer")
            }
            let agents = params["agentIds"] as? [String] ?? []
            let reply = FleetTestReplies.data(["boards": agents.compactMap { agent -> [String: Any]? in
                guard let session = Self.sessionByAgent[agent] else { return nil }
                if sendsNativeReplies { return ["agentId": agent, "version": versions[session] ?? "v0"] }
                return ["agentId": agent, "session": session, "version": versions[session] ?? "v0"]
            }])
            if holdsNextCheck {
                holdsNextCheck = false
                await withCheckedContinuation { heldCheck = $0 }
            }
            return reply
        case FedOperation.boardState.rawValue:
            stateReads += 1
            guard let agent = params["agentId"] as? String, let session = Self.sessionByAgent[agent] else {
                throw ManagementCallError(message: "Missing fixture agent")
            }
            readSessions.append(session)
            let version = versions[session] ?? "v0"
            if params["ifVersion"] as? String == version {
                return FleetTestReplies.data(["unchanged": true, "version": version])
            }
            fullReads.append(session)
            let reply = sendsNativeReplies ? FleetTestReplies.data([
                "agentId": agent, "version": version, "vocabulary": "board-wire-v1",
                "servedSeq": 0, "blocks": [], "laneBlocks": [], "servedBlocks": 0, "totalBlocks": 0,
            ]) : Self.reply(session: session, version: version)
            if heldReadSession == session {
                heldReadSession = nil
                await withCheckedContinuation { heldRead = $0 }
            }
            return reply
        default:
            return try await projects.call(method: method, params: params)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.boardVersionsWatch.rawValue else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        watchBodies.append(params.keys.sorted())
        guard !outcomes.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return try outcomes.removeFirst().get()
    }
}

@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    await WatchTestSupport.eventually(condition)
}

private func boardNotice(_ file: String) throws -> ManagementWatchEvent {
    .notice(try CoreWatchVectors.data("board.versions_watch/\(file)"))
}

/// Whether a watch covers a board, for a model's poll to ask.
@MainActor private final class Cover {
    var covers = true
}

/// One board model's reads: one at a time, never replaced by an older
/// background read, and left to an open watch after the first.
@MainActor
struct BoardModelWatchTests {
    private static func summary(_ session: String) throws -> BoardSummary {
        let raw: [String: Any] = ["harness": "opencode", "session": session, "displayName": "A"]
        return try JSONDecoder().decode(BoardSummary.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    /// A refresh asked for while a read runs doesn't start a second read
    /// beside it. One more read follows the running one however many were
    /// asked for, since the running read may have left before the change the
    /// caller knows of.
    /// A page whose agent moved to a new session makes a new board model,
    /// and hands it the watch's word for its board as it did the first one.
    @Test func aNewBoardModelGetsTheWatchsWord() throws {
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: FleetTestReplies.data([
            "agentId": "a", "displayName": "A", "tag": "a", "role": "head", "labels": [],
        ]))
        func row(_ session: String) throws -> AgentFleetRow {
            AgentFleetRow(identity: identity, core: try JSONDecoder().decode(
                AgentFleetCoreRow.self, from: FleetTestReplies.data([
                    "agentId": "a", "residence": ["harness": "opencode", "state": "active", "session": session],
                ])))
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vouched-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = AgentPageSource(
            row: try row("ses_a"), client: WatchedBoardComputer(), snapshots: BoardSnapshotStore(directory: directory))
        let revision = BoardRevision(session: "ses_a", version: "v1")
        source.watchVouchedBoardRevision = { revision }
        #expect(source.board?.watchVouchedRevision?() == revision, "setup: the first board model didn't get the watch's word")

        source.update(row: try row("ses_b"), needsYou: nil, creature: nil)
        #expect(source.board?.summary?.session == "ses_b", "setup: the page kept its first board")
        #expect(source.board?.watchVouchedRevision?() == revision, "the new board model lost the watch's word")
    }

    @Test func refreshesRunOneAtATimeAndOneMoreFollowsARunningRead() async throws {
        let computer = WatchedBoardComputer()
        let model = BoardDetailViewModel(agentID: "a", summary: try Self.summary("ses_a"), client: computer)
        await computer.holdNextRead(of: "ses_a")
        let first = Task { await model.refresh() }
        #expect(await eventually { await computer.readIsHeld })
        await computer.move("ses_a", to: "v2")
        await model.refresh()
        await model.refresh()
        #expect(await computer.stateReads == 1, "a read started while another ran")
        await computer.releaseRead()
        await first.value
        #expect(await computer.stateReads == 2, "the read asked for during the first didn't follow it, once")
        #expect(model.heldVersion == "v2")
    }

    /// A board the home screen read in the background is handed over only if
    /// the page started no read of its own since that read began.
    @Test func aBackgroundReadIsNotTakenOverAReadThePageStartedSince() async throws {
        let stale = WatchedBoardComputer()
        guard case let .board(state, reply, version) = try await stale.boardStateRead(agentID: "a")
        else { Issue.record("the sample wasn't read as a whole board"); return }
        let model = BoardDetailViewModel(
            agentID: "a", summary: try Self.summary("ses_a"), client: WatchedBoardComputer(versions: ["ses_a": "v2"]))
        let before = model.readsStarted
        await model.refresh()
        #expect(!model.adopt(state, reply: reply, version: version, ifNoReadSince: before),
                "an older background read replaced the page's own newer read")
        #expect(model.heldVersion == "v2")
        #expect(model.adopt(state, reply: reply, version: version, ifNoReadSince: model.readsStarted))
        #expect(model.heldVersion == "v1")
    }

    /// While a watch covers the board, the poll reads once, when it starts,
    /// and then leaves the board to the watch; it reads again on the interval
    /// once the watch stops covering it.
    @Test func whileAWatchCoversTheBoardThePollReadsOnlyWhenItStarts() async throws {
        let computer = WatchedBoardComputer()
        let model = BoardDetailViewModel(agentID: "a", summary: try Self.summary("ses_a"), client: computer)
        let cover = Cover()
        model.leavesPollToWatch = { cover.covers }
        model.startPolling(owner: "test", interval: .milliseconds(10))
        #expect(await eventually { await computer.stateReads == 1 }, "the poll didn't read when it started")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await computer.stateReads == 1, "the poll read again while a watch covered the board")
        cover.covers = false
        #expect(await eventually { await computer.stateReads >= 3 },
                "the poll didn't read again once the watch stopped covering the board")
        model.stopPolling(owner: "test")
    }
}

/// The home screen's board versions watch: each notice reads the board on
/// screen and starts a check of the versions of that computer's boards, each
/// paced to the poll it stands in for, and while the watch is open the
/// fifteen-second check skips that computer.
@MainActor
struct BoardWatchTests {
    @Test func homeReconnectReadsOnlyChangedOffscreenBoardsInTenSeconds() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        let computer = shown.computer
        let coordinator = shown.coordinator
        let projects = ProjectsViewModel(client: computer)
        projects.captureReconciliationForTesting = { _, _ in }
        defer {
            projects.stopPolling()
            coordinator.stopPolling()
            shown.stop()
        }
        // Prime the off-screen boards on the old connection, then let one
        // board change while the scripted watch is disconnected.
        await coordinator.refreshBoardsInBackground()
        let changed = try other(than: shown.controller).session
        let unchanged = try #require(WatchedBoardComputer.sessionByAgent.values.first {
            $0 != shown.session && $0 != changed
        })
        let changedBefore = await computer.allReads(of: changed)
        let unchangedBefore = await computer.allReads(of: unchanged)
        try #require(changedBefore == 1 && unchangedBefore == 1, "\(changedBefore) and \(unchangedBefore) reads")
        await computer.move(changed, to: "v2")
        let reconnected = ScriptedWatch([try boardNotice("full.json")])
        await computer.queue(reconnected)

        await computer.beginMeasuringReads()
        shown.watch.send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost))
        shown.controller.onVisibilityChanged?(true)
        projects.startPolling()
        try await Task.sleep(for: .seconds(10))
        let reads = await computer.endMeasuringReads()
        let breakdown = reads.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        print("Home reconnect prefrontal reads in 10 seconds: \(reads.values.reduce(0, +)) (\(breakdown))")
        #expect(await computer.watchBodies.count == 2)
        #expect(await computer.allReads(of: changed) == changedBefore + 1)
        #expect(await computer.allReads(of: unchanged) == unchangedBefore)
        #expect(reads[FedOperation.boardVersions.rawValue, default: 0] > 0)
    }

    /// The poll and a notice can each start a pass, and the second then begins while the first still reads.
    @Test(arguments: [false, true]) func twoPassesAtOnceReadEachBoardOnce(_ changesMeanwhile: Bool) async throws {
        let computer = WatchedBoardComputer(), (coordinator, _) = await home(computer), now = Date()
        defer { coordinator.stopPolling() }
        await computer.holdNextRead(of: "ses_b")
        let first = Task { await coordinator.refreshBoardsInBackground(now: now) }
        try #require(await eventually { await computer.readIsHeld })
        if changesMeanwhile { await computer.move("ses_b", to: "v2") }
        await coordinator.refreshBoardsInBackground(now: now.addingTimeInterval(60))
        await computer.releaseRead()
        await first.value
        #expect(await computer.allReads(of: "ses_c") == 1)
        #expect(await computer.allReads(of: "ses_b") == (changesMeanwhile ? 2 : 1), "only a newer version is a reason to read again")
    }

    @Test func aFocusedAgentsBoardIsPrefetchedWhileIPadShowsTheGrid() async throws {
        let computer = WatchedBoardComputer()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("grid-board-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = HomeShellLiveCoordinator(
            client: computer, boardSnapshots: BoardSnapshotStore(directory: directory), fleetCache: nil)
        let pad = PadShellViewController(pageProvider: coordinator, attention: AttentionModel(), openAsk: { _ in })
        coordinator.attach(to: pad)
        pad.loadViewIfNeeded()
        #expect(await coordinator.pollOnce())
        #expect(pad.showsGrid)
        let focus = try #require(pad.focusedAgentID)
        let session = try #require(WatchedBoardComputer.sessionByAgent[focus])
        await coordinator.refreshBoardsInBackground(now: Date())
        #expect(await computer.reads(of: session) == 1, "a rail highlight with no mounted page must not skip the board")
    }

    private func home(
        _ computer: WatchedBoardComputer, boardNoticeGap: Duration = .zero, shownBoardNoticeGap: Duration = .zero
    ) async -> (HomeShellLiveCoordinator, HomeViewController) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("board-watch-\(UUID().uuidString)", isDirectory: true)
        let coordinator = HomeShellLiveCoordinator(
            client: computer, boardSnapshots: BoardSnapshotStore(directory: directory), fleetCache: nil,
            boardNoticeGap: boardNoticeGap, shownBoardNoticeGap: shownBoardNoticeGap)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        return (coordinator, controller)
    }

    /// An agent other than the one the dock rests on, with its session.
    private func other(than controller: HomeViewController) throws -> (agent: String, session: String) {
        let focused = try #require(controller.focusedAgentID)
        let agent = try #require(WatchedBoardComputer.sessionByAgent.keys.sorted().first { $0 != focused })
        return (agent, WatchedBoardComputer.sessionByAgent[agent]!)
    }

    /// Opens the board watch and waits for its first notice's check.
    private func openWatch(_ coordinator: HomeShellLiveCoordinator, _ computer: WatchedBoardComputer,
                           checksBefore: Int) async throws -> ScriptedWatch {
        let watch = ScriptedWatch()
        await computer.queue(watch)
        coordinator.setSceneState(.foregroundActive)
        #expect(await eventually { await computer.watchBodies.count == 1 }, "the board watch didn't open")
        watch.send(try boardNotice("full.json"))
        #expect(await eventually { await computer.versionChecks == checksBefore + 1 })
        await WatchTestSupport.settle()
        return watch
    }

    /// The watch opens with an empty body, which means every board the
    /// computer serves, and each notice of either shape starts one check.
    @Test func eachBoardNoticeChecksThatComputersBoardVersions() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, _) = await home(computer)
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)
        #expect(await computer.watchBodies == [[]], "the watch opened with a body")
        watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await computer.versionChecks == 2 }, "a change didn't check the versions")
        coordinator.stopWatches()
    }

    /// Board notices on one computer start version checks at least the gap
    /// apart, here one second: a notice a moment after a check waits for the
    /// gap, then one check covers it.
    @Test func boardNoticesSoonerThanTheGapShareOneCheck() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, _) = await home(computer, boardNoticeGap: .seconds(1))
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)
        watch.send(try boardNotice("changes.json"))
        watch.send(try boardNotice("changes.json"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await computer.versionChecks == 1, "a notice a moment after a check wasn't paced")
        #expect(await eventually { await computer.versionChecks == 2 }, "the paced check never came")
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await computer.versionChecks == 2, "the two paced notices were checked more than once")
        coordinator.stopWatches()
    }

    /// A board on screen under an open board watch. It holds the home
    /// screen's controller, which the coordinator holds only weakly: without
    /// it there is no focused agent, so no board on screen to read.
    private struct ShownBoard {
        let computer: WatchedBoardComputer
        let coordinator: HomeShellLiveCoordinator
        let controller: HomeViewController
        let page: AgentBoardPageController
        let watch: ScriptedWatch
        let session: String

        @MainActor func stop() {
            page.source.setPolling(false)
            coordinator.stopWatches()
        }
    }

    /// The board on screen, polling as its appearance starts it, and the
    /// watch open with its first notice checked.
    private func shownBoardUnderWatch(
        boardNoticeGap: Duration, shownBoardNoticeGap: Duration = .zero
    ) async throws -> ShownBoard {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(
            computer, boardNoticeGap: boardNoticeGap, shownBoardNoticeGap: shownBoardNoticeGap)
        let focused = try #require(controller.focusedAgentID)
        let session = try #require(WatchedBoardComputer.sessionByAgent[focused])
        let page = try #require(coordinator.boardController(for: focused) as? AgentBoardPageController)
        page.source.setPolling(true)
        #expect(await eventually { await computer.reads(of: session) == 1 })
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)
        return ShownBoard(
            computer: computer, coordinator: coordinator, controller: controller, page: page,
            watch: watch, session: session)
    }

    /// A notice reads the board on screen at once, though the check of every
    /// board's version that it also starts waits for its gap. The page stays
    /// as fresh as its own poll kept it, while the costlier check runs no
    /// more often than the fifteen-second check it stands in for.
    @Test func aNoticeReadsTheShownBoardWithoutWaitingForTheNextCheck() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .seconds(30))
        await shown.computer.move(shown.session, to: "v2")
        shown.watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await shown.computer.reads(of: shown.session) == 2 },
                "the board on screen waited for the next check of every board")
        #expect(await eventually { shown.page.source.board?.heldVersion == "v2" })
        #expect(await shown.computer.versionChecks == 1, "a notice soon after a check wasn't paced")
        shown.stop()
    }

    @Test func aWatchCheckReadsTheShownBoardOnceWhenItsSessionDisappears() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        defer { shown.stop() }
        let model = try #require(shown.page.source.board)
        try #require(model.heldRevision == BoardRevision(session: shown.session, version: "v1"))
        let compatibilityNotice = try Data(contentsOf: TestFolders.fixtures
            .appendingPathComponent("board-versions-v3.1/watch.json"))
        shown.watch.send(.notice(compatibilityNotice))
        #expect(await eventually { await shown.computer.versionChecks == 2 })
        await WatchTestSupport.settle()
        #expect(await shown.computer.reads(of: shown.session) == 1)

        await shown.computer.switchToNativeReplies()
        shown.watch.send(try boardNotice("changes.json"))
        let native = BoardRevision(session: nil, version: "v1")
        #expect(await eventually { model.heldRevision == native && model.watchVouchedRevision?() == native })
        #expect(await shown.computer.reads(of: shown.session) == 2)

        shown.watch.send(try boardNotice("changes.json"))
        #expect(await eventually {
            let checks = await shown.computer.versionChecks
            return checks == 4 && model.watchVouchedRevision?() == native
        })
        #expect(await shown.computer.reads(of: shown.session) == 2)
    }

    /// Reads of the board on screen that notices start are at least their
    /// gap apart, here eight seconds: notices a moment after one share a single
    /// read once the gap has passed. On a busy computer, that moment can last seconds.
    @Test func shownBoardReadsSoonerThanTheirGapShareOneRead() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .seconds(30), shownBoardNoticeGap: .seconds(8))
        await WatchTestSupport.settle()
        // The gap counts from a read that has just been made, however slow the computer was until here.
        let earlier = await shown.computer.stateReads
        shown.watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await shown.computer.stateReads > earlier }, "a notice started no read")
        let before = await shown.computer.stateReads
        shown.watch.send(try boardNotice("changes.json"))
        shown.watch.send(try boardNotice("changes.json"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await shown.computer.stateReads == before, "a notice a moment after a read wasn't paced")
        #expect(await eventually { await shown.computer.stateReads == before + 1 }, "the paced read never came")
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await shown.computer.stateReads == before + 1, "the two paced notices were read more than once")
        shown.stop()
    }

    /// Stopping the watches drops every board read that a notice started and
    /// that is still waiting out its pacing gap: once the watches stop, the
    /// background check and the pages' own polls cover the boards. A test
    /// can't tell a dropped read from a page's own poll, so this test reads
    /// the coordinator's source instead. It first shows that the scan fails on
    /// a stop that leaves the on-screen board's waiting read in place.
    @Test func stoppingTheWatchesDropsEveryWaitingBoardRead() throws {
        func wired(_ source: String) -> Bool {
            guard let start = source.range(of: "func stopWatches() {"),
                  let end = source.range(of: "\n    }", range: start.upperBound..<source.endIndex)
            else { return false }
            let body = source[start.upperBound..<end.lowerBound]
            return body.contains("boardNoticeChecks.cancel()") && body.contains("shownBoardNoticeReads.cancel()")
        }
        let good = """
                func stopWatches() {
                    watchTask?.cancel()
                    boardNoticeChecks.cancel()
                    shownBoardNoticeReads.cancel()
                }
            """
        #expect(wired(good))
        #expect(!wired(good.replacingOccurrences(of: "        shownBoardNoticeReads.cancel()\n", with: "")),
                "the check passes a stop that leaves a read of the board on screen waiting")
        let root = TestFolders.repository
        #expect(wired(try String(
            contentsOf: root.appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)))
    }

    /// While the watch is open the fifteen-second check leaves its computer
    /// out; once it closes, the next pass checks again.
    @Test func theFifteenSecondCheckLeavesAWatchedComputerToItsNotices() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, _) = await home(computer)
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)
        var now = Date().addingTimeInterval(100)
        await coordinator.refreshBoardsInBackground(now: now)
        #expect(await computer.versionChecks == 1, "the fifteen-second check asked a computer whose watch is open")

        watch.send(WatchTestSupport.ended("revoked"))
        #expect(await eventually {
            now += HomeShellLiveCoordinator.backgroundBoardCheckInterval + 1
            await coordinator.refreshBoardsInBackground(now: now)
            return await computer.versionChecks >= 2
        }, "the check didn't come back once the watch closed")
        coordinator.stopWatches()
    }

    /// A watch reports each change once, so a computer whose notice-started
    /// check didn't answer is checked by the next pass although its watch is
    /// open.
    @Test func aComputerWhoseNoticeCheckFailedIsCheckedByTheNextPass() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, _) = await home(computer)
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)
        await computer.failNextCheck()
        watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await computer.versionChecks == 2 })
        await WatchTestSupport.settle()
        await coordinator.refreshBoardsInBackground(now: Date().addingTimeInterval(100))
        #expect(await computer.versionChecks == 3,
                "a change the watch reported was left unread after its check failed")
        coordinator.stopWatches()
    }

    /// The page on screen leaves its reads to the watch, so a check that finds
    /// its board changed reads it at once.
    @Test func theShownBoardIsReadWhenANoticeCheckFindsItChanged() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(computer)
        let focused = try #require(controller.focusedAgentID)
        let session = try #require(WatchedBoardComputer.sessionByAgent[focused])
        let page = try #require(coordinator.boardController(for: focused) as? AgentBoardPageController)
        // The page polls while it is on screen, as its appearance starts it.
        page.source.setPolling(true)
        #expect(await eventually { page.source.board?.heldVersion == "v1" })
        #expect(await computer.reads(of: session) == 1)
        let watch = try await openWatch(coordinator, computer, checksBefore: 0)

        await computer.move(session, to: "v2")
        watch.send(try boardNotice("changes.json"))
        // A recorded request precedes decoding and adoption by the page.
        #expect(await eventually { page.source.board?.heldVersion == "v2" },
                "the board on screen wasn't read after its change was reported")
        #expect(await computer.reads(of: session) == 2)
        #expect(page.source.board?.heldVersion == "v2")
        page.source.setPolling(false)
        coordinator.stopWatches()
    }

    /// A board that comes back into view isn't read when its computer's
    /// watch vouches for the version it shows: the watch is open, its last
    /// check answered, and no notice has come in since. A dock flicked past
    /// many agents brings each board into view for a moment.
    @Test func aBoardTheWatchVouchesForIsntReadWhenItComesIntoView() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        let source = shown.page.source
        let before = await shown.computer.allReads(of: shown.session)
        source.setPolling(false)
        source.setPolling(true)
        await WatchTestSupport.settle()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await shown.computer.allReads(of: shown.session) == before, "a board the watch vouched for was read")
        #expect(source.board?.isPolling == true, "the page stopped polling")
        shown.stop()
    }

    /// A notice that came in since the last check withdraws the watch's
    /// word: here the check it starts waits out its gap, so the board coming
    /// into view is read.
    @Test func aBoardIsReadWhenANoticeCameInSinceTheLastCheck() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .seconds(30))
        let source = shown.page.source
        source.setPolling(false)
        await shown.computer.move(shown.session, to: "v2")
        shown.watch.send(try boardNotice("changes.json"))
        await WatchTestSupport.settle()
        #expect(await shown.computer.versionChecks == 1, "setup: the notice's check wasn't paced")

        source.setPolling(true)
        #expect(await eventually { await shown.computer.reads(of: shown.session) == 2 },
                "a board was taken as current with a change reported since the check")
        #expect(source.board?.heldVersion == "v2")
        shown.stop()
    }

    /// While a check that a notice started is still running, the watch
    /// vouches for nothing, so the board coming into view is read.
    @Test func aBoardIsReadWhileACheckIsRunning() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        let source = shown.page.source
        source.setPolling(false)
        await shown.computer.holdNextCheck()
        shown.watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await shown.computer.checkIsHeld }, "setup: the notice's check never started")
        let before = await shown.computer.allReads(of: shown.session)

        // The watch still covers the computer, so the page's poll leaves its
        // later reads to the watch: only its first read can read the board.
        source.setPolling(true)
        #expect(await eventually { await shown.computer.allReads(of: shown.session) == before + 1 },
                "a board was taken as current while a check was running")
        await shown.computer.releaseCheck()
        shown.stop()
    }

    /// A check that served another version than the one shown leaves the
    /// board to be read when it comes into view.
    @Test func aBoardWhoseCheckedVersionDiffersIsRead() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        let source = shown.page.source
        source.setPolling(false)
        await shown.computer.move(shown.session, to: "v2")
        shown.watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await shown.computer.versionChecks == 2 }, "setup: the notice's check never ran")
        await WatchTestSupport.settle()
        #expect(await shown.computer.reads(of: shown.session) == 1, "setup: the board was read while off screen")

        source.setPolling(true)
        #expect(await eventually { await shown.computer.reads(of: shown.session) == 2 },
                "a board was taken as current at a version the check didn't serve")
        shown.stop()
    }

    /// With the watch closed, it confirms no board's version, so a board that
    /// comes into view is read.
    @Test func aBoardIsReadWhenItsWatchIsClosed() async throws {
        let shown = try await shownBoardUnderWatch(boardNoticeGap: .zero)
        let source = shown.page.source
        source.setPolling(false)
        shown.coordinator.stopWatches()
        #expect(await eventually { source.leavesBoardPollToWatch?() == false },
                "setup: the watch still keeps the computer's boards current")
        let before = await shown.computer.allReads(of: shown.session)

        // Within the page's three-second poll interval, so only its first
        // read can have read the board.
        let start = ContinuousClock.now
        source.setPolling(true)
        var read = false
        while !read, ContinuousClock.now - start < .milliseconds(1500) {
            read = await shown.computer.allReads(of: shown.session) > before
            if !read { try? await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(read, "a board was taken as current with its watch closed")
        shown.stop()
    }

    /// A board watch refused on its first open tries again on a home section
    /// change, as the home screen's other watches do.
    @Test func aSectionChangeRetriesTheBoardWatch() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(computer)
        coordinator.setSceneState(.foregroundActive)
        #expect(await eventually { await computer.watchBodies.count == 1 })
        await WatchTestSupport.settle()
        await computer.queue(ScriptedWatch())
        controller.show(.rooms)
        #expect(await eventually { await computer.watchBodies.count == 2 },
                "a section change didn't let the refused board watch try again")
        coordinator.stopPolling()
        coordinator.stopWatches()
    }

    /// A board watch that found no session opens once a version check shows
    /// the computer answers again.
    @Test func aCheckThatAnswersReopensABoardWatchThatFoundNoSession() async throws {
        let computer = WatchedBoardComputer()
        await computer.queueRefusal(ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch())
        let (coordinator, _) = await home(computer)
        coordinator.setSceneState(.foregroundActive)
        #expect(await eventually { await computer.watchBodies.count == 1 })
        await WatchTestSupport.settle()
        #expect(await computer.watchBodies.count == 1)
        await coordinator.refreshBoardsInBackground(now: Date())
        #expect(await eventually { await computer.watchBodies.count == 2 },
                "a check the computer answered didn't reopen the board watch")
        coordinator.stopWatches()
    }

    /// A board read in the background isn't handed to a page that started a
    /// read of its own meanwhile: the page's read may be newer.
    @Test func aBackgroundReadDoesNotReplaceAReadThePageMadeMeanwhile() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(computer)
        let (agent, session) = try other(than: controller)
        let page = try #require(coordinator.boardController(for: agent) as? AgentBoardPageController)
        let model = try #require(page.source.board)
        await computer.holdNextRead(of: session)
        let pass = Task { await coordinator.refreshBoardsInBackground(now: Date()) }
        #expect(await eventually { await computer.readIsHeld })

        await computer.move(session, to: "v2")
        await model.refresh()
        #expect(model.heldVersion == "v2")
        await computer.releaseRead()
        await pass.value
        #expect(model.heldVersion == "v2", "the background read's older board replaced the page's newer one")
    }

    /// A check that started before a newer one, and answers after it, is
    /// dropped: its versions are older, and taking them would mark a changed
    /// board current.
    @Test func anOlderCheckAnsweringLateDoesNotReplaceANewerOne() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(computer)
        let (_, session) = try other(than: controller)
        let start = Date()
        await coordinator.refreshBoardsInBackground(now: start)
        #expect(await computer.reads(of: session) == 1)

        await computer.holdNextCheck()
        let pass = Task { await coordinator.refreshBoardsInBackground(now: start.addingTimeInterval(100)) }
        #expect(await eventually { await computer.checkIsHeld })
        let watch = ScriptedWatch()
        await computer.queue(watch)
        coordinator.setSceneState(.foregroundActive)
        #expect(await eventually { await computer.watchBodies.count == 1 })
        await computer.move(session, to: "v2")
        watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await computer.versionChecks == 3 })
        await WatchTestSupport.settle()

        await computer.releaseCheck()
        await pass.value
        #expect(await computer.reads(of: session) == 2,
                "an older check's answer, landing last, marked the changed board current")
        coordinator.stopWatches()
    }

    /// A full read doesn't mark its board current when a check that answered
    /// while it ran reported a newer version: the board is read again.
    @Test func aReadDoesNotMarkABoardCurrentPastACheckThatAnsweredDuringIt() async throws {
        let computer = WatchedBoardComputer()
        let (coordinator, controller) = await home(computer)
        let (_, session) = try other(than: controller)
        let start = Date()
        await coordinator.refreshBoardsInBackground(now: start)
        #expect(await computer.reads(of: session) == 1)
        let watch = try await openWatch(coordinator, computer, checksBefore: 1)

        await computer.move(session, to: "v2")
        watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await computer.versionChecks == 3 })
        await WatchTestSupport.settle()
        await computer.holdNextRead(of: session)
        let pass = Task { await coordinator.refreshBoardsInBackground(now: start.addingTimeInterval(100)) }
        #expect(await eventually { await computer.readIsHeld })

        await computer.move(session, to: "v3")
        watch.send(try boardNotice("changes.json"))
        #expect(await eventually { await computer.versionChecks == 4 })
        await WatchTestSupport.settle()
        await computer.releaseRead()
        await pass.value

        await coordinator.refreshBoardsInBackground(now: start.addingTimeInterval(200))
        #expect(await computer.reads(of: session) == 3,
                "a read that left before a reported change marked its board current")
        coordinator.stopWatches()
    }
}
