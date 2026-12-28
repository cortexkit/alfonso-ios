import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every agent's board is kept on the phone and read in the background, so an
/// agent's page shows its board as soon as the dock selects that agent, even
/// just after the app opens.
@MainActor
struct BoardSnapshotTests {
    private let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("board-snapshots-\(UUID().uuidString)", isDirectory: true))

    private static func summary() throws -> BoardSummary {
        let raw: [String: Any] = ["harness": "opencode", "session": "ses_kept", "displayName": "ALE"]
        return try JSONDecoder().decode(
            BoardSummary.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    /// A board.state reply with one status block, and an ask block when asked.
    private static func reply(servedSeq: Int, withAsk: Bool = false) throws -> Data {
        var blocks: [[String: Any]] = [[
            "blockId": "status.main", "lane": "status", "kind": "status", "rev": servedSeq,
            "props": ["text": "Working \(servedSeq)"], "digest": ["title": "Working"],
        ]]
        if withAsk {
            blocks.append([
                "blockId": "ask_1", "lane": "asks", "kind": "ask", "rev": 1,
                "props": ["requestId": "ask_1", "question": "Ship the private release?",
                          "status": "pending"],
                "digest": ["title": "Ship the private release?"],
            ])
        }
        return try JSONSerialization.data(withJSONObject: [
            "roomId": "rm_kept", "sessionId": "ses_kept", "vocabulary": "v1",
            "servedSeq": servedSeq, "lanes": ["status"], "blocks": blocks,
        ])
    }

    @Test func aPageOpensOnItsKeptBoardBeforeAnyRead() async throws {
        store.save(try Self.reply(servedSeq: 4), agentID: "agent_kept")
        await store.settle()

        let board = BoardDetailViewModel(
            agentID: "agent_kept", summary: try Self.summary(), client: ServedBoard(servedSeq: 5), snapshots: store)
        #expect(board.board?.servedSeq == 4, "the page opened without the board kept on the phone")
    }

    @Test func aLiveReadReplacesTheKeptBoardAndIsKept() async throws {
        store.save(try Self.reply(servedSeq: 4), agentID: "agent_kept")
        await store.settle()
        let board = BoardDetailViewModel(
            agentID: "agent_kept", summary: try Self.summary(), client: ServedBoard(servedSeq: 5), snapshots: store)

        await board.refresh()
        #expect(board.board?.servedSeq == 5)
        await store.settle()
        let reopened = BoardDetailViewModel(
            agentID: "agent_kept", summary: try Self.summary(), client: ServedBoard(servedSeq: 6), snapshots: store)
        #expect(reopened.board?.servedSeq == 5, "the live read wasn't kept on the phone")
    }

    /// Asks never reach the phone's disk, even inside a board.
    @Test func asksAreTakenOutOfAKeptBoard() async throws {
        store.save(try Self.reply(servedSeq: 4, withAsk: true), agentID: "agent_kept")
        await store.settle()

        let kept = try #require(store.load(agentID: "agent_kept"))
        #expect(!String(decoding: kept, as: UTF8.self).contains("Ship the private release?"),
                "an ask's question was written to disk")
        let restored = try BoardStateDecoding.presentation(from: kept)
        #expect(restored.blocks.map(\.blockId) == ["status.main"])
    }

    /// The first read stores the board again even when it matches the stored
    /// copy. That refreshes the file's date, so a board that never changes
    /// isn't pruned as stale while its agent is in use.
    @Test func aFirstReadKeepsAnUnchangedBoardFromBeingPruned() async throws {
        store.save(try Self.reply(servedSeq: 4), agentID: "agent_kept")
        await store.settle()
        let file = try #require(try FileManager.default.contentsOfDirectory(
            at: store.directory, includingPropertiesForKeys: nil).first)
        let longAgo = Date().addingTimeInterval(-(BoardSnapshotStore.retention + 3_600))
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path)

        let board = BoardDetailViewModel(
            agentID: "agent_kept", summary: try Self.summary(), client: ServedBoard(servedSeq: 4), snapshots: store)
        await board.refresh()
        await store.settle()
        store.pruneStale()
        await store.settle()
        #expect(store.load(agentID: "agent_kept") != nil,
                "a board still in use was pruned")
    }

    @Test func boardsNobodyKeptForTwoWeeksArePruned() async throws {
        // The two replies differ, so the test can find the old board's file
        // by its contents.
        store.save(try Self.reply(servedSeq: 4), agentID: "agent_old")
        store.save(try Self.reply(servedSeq: 7), agentID: "agent_new")
        await store.settle()
        let files = try FileManager.default.contentsOfDirectory(
            at: store.directory, includingPropertiesForKeys: nil)
        let old = try #require(files.first { url in
            (try? Data(contentsOf: url)) == store.load(agentID: "agent_old")
        })
        let longAgo = Date().addingTimeInterval(-(BoardSnapshotStore.retention + 3_600))
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: old.path)

        store.pruneStale()
        await store.settle()
        #expect(store.load(agentID: "agent_old") == nil)
        #expect(store.load(agentID: "agent_new") != nil)
    }

    /// Only boards whose version changed are read, nearest the agent the dock
    /// is centred on first. The centred agent is skipped, because its page,
    /// the one on screen, reads its own board.
    @Test func backgroundReadsTakeChangedBoardsNearTheFocus() {
        let order = ["a", "b", "c", "d", "e", "f"]
        let changed: Set<String> = ["a", "c", "d", "f"]
        #expect(HomeShellLiveCoordinator.boardsToRead(
            dockOrder: order, focusedID: "c", changed: changed, count: 2) == ["d", "a"])
        #expect(HomeShellLiveCoordinator.boardsToRead(
            dockOrder: order, focusedID: "c", changed: changed, count: 6) == ["d", "a", "f"])
    }
}

/// Serves one board at a fixed sequence number.
private struct ServedBoard: ManagementClient {
    let servedSeq: Int

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "roomId": "rm_kept", "sessionId": "ses_kept", "vocabulary": "v1",
            "servedSeq": servedSeq, "lanes": ["status"],
            "blocks": [[
                "blockId": "status.main", "lane": "status", "kind": "status", "rev": servedSeq,
                "props": ["text": "Working \(servedSeq)"], "digest": ["title": "Working"],
            ]],
        ])
    }
}
