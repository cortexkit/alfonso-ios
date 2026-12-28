import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reading an agent's board: the status line and lanes it publishes, which
/// each agent's page on the home screen draws under the agent's name.
@MainActor
struct BoardDetailTests {
    /// A snapshot carrying two revisions of one block folds to the newest, so
    /// callers never do revision arithmetic and a stale revision can never win.
    @Test func boardStateFoldsToTheNewestRevision() async throws {
        let client = BoardsFixtureClient()
        let state = try await client.boardState(agentID: "agent_sess_rich")

        let statusBlocks = state.blocks.filter { $0.blockId == "status.main" }
        #expect(statusBlocks.count == 1)
        let folded = try #require(statusBlocks.first)
        #expect(folded.rev == 2)
        guard case let .status(props) = folded.props else {
            Issue.record("expected status props on the folded block")
            return
        }
        #expect(props.text == "Auditing the ingestion path")
        #expect(props.progress?.done == 3)

        // 8 raw blocks fold to 7 once the duplicate status.main collapses.
        #expect(state.blocks.count == 7)
    }

    /// This status block's props are copied from a live store value rather than
    /// synthesized from the client's types, so the test pins the shape agents
    /// actually write: an array of label/on objects beside text and state.
    @Test func liveStoreStatusWaitsDecodeAsTypedValues() async throws {
        let reply = """
        {"roomId":"rm_live","sessionId":"ses_live","vocabulary":"board.v1",\
        "servedSeq":174,"lanes":["status"],"blocks":[{\
        "blockId":"status.main","lane":"status","kind":"status","rev":1,\
        "props":{"state":"working","text":"...","waits":[\
        {"label":"viewer physics","on":"mason"},\
        {"label":"token bytes → verifier","on":"ALE"}]},\
        "digest":{"title":"...","badge":"working"}}]}
        """

        let state = try await SingleReplyClient(reply: Data(reply.utf8))
            .boardState(agentID: "agent_live")
        let block = try #require(state.blocks.first)

        #expect(state.waits(for: block) == [
            BoardStatusWait(label: "viewer physics", on: "mason"),
            BoardStatusWait(label: "token bytes → verifier", on: "ALE"),
        ])
    }

    /// A board whose lane-name list arrives unusable still draws its blocks.
    ///
    /// The live producer once put thread-lane objects under the `lanes` key the
    /// name list had owned; the SDK drops those entries, and a board whose
    /// blocks sat in lanes with no surviving name rendered as an empty board.
    /// The sections must come from the blocks when the list cannot supply them,
    /// in first-appearance order, with the served list still winning when it
    /// exists.
    @Test func sectionsComeFromTheBlocksWhenTheLaneListIsUnusable() async throws {
        let reply = """
        {"roomId":"rm_live","sessionId":"ses_live","vocabulary":"board.v1",\
        "servedSeq":9,"lanes":[{"id":"ln_1","title":"thread"}],"blocks":[\
        {"blockId":"status.main","lane":"status","kind":"status","rev":1,\
        "props":{"state":"working","text":"..."},"digest":{"title":"..."}},\
        {"blockId":"artifact.a","lane":"artifacts","kind":"artifact","rev":1,\
        "props":{"title":"a"},"digest":{"title":"a"}},\
        {"blockId":"status.side","lane":"status","kind":"status","rev":1,\
        "props":{"state":"ok","text":"..."},"digest":{"title":"..."}}]}
        """
        let state = try await SingleReplyClient(reply: Data(reply.utf8))
            .boardState(agentID: "agent_live")

        #expect(state.blocks.count == 3, "the blocks must survive an unusable lane list")
        #expect(state.lanes == ["status", "artifacts"],
            "sections must be derived from the blocks, in first-appearance order, without duplicates")

        let served = """
        {"roomId":"rm_live","sessionId":"ses_live","vocabulary":"board.v1",\
        "servedSeq":9,"lanes":["artifacts","status"],"blocks":[\
        {"blockId":"status.main","lane":"status","kind":"status","rev":1,\
        "props":{"state":"working","text":"..."},"digest":{"title":"..."}}]}
        """
        let ordered = try await SingleReplyClient(reply: Data(served.utf8))
            .boardState(agentID: "agent_live")
        #expect(ordered.lanes == ["artifacts", "status"],
            "a served lane list must keep its own order over the blocks' order")
    }

    /// Every wait is decoded independently. If this regresses to making a bad
    /// wait fatal, this named test loses the two valid siblings or the block and
    /// fails rather than blessing a partially unreadable board.
    @Test func malformedWaitEntryDropsOnlyThatEntryAndKeepsTheBlock() async throws {
        let reply = """
        {"roomId":"rm_live","sessionId":"ses_live","vocabulary":"board.v1",\
        "servedSeq":175,"lanes":["status"],"blocks":[{\
        "blockId":"status.main","lane":"status","kind":"status","rev":1,\
        "props":{"state":"working","text":"Still working","waits":[\
        {"label":"viewer physics","on":"mason"},{"on":"CI"},\
        {"label":42,"on":"service"},{"label":"release gate","on":"ALE"}]},\
        "digest":{"title":"Still working","badge":"working"}}]}
        """

        let state = try await SingleReplyClient(reply: Data(reply.utf8))
            .boardState(agentID: "agent_live")
        let block = try #require(state.blocks.first)

        #expect(state.blocks.count == 1)
        guard case let .status(props) = block.props else {
            Issue.record("the malformed wait must not discard its status block")
            return
        }
        #expect(props.text == "Still working")
        #expect(state.waits(for: block) == [
            BoardStatusWait(label: "viewer physics", on: "mason"),
            BoardStatusWait(label: "release gate", on: "ALE"),
        ])
    }

    /// A newer status revision with no waits clears an older revision's waits;
    /// otherwise the screen would put stale blockers under current status text.
    @Test func newerStatusWithoutWaitsClearsOlderWaitsInTheSameFold() async throws {
        let reply = """
        {"roomId":"rm_live","sessionId":"ses_live","vocabulary":"board.v1",\
        "servedSeq":176,"lanes":["status"],"blocks":[\
        {"blockId":"status.main","lane":"status","kind":"status","rev":1,\
        "props":{"state":"working","text":"Waiting","waits":[\
        {"label":"old gate","on":"CI"}]},"digest":{"title":"Waiting"}},\
        {"blockId":"status.main","lane":"status","kind":"status","rev":2,\
        "props":{"state":"working","text":"Running again"},\
        "digest":{"title":"Running again"}}]}
        """

        let state = try await SingleReplyClient(reply: Data(reply.utf8))
            .boardState(agentID: "agent_live")
        let block = try #require(state.blocks.first)

        #expect(state.blocks.count == 1)
        guard case let .status(props) = block.props else {
            Issue.record("expected the folded status block")
            return
        }
        #expect(props.text == "Running again")
        #expect(state.waits(for: block).isEmpty)
    }

    /// The board reply must be decoded from the bytes the transport returned,
    /// not from a value tree rebuilt out of them.
    ///
    /// Both routes yield an identical BoardState, so asserting the decoded value
    /// cannot tell them apart. This distinguishes them by BEHAVIOUR instead: the
    /// reply carries a number that survives a direct decode and is altered by a
    /// Foundation round-trip, so the value that arrives says which path ran.
    ///
    /// Why it is worth a test at all: the round-trip is invisible — same result,
    /// same types, no error — and costs a full re-serialize and re-parse of the
    /// whole board on every poll, several times a minute, on a phone.
    @Test func boardStateDecodesTheTransportBytesDirectly() async throws {
        // A canary value, not a realistic one. Written with a decimal point,
        // 9007199254740993.0 (2^53 + 1) forces the value tree through Double,
        // which cannot represent it and rounds to ...992. Decoding the bytes
        // straight into Int64 keeps ...993. The daemon never sends this; the
        // point is that only the round-trip can change it, so the value that
        // arrives reports which path ran.
        let exact: Int64 = 9_007_199_254_740_993
        let reply = """
        {"roomId":"rm_x","sessionId":"ses_x","vocabulary":"v1",\
        "servedSeq":9007199254740993.0,"lanes":["chat"],"blocks":[]}
        """

        let client = SingleReplyClient(reply: Data(reply.utf8))
        let state = try await client.boardState(agentID: "agent_x")

        #expect(state.servedSeq == exact, """
            servedSeq came back as \(state.servedSeq) rather than \(exact), which \
            means the reply was rebuilt through a JSON value tree instead of \
            being decoded from the transport's bytes
            """)
    }

    /// A failing board.state keeps the summary the detail was opened with and
    /// surfaces the error beside it, rather than blanking the screen — the
    /// summary is what makes the degraded state readable.
    @Test func aFailingStateReadKeepsTheSummaryAndNamesTheError() async throws {
        let client = BoardsFixtureClient()
        let failing = try Self.summary(session: "sess_failing")

        let detail = BoardDetailViewModel(agentID: "agent_sess_failing", summary: failing, client: client)
        await detail.refresh()

        #expect(detail.board == nil)
        #expect(detail.status.message != nil)
        #expect(detail.summary?.session == "sess_failing")
    }

    /// A recovered read replaces the error with live state, so a transient
    /// failure does not leave the screen permanently degraded.
    @Test func aLaterSuccessfulReadClearsTheError() async throws {
        let client = BoardsFixtureClient()
        let rich = try Self.summary(session: "sess_rich")

        let detail = BoardDetailViewModel(agentID: "agent_sess_rich", summary: rich, client: client)
        await detail.refresh()

        #expect(detail.status == .live)
        #expect(detail.board != nil)
    }

    @Test func identicalSnapshotsDoNotRepublishButChangedSnapshotsReachBoardAndChat() async throws {
        let client = MutableBoardClient()
        let publications = PublicationCounter()
        let detail = BoardDetailViewModel(
            agentID: "agent_target", summary: try Self.summary(), client: client,
            didPublishBoard: { publications.count += 1 })

        await detail.refresh()
        #expect(publications.count == 1)

        // A duplicate snapshot must not publish again. Comparing the stored
        // value would pass even if the model had invalidated all observers.
        await detail.refresh()
        #expect(publications.count == 1)

        await client.advance()
        await detail.refresh()
        #expect(publications.count == 2)
        #expect(detail.board?.servedSeq == 2)
    }

    @Test func anUnchangedSnapshotStillRecoversStatusAfterAFailedPoll() async throws {
        let client = MutableBoardClient()
        let detail = BoardDetailViewModel(agentID: "agent_target", summary: try Self.summary(), client: client)
        await detail.refresh()
        #expect(detail.status == .live)

        await client.failNextRead()
        await detail.refresh()
        guard case .failed = detail.status else {
            Issue.record("the injected failure must put the model in its degraded state")
            return
        }

        // The next reply is byte-for-byte the initial snapshot. Recovery must
        // update status even though it must not republish the unchanged board.
        await detail.refresh()
        #expect(detail.status == .live)
        #expect(detail.board?.servedSeq == 1)
    }

    private static func summary(session: String = "ses_target") throws -> BoardSummary {
        let raw: [String: Any] = ["harness": "opencode", "session": session, "displayName": "ALE"]
        return try JSONDecoder().decode(
            BoardSummary.self, from: JSONSerialization.data(withJSONObject: raw))
    }
}

/// A board model polls while any screen showing it wants it to. SwiftUI runs an
/// arriving view's `task` before the departing view's `onDisappear`, so with a
/// plain start/stop pair the departing screen would cancel the poll the
/// arriving screen just started, and the board would freeze silently until
/// something restarted it. The model therefore keeps track of who asked.
@MainActor
struct BoardPollOwnershipTests {
    /// Built through the production decoder rather than hand-constructed, so the
    /// fixture cannot drift from the shape the app actually receives.
    private func model() throws -> BoardDetailViewModel {
        let raw: [String: Any] = ["harness": "opencode", "session": "sess_rich", "displayName": "ALE"]
        let summary = try JSONDecoder().decode(
            BoardSummary.self, from: JSONSerialization.data(withJSONObject: raw))
        return BoardDetailViewModel(agentID: "agent_sess_rich", summary: summary, client: BoardsFixtureClient())
    }

    /// The ordering that broke it: Chat starts, then Board (already leaving)
    /// stops. Polling must survive, because a screen still wants it.
    @Test func anArrivingScreenSurvivesTheDepartingScreensStop() throws {
        let model = try model()
        model.startPolling(owner: "board")
        #expect(model.isPolling)

        // SwiftUI's real order across a switch from Board to Chat.
        model.startPolling(owner: "chat")
        model.stopPolling(owner: "board")

        #expect(model.isPolling, "the arriving screen still wants polling")
    }

    /// And it genuinely stops once no screen wants it, so a popped detail does
    /// not poll forever in the background.
    @Test func pollingStopsWhenTheLastOwnerLeaves() throws {
        let model = try model()
        model.startPolling(owner: "board")
        model.startPolling(owner: "chat")

        model.stopPolling(owner: "board")
        #expect(model.isPolling)

        model.stopPolling(owner: "chat")
        #expect(model.isPolling == false, "no screen wants polling any more")
    }

    /// A repeated start from the same screen (a scene-phase change while
    /// visible) must not leak an owner that keeps polling alive forever.
    @Test func aRepeatedStartFromOneScreenIsIdempotent() throws {
        let model = try model()
        model.startPolling(owner: "chat")
        model.startPolling(owner: "chat")

        model.stopPolling(owner: "chat")
        #expect(model.isPolling == false, "one screen's repeated starts need one stop")
    }
}

@MainActor
private final class PublicationCounter {
    var count = 0
}

private actor MutableBoardClient: ManagementClient {
    private var sequence: UInt64 = 1
    private var failsNext = false

    func advance() { sequence = 2 }
    func failNextRead() { failsNext = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if failsNext {
            failsNext = false
            throw ManagementCallError(message: "injected board failure")
        }
        let blockID = sequence == 1 ? "chat_1" : "chat_2"
        let text = sequence == 1 ? "first" : "second"
        return try JSONSerialization.data(withJSONObject: [
            "roomId": "rm_target", "sessionId": "ses_target", "vocabulary": "v1",
            "servedSeq": sequence, "lanes": ["chat"],
            "blocks": [[
                "blockId": blockID, "lane": "chat", "kind": "text", "rev": 1,
                "props": ["text": text], "digest": ["title": text],
            ]],
        ])
    }
}

/// Serves one canned reply to any call, so a test can pin exactly what bytes
/// reach the decoder.
private struct SingleReplyClient: ManagementClient {
    let reply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reply
    }
}
