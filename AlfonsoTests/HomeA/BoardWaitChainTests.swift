import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite
struct BoardWaitChainTests {
    private let now = Date(timeIntervalSince1970: 1_700_007_200)
    private let laneID = "ln_0000000000000001"
    private let rootAskID = "ask_board_root_sample"
    private let leafID = "ag_root_leaf"

    @Test(arguments: ["state", "read"])
    func fullRepliesDecodeBothRootsAndLeaveOtherWaitsAlone(file: String) throws {
        let board = try BoardStateDecoding.presentation(from: decodedBoard(file))
        let entry = try #require(board.laneBlocks.first)
        guard case let .lane(lane) = entry else { Issue.record("Expected one readable lane"); return }
        let waits = lane.items.compactMap(\.wait)
        try #require(waits.count == 5)
        let ask = try #require(waits[0].root)
        #expect(ask.kind == "ask" && ask.sinceMs == 1_699_999_997_000 && ask.ref == "ask:\(rootAskID)")
        #expect(ask.agentId == leafID && ask.ask?.id == rootAskID)
        #expect(ask.ask?.question == "Which release window works for you?" && ask.ask?.askedAtMs == 1_699_999_995_000)
        let peer = try #require(waits[1].root)
        #expect(peer.kind == "peer" && peer.agentId == leafID && peer.sinceMs == 1_699_999_998_000 && peer.ask == nil)
        #expect(waits.dropFirst(2).allSatisfy { $0.root == nil })
        let unresolved = lane.items[3]
        #expect(unresolved.wait?.refState == "unknown" && unresolved.etaSource == "wait_unresolved")
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(BoardLanePresentation.details(for: unresolved, now: since).eta?.text == "due in 6h")
    }

    @Test func boardVersionsNoticePromptsAReadWithoutCarryingWaitRows() throws {
        let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: sample("versions-watch"))
        #expect(notice.isKnown && notice.kind == CoreListWatchNotice.changes)
    }

    @Test func repeatedRootAndUnresolvedFirstHopAreNotAnotherLine() {
        let root = BoardLaneWaitRoot(kind: "peer", sinceMs: 1_699_999_998_000, ref: "peer:\(leafID)", agentId: leafID)
        let direct = BoardLaneWait(on: leafID, ref: root.ref, refState: "pending", sinceMs: root.sinceMs, root: root)
        #expect(direct.appRoot == nil)
        var unresolved = direct
        unresolved.ref = "item:ag_root_bridge/it_0000000000000007"
        unresolved.refState = "unknown"
        #expect(unresolved.appRoot == nil)
        unresolved.refState = "terminal"
        #expect(unresolved.appRoot == nil)
    }

    @Test func rootsDrawBelowTheFirstHopAndReserveSpaceOnlyWhenDistinct() async throws {
        let decoded = try decodedBoard("state")
        let object = try #require(JSONSerialization.jsonObject(with: decoded) as? [String: Any])
        let lanes = try #require(object["laneBlocks"] as? [[String: Any]])
        let source = try await BoardUITestComputer(lanes: lanes, agents: ["ag_root_waiter"]).source()
        source.laneOverrides[laneID] = true
        var input = source.boardInput(width: 366, category: .large, defaults: .standard) { id in
            switch id { case "ag_root_bridge": "MOSSY"; case leafID: "TAMARISK"; default: nil }
        }
        let preparer = AgentBoardRowPreparer()
        var withoutRoots = input
        withoutRoots.waitRoots = [:]
        let original = await preparer.prepare(withoutRoots, now: now).rows
        func id(_ index: Int) -> String { "it_000000000000000\(index)" }
        let drawn = await preparer.prepare(input, now: now).rows
        func row(_ index: Int, in rows: [AgentBoardRow]) throws -> AgentBoardRow {
            try #require(rows.first { $0.id == .item(lane: laneID, item: id(index)) })
        }
        let ask = try row(1, in: drawn), peer = try row(2, in: drawn)
        #expect(ask.pieces.contains { $0.action == .ask(rootAskID) && $0.accessibilityLabel == "Your answer · 2h" })
        #expect(peer.pieces.contains { $0.content == .face(leafID) })
        #expect(peer.pieces.contains { if case .text("TAMARISK · 2h", _, _, _, _, _) = $0.content { true } else { false } })
        #expect(ask.bodyHeight > (try row(1, in: original)).bodyHeight)
        #expect(peer.bodyHeight > (try row(2, in: original)).bodyHeight)
        for index in 3...5 { #expect(try row(index, in: drawn) == row(index, in: original)) }

        source.updateParkedAsks([rootAskID: .init(atMs: 1_699_568_000_000, note: nil)])
        input = source.boardInput(width: 366, category: .large, defaults: .standard)
        let parked = try row(1, in: await preparer.prepare(input, now: now).rows)
        let pill = try #require(parked.pieces.first { $0.action == .ask(rootAskID) })
        #expect(pill.accessibilityLabel == "Parked for later · 5d")
        #expect(pill.content == .shape(.soft, alpha: 0.13, radius: 11))
        #expect(pill.frame.maxY <= parked.bodyHeight)

        if let folder = try TestRenders.folder("park-for-later-phone") {
            let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, agentName: {
                switch $0 { case "ag_root_bridge": "MOSSY"; case leafID: "TAMARISK"; default: nil }
            }, now: { now })
            source.updateParkedAsks([:])
            let window = try await BoardUITestComputer.show(page)
            defer { window.isHidden = true }
            try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("board-chains.png"))
            source.updateParkedAsks([rootAskID: .init(atMs: 1_699_568_000_000, note: nil)])
            try #require(await WatchTestSupport.eventually {
                page.preparedRow(.item(lane: laneID, item: id(1)))?.pieces.contains { $0.accessibilityLabel == "Parked for later · 5d" } == true
            })
            try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("board-chains-parked.png"))
        }
    }

    /// An item with a note opens the note wherever it's tapped, and its pill still opens the question. The words stand on the pill.
    @Test func thePillOfAnItemWithANoteShowsItsWordsAndTakesItsOwnTaps() async throws {
        let object = try #require(JSONSerialization.jsonObject(with: decodedBoard("state")) as? [String: Any])
        var lanes = try #require(object["laneBlocks"] as? [[String: Any]])
        var items = try #require(lanes[0]["items"] as? [[String: Any]])
        items[0]["followUp"] = "Ask again on Friday."
        lanes[0]["items"] = items
        let computer = BoardUITestComputer(lanes: lanes, agents: ["ag_root_waiter"])
        let source = try await computer.source()
        source.laneOverrides[laneID] = true
        let input = source.boardInput(width: 366, category: .large, defaults: .standard)
        let itemID = AgentBoardRow.ID.item(lane: laneID, item: "it_0000000000000001")
        let row = try #require(await AgentBoardRowPreparer().prepare(input, now: now).rows.first { $0.id == itemID })
        try #require(row.action == .item(itemID, true))

        let cell = AgentBoardCell(frame: CGRect(x: 0, y: 0, width: row.width, height: row.bodyHeight))
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        var pressed: [AgentBoardRow.Action] = []
        cell.configure(row, tint: .neutral, scope: scope, face: { _ in nil }, openNote: { _ in }) { pressed.append($0) }
        cell.layoutIfNeeded()
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        let words = try #require(all(cell).compactMap { $0 as? UILabel }.first { $0.text == "Your answer · 2h" })
        let canvas = try #require(words.superview)
        let pill = try #require(canvas.subviews.first { $0 is UIButton && $0.accessibilityLabel == "Your answer · 2h" } as? UIButton)
        let above = try #require(canvas.subviews.firstIndex(of: words)), below = try #require(canvas.subviews.firstIndex(of: pill))
        #expect(above > below)

        func press(_ point: CGPoint) { (canvas.hitTest(point, with: nil) as? UIButton)?.sendActions(for: .touchUpInside) }
        press(words.center)
        press(CGPoint(x: canvas.bounds.maxX - 8, y: pill.center.y))
        #expect(pressed == [.ask(rootAskID), .item(itemID, true)])
    }

    private func decodedBoard(_ file: String) throws -> Data {
        let state = try sample(file)
        return try FedManagementClient.decodeReply(body: Data("{\"result\":".utf8) + state + Data("}".utf8),
                                                   method: FedOperation.boardState.rawValue)
    }

    private func sample(_ name: String) throws -> Data {
        try Data(contentsOf: TestFolders.fixtures
            .appendingPathComponent("board-wait-root-v1/\(name).json"))
    }
}
