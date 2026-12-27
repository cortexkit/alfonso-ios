import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AgentBoardPageTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func aWarmBoardIsReadyForTheWholeMinute() async throws {
        let start = Date(timeIntervalSince1970: 1_797_351_120)
        let computer = BoardUITestComputer(lanes: [BoardUITestComputer.lane("top", updatedAt: start, items: [])])
        let source = try await computer.source()
        let suite = "board-minute-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = source.boardInput(width: 366, category: .large, defaults: defaults)
        let preparation = AgentBoardPreparation()
        let warm = preparation.prepare(input, now: start)
        try #require(await WatchTestSupport.eventually { preparation.ready?.rows.isEmpty == false })

        // Switching Alfonsos mounts the page at an arbitrary point in the
        // minute. A miss leaves it empty until another task finishes.
        for offset in [0.001, 0.005, 59.999] {
            let mounted = preparation.prepare(input, now: start.addingTimeInterval(offset))
            #expect(mounted == warm)
            #expect(preparation.ready != nil)
        }
        let tick = preparation.prepare(input, now: start.addingTimeInterval(60))
        #expect(tick != warm)
        #expect(preparation.ready == nil)
        let resized = source.boardInput(width: 340, category: .large, defaults: defaults)
        let replacement = preparation.prepare(resized, now: start.addingTimeInterval(61))
        #expect(replacement != tick)
        _ = await replacement.value
    }

    @Test func unchangedPollConfiguresNoCellsAndMinuteKeepsTheGeometry() async throws {
        let lane = BoardUITestComputer.lane("top", updatedAt: now, items: [
            ["id": "item", "state": "active", "text": "A few notes before finishing the work.",
             "changedAtMs": Int64(now.timeIntervalSince1970 * 1000) - 60_000],
        ])
        let computer = BoardUITestComputer(lanes: [lane])
        let source = try await computer.source()
        source.laneOverrides["top"] = true
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        let originalIDs = page.rowIDs
        let cellCount = page.cellsConfigured
        let snapshots = page.snapshotsApplied
        let measured = page.measurements
        #expect(cellCount > 0 && snapshots > 0 && measured > 0)
        let heights = originalIDs.compactMap(page.preparedRow).map { AgentBoardRow.height(for: $0, width: $0.width) }
        await source.board?.refresh()
        source.update(row: source.row, needsYou: nil, creature: nil)
        page.refresh()
        try await Task.sleep(for: .milliseconds(40))
        #expect(page.snapshotsApplied == snapshots)
        #expect(page.cellsConfigured == cellCount)
        #expect(page.measurements == measured)

        page.minuteTick(at: now.addingTimeInterval(60))
        try #require(await WatchTestSupport.eventually { page.preparationSettled && page.snapshotsApplied > snapshots })
        #expect(page.rowIDs == originalIDs)
        #expect(page.measurements == measured, "clock text caused the board to measure a row again")
        #expect(heights == page.rowIDs.compactMap(page.preparedRow).map { AgentBoardRow.height(for: $0, width: $0.width) })
    }

    @Test func shownRowsDrawAtTheReservedHeightAndKeepNoteAndThreadActions() async throws {
        let lane = BoardUITestComputer.lane("top", updatedAt: now, items: [
            ["id": "item", "state": "blocked", "text": "Read [our plan](https://example.org/plan) before doing the work again.",
             "wait": ["on": "user", "ref": "ask:ask_1", "sinceMs": 1_699_999_880_000, "refState": "pending"]],
            ["id": "done", "state": "done", "text": "Review the notes"],
        ])
        let computer = BoardUITestComputer(lanes: [lane])
        let source = try await computer.source()
        source.update(row: source.row, needsYou: [
            .init(source: .ask(requestID: "ask_1"), question: "Should this ship?", options: [],
                  isBlocking: true, isHardToUndo: false, raisedAtMs: 1_699_999_880_000),
            .init(source: .consent(cardKey: "ask_1"), question: "Can I open a review?", options: [],
                  isBlocking: false, isHardToUndo: true, raisedAtMs: nil),
        ], creature: nil)
        let suite = "board-controller-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var asks: [String] = []
        var approvals: [String] = []
        let page = AgentBoardPageController(source: source, defaults: defaults, openAsk: { asks.append($0) },
                                            openConsent: { approvals.append($0) }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        let expected = page.rowIDs
        #expect(expected.contains(.header))
        #expect(expected.contains(.note("ask:ask_1")) && expected.contains(.note("consent:ask_1")))
        #expect(expected.contains(.tabs))
        let tabs = try #require(page.preparedRow(.tabs))
        #expect(tabs.pieces.compactMap(\.accessibilityLabel) == ["Board, 1", "Artifacts"])
        #expect(expected.contains(.lane("top")) && expected.contains(.item(lane: "top", item: "item")))
        #expect(expected.contains(.finished("top")))
        for (index, id) in expected.enumerated() {
            let path = IndexPath(item: index, section: 0)
            page.collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
            page.collectionView.layoutIfNeeded()
            let row = try #require(page.preparedRow(id))
            let cell = try #require(page.collectionView.cellForItem(at: path))
            #expect(cell.contentView.bounds.height == AgentBoardRow.height(for: row, width: row.width))
            #expect(cell.contentView.bounds.width == row.width)
        }
        for action in try #require(page.preparedRow(.item(lane: "top", item: "item"))).pieces.compactMap(\.action) {
            page.perform(action)
        }
        page.perform(.consent("ask_1"))
        #expect(asks == ["ask_1"] && approvals == ["ask_1"])
        page.perform(.finished("top"))
        try #require(await WatchTestSupport.eventually { page.rowIDs.contains(.item(lane: "top", item: "done")) })
        page.perform(.lane("top", false))
        try #require(await WatchTestSupport.eventually { !page.rowIDs.contains(.item(lane: "top", item: "item")) })
        #expect(source.laneOverrides["top"] == false)
        page.perform(.tab(.artifacts))
        try #require(await WatchTestSupport.eventually { page.rowIDs.contains(.heading("reading-artifacts")) })
        #expect(defaults.string(forKey: AgentPageTab.storageKey) == AgentPageTab.artifacts.rawValue)
    }

    @Test func zoomSourceResolvesTheCurrentVisibleNoteAndNotAReusedOrAnsweredCell() async throws {
        let lanes = (0..<12).map { BoardUITestComputer.lane("lane-\($0)", updatedAt: now, items: [
            ["id": "entry", "state": "active", "text": "Working on the next part of the review."],
        ]) }
        let source = try await BoardUITestComputer(lanes: lanes).source()
        let ask = AgentPagePresentation.NeedsYouItem(source: .ask(requestID: "same"), question: "Should this ship?",
            options: [], isBlocking: true, isHardToUndo: false, raisedAtMs: nil)
        let card = AgentPagePresentation.NeedsYouItem(source: .consent(cardKey: "same"), question: "May I open the review?",
            options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
        source.update(row: source.row, needsYou: [ask, card], creature: nil)
        var opens: [BoardNoteZoomSource] = []
        let page = AgentBoardPageController(source: source, openAsk: { _ in Issue.record("The note took the plain ask path") },
                                            openConsent: { _ in Issue.record("The note took the plain approval path") },
                                            openBoardNote: { opens.append($0) }, now: { now })
        let window = try await BoardUITestComputer.show(page, height: 700)
        defer { window.isHidden = true }
        let collection = page.collectionView
        let askPath = IndexPath(item: try #require(page.rowIDs.firstIndex(of: .note(ask.id))), section: 0)
        let cardPath = IndexPath(item: try #require(page.rowIDs.firstIndex(of: .note(card.id))), section: 0)
        collection.scrollToItem(at: cardPath, at: .centeredVertically, animated: false)
        collection.layoutIfNeeded()
        page.openNote(ask)
        page.openNote(card)
        #expect(opens.map(\.route) == [.ask(AskRoute(requestID: "same")), .elicitation(ElicitationRoute(elicitationID: "same"))])
        let askOrigin = try #require(opens.first)
        let cardOrigin = try #require(opens.last)
        let askContent = try #require(askOrigin.visibleView())
        let cardContent = try #require(cardOrigin.visibleView())
        #expect(askContent === collection.cellForItem(at: askPath)?.contentView)
        #expect(cardContent === collection.cellForItem(at: cardPath)?.contentView)

        collection.scrollToItem(at: IndexPath(item: page.rowIDs.count - 1, section: 0), at: .bottom, animated: false)
        collection.layoutIfNeeded()
        #expect(askOrigin.visibleView() == nil)
        #expect(cardOrigin.visibleView() == nil)

        collection.scrollToItem(at: askPath, at: .centeredVertically, animated: false)
        collection.layoutIfNeeded()
        let visibleAgain = try #require(askOrigin.visibleView())
        #expect(visibleAgain === collection.cellForItem(at: askPath)?.contentView)
        source.update(row: source.row, needsYou: [card], creature: nil)
        #expect(askOrigin.visibleView() == nil, "An answer invalidates the source before the diffable snapshot settles")
        try #require(await WatchTestSupport.eventually { !page.rowIDs.contains(.note(ask.id)) })
        #expect(askOrigin.visibleView() == nil)
    }

    @Test func showingASixthBoardReleasesTheLeastRecentDetachedBoardButNotItsSource() async throws {
        let ids = (0..<7).map { "board-cache-\($0)" }
        let client = BoardUITestComputer(lanes: [], agents: ids)
        let coordinator = HomeShellLiveCoordinator(client: client, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: home)
        _ = await coordinator.pollOnce()
        home.openBoard(ids[0])
        weak var first = coordinator.boardController(for: ids[0])
        let firstSource = try #require((first as? AgentBoardPageController)?.source)
        firstSource.laneOverrides["held"] = true
        for i in 1...4 { home.openBoard(ids[i]) }
        #expect(first != nil)
        home.openBoard(ids[5])
        try #require(await WatchTestSupport.eventually { first == nil })
        let remounted = try #require(coordinator.boardController(for: ids[0]) as? AgentBoardPageController)
        #expect(remounted.source === firstSource)
        #expect(remounted.source.laneOverrides["held"] == true)

        let mounted = coordinator.boardController(for: ids[5])
        #expect(mounted.parent === home)
        for id in ids where id != ids[5] { _ = coordinator.boardController(for: id) }
        #expect(coordinator.boardController(for: ids[5]) === mounted, "a still-mounted board left the cache")
    }

    @Test func aSessionlessAlfonsoShowsItsLastThreads() async throws {
        let id = "ag_terminal_waits"
        let computer = BoardPageReplyComputer(body: try boardReply("board-versions-v3/state-rotten-wait.json"))
        let source = try sessionlessSource(id, name: "Nora", role: "head", computer: computer)
        let board = try #require(source.board)
        let lane = "ln_0000000000000003"
        source.laneOverrides[lane] = true
        #expect(board.board == nil)
        source.setPolling(true)
        defer { source.setPolling(false) }
        try #require(await WatchTestSupport.eventually { board.status == .live })
        #expect(board.board?.agentID == id)
        #expect(board.board?.sessionID == nil)
        #expect(await computer.agentIDs == [id])

        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        #expect(page.rowIDs.contains(.lane(lane)))
        #expect(page.rowIDs.contains(.item(lane: lane, item: "it_0000000000000003")))
        #expect(!page.rowIDs.contains(.heading("missing-board")))
        try await render(source, as: "last-board")
    }

    @Test(arguments: [
        ("board-versions-v3/state.json", "ag_unwritten_head", nil as String?),
        ("board-versions-v3.1/state-no-session.json", "ag_sessionless_sample", "ag_sessionless_sample"),
    ])
    func aSessionlessAlfonsoWithAnEmptyBoardSaysItHasNoLanesYet(file: String, id: String, sessionID: String?) async throws {
        let computer = BoardPageReplyComputer(body: try boardReply(file))
        let source = try sessionlessSource(id, name: "Nora", role: "head", computer: computer)
        let board = try #require(source.board)
        await board.refresh()
        #expect(board.board?.agentID == id)
        #expect(board.board?.sessionID == sessionID)
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        #expect(page.preparedRow(.heading("no-lanes"))?.accessibility
            == "No lanes yet. Each piece of work Nora takes on shows here as a lane.")
        #expect(!page.rowIDs.contains(.heading("missing-board")))
    }

    @Test func aHiredAgentWithARefusedBoardShowsThatItHasNoBoard() async throws {
        let id = "hired-agent"
        let source = try sessionlessSource(id, name: "Iris", role: "assistant", computer: Self.refusal("not_found"))
        let board = try #require(source.board)
        await board.refresh()
        #expect(board.status == .missing)
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        #expect(page.preparedRow(.heading("missing-board"))?.accessibility == "This Fonso has no board.")
        try await render(source, as: "no-board")
    }

    @Test func aDifferentRefusalKeepsTheLastBoardAndShowsTheReadFailure() async throws {
        let computer = BoardPageReplyComputer(body: try boardReply("board-versions-v3/state-rotten-wait.json"))
        let source = try sessionlessSource("ag_terminal_waits", name: "Nora", role: "head", computer: computer)
        let board = try #require(source.board)
        await board.refresh()
        let snapshot = try #require(board.board)
        await computer.setBody(Self.refusalBody("unavailable"))
        await board.refresh()
        #expect(board.status.message != nil)
        #expect(board.board == snapshot)
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        #expect(!page.rowIDs.contains(.heading("missing-board")))
        #expect(page.rowIDs.contains(.heading("stale-board")))
    }

    @Test func notFoundClearsTheLastBoard() async throws {
        let computer = BoardUITestComputer(lanes: [BoardUITestComputer.lane("old", updatedAt: now, items: [])])
        let source = try await computer.source()
        let board = try #require(source.board)
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        let window = try await BoardUITestComputer.show(page)
        defer { window.isHidden = true }
        #expect(!page.rowIDs.contains(.heading("missing-board")))

        let refusal = Self.refusal("not_found")
        source.update(row: source.row, needsYou: nil, creature: nil, client: refusal)
        let replacement = try #require(source.board)
        #expect(replacement !== board)
        await replacement.refresh()
        page.refresh()

        try #require(await WatchTestSupport.eventually { page.rowIDs.contains(.heading("missing-board")) })
        #expect(page.preparedRow(.heading("missing-board"))?.accessibility == "This Fonso has no board.")
        #expect(replacement.board == nil)
    }

    private func sessionlessSource(_ id: String, name: String, role: String,
                                   computer: any ManagementClient) throws -> AgentPageSource {
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: FleetTestReplies.data([
            "agentId": id, "displayName": name, "tag": name, "role": role, "labels": [],
        ]))
        let core = try JSONDecoder().decode(AgentFleetCoreRow.self, from: FleetTestReplies.data([
            "agentId": id, "residence": NSNull(),
        ]))
        let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("board-ui-test-\(UUID())"))
        return AgentPageSource(row: AgentFleetRow(identity: identity, core: core), client: computer, snapshots: store)
    }

    private func boardReply(_ fixture: String) throws -> Data {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(fixture)")
        let data = try Data(contentsOf: file)
        return FleetTestReplies.data(["result": try JSONSerialization.jsonObject(with: data)])
    }

    private static func refusal(_ code: String) -> BoardPageReplyComputer {
        BoardPageReplyComputer(body: refusalBody(code))
    }

    private static func refusalBody(_ code: String) -> Data {
        FleetTestReplies.data(["code": code, "message": "Board read refused."])
    }

    private func render(_ source: AgentPageSource, as name: String) async throws {
        guard let folder = try TestRenders.folder("boards") else { return }
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            for (category, size) in [(UIContentSizeCategory.large, "default"), (.accessibilityExtraExtraExtraLarge, "largest")] {
                let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
                page.overrideUserInterfaceStyle = style
                page.traitOverrides.preferredContentSizeCategory = category
                let window = try await BoardUITestComputer.show(page)
                defer { window.isHidden = true }
                let capture = try UIKitComparison.capture(window)
                try capture.png.write(to: folder.appendingPathComponent("\(name)-\(appearance)-\(size).png"))
            }
        }
    }
}

private actor BoardPageReplyComputer: ManagementClient {
    private var body: Data
    private(set) var agentIDs: [String] = []

    init(body: Data) { self.body = body }

    func setBody(_ body: Data) { self.body = body }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.boardState.rawValue, let agentID = params["agentId"] as? String else {
            throw ManagementCallError(message: "No fixture reply for \(method)")
        }
        agentIDs.append(agentID)
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

final class BoardUITestComputer: ManagementClient {
    let board: Data
    let agents: [String]
    let fallback: (any ManagementClient)?

    init(lanes: [[String: Any]], agents: [String] = ["board-tests"], fallback: (any ManagementClient)? = nil) {
        self.agents = agents
        self.fallback = fallback
        board = FleetTestReplies.data(["sessionId": agents[0], "roomId": "board-tests-room", "vocabulary": "board-wire-v1",
                                       "servedSeq": 1, "blocks": [], "lanes": ["status"], "laneBlocks": lanes])
    }

    static func lane(_ id: String, updatedAt: Date, items: [[String: Any]]) -> [String: Any] {
        ["id": id, "title": "Thread \(id)", "status": "Checking the board before review.",
         "updatedAtMs": Int64(updatedAt.timeIntervalSince1970 * 1_000), "items": items]
    }

    @MainActor func source() async throws -> AgentPageSource {
        let id = agents[0]
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: FleetTestReplies.data(Self.agent(id)))
        let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("board-ui-test-\(UUID())"))
        let source = AgentPageSource(row: row, client: self, snapshots: store)
        await source.board?.refresh()
        _ = try #require(source.board?.board)
        return source
    }

    @MainActor static func show(_ page: AgentBoardPageController, width: CGFloat = 402, height: CGFloat = 874) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = page
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        try #require(await WatchTestSupport.eventually(seconds: 45) { page.preparationSettled && !page.rowIDs.isEmpty })
        page.collectionView.layoutIfNeeded()
        return window
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.boardState.rawValue { return board }
        if method == FedOperation.agentFleetIdentity.rawValue || method == FedOperation.fleetStatus.rawValue {
            return FleetTestReplies.half(agents.map(Self.agent), method: method)
        }
        if let fallback { return try await fallback.call(method: method, params: params) }
        throw ManagementCallError(message: "No fixture reply for \(method)")
    }

    private static func agent(_ id: String) -> [String: Any] {
        ["agentId": id, "displayName": id, "tag": id, "role": "assistant",
         "residence": ["harness": "opencode", "state": "active", "session": id]]
    }
}
