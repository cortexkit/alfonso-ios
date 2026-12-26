import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

private func agentBoardSample(_ set: String, _ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/\(set)/\(name)"))
}

/// Requests and replies from prefrontal's tagged samples. Comparing the
/// transported params and decoding the served bytes catches mismatches on
/// both sides of a read.
///
/// A `bv2-` version is a fingerprint of the reply itself, leaving out each
/// ask's age and each wait's rotten verdict, which depend on the clock. A
/// wait's `refState` is in the fingerprint, so a board whose ask finished is
/// read again; the rotten verdict isn't needed to tell that a wait has ended
/// (`BoardLanePresentation.waitHasEnded`). The phone treats versions as
/// opaque, so the prefix needs no code.
@MainActor
struct BoardVersionVectorTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/board-versions-v2.1")
    // PageAuditPreviewTests still renders the original v2 state fixture.
    private static let legacyDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/board-versions-v2")

    private static let digests = [
        "README.md": "cab4799c7ab3fdb92d8d73e8b01904984fd186087e11fe4f9040e69d4b6fbfb3",
        "SHA256SUMS": "ca47d012655af552501cbe183cb3cddff57b18049d5310178507b8f382a75e98",
        "state-rotten-wait.json": "e653cfda437483836a1bb08a5ae2e1bea36779d6d6fbce497f2928e07731ec89",
        "state.json": "50425ff181afdc1b1d23cc5a47177b6a03b7138fd0e1e6b6aa9edb634b8d5c71",
        "unchanged.json": "c987331e092c41d709828d6b2480d41fada5a66ac72ed3248557e8f92786022f",
        "versions.json": "335c65f0ae0da5c1b933687c8ff28d8df5b54200f6446f6d3fb219c169678b8c",
    ]
    private static let version = "bv2-0053c7d3cf63b7d080d248aaf9bda107"

    private static func reply(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    @Test func theRepliesMatchThePinnedDigests() throws {
        for (name, pinned) in Self.digests {
            let digest = SHA256.hash(data: try Data(contentsOf: Self.legacyDirectory.appendingPathComponent(name)))
                .map { String(format: "%02x", $0) }.joined()
            #expect(digest == pinned, "\(name) changed")
        }
    }

    @Test func aFullReplyNamesItsVersion() async throws {
        let client = ScriptedBoard([try Self.reply("state-agent.reply.json")])
        guard case let .board(state, _, version) = try await client.boardStateRead(agentID: "agent_vector_head")
        else { Issue.record("state-agent.reply.json wasn't read as a full board"); return }
        #expect(state.agentID == "agent_vector_head")
        #expect(state.sessionID == "ses_dispatch")
        #expect(version == Self.version)
        try await Self.expectRequest(from: client, fixture: "state-agent.request.json")
    }

    @Test func theUnchangedReplyKeepsTheNamedVersion() async throws {
        let client = ScriptedBoard([try Self.reply("unchanged.json")])
        let read = try await client.boardStateRead(
            agentID: "agent_vector_head", ifVersion: Self.version)
        guard case let .unchanged(version) = read
        else { Issue.record("unchanged.json wasn't read as unchanged"); return }
        #expect(version == Self.version)
        #expect(await client.requests.first?["ifVersion"] as? String == Self.version)
    }

    /// `unchanged` only means something relative to the version a read named.
    /// A read that named none has no board to keep, so such an answer is
    /// treated as an error rather than as an empty board.
    @Test func anUnchangedAnswerToAFullReadIsRefused() async throws {
        let client = ScriptedBoard([try Self.reply("unchanged.json")])
        await #expect(throws: ManagementCallError.self) {
            _ = try await client.boardStateRead(agentID: "agent_vector_head")
        }
    }

    @Test func theBatchReadsVersionsAndRefusals() async throws {
        let client = ScriptedBoard([try Self.reply("versions-agent.reply.json")])
        let versions = try await client.boardVersions(
            agentIDs: ["agent_vector_head", "agent_vector_runner", "agent_unknown"])
        #expect(versions == [
            "agent_vector_head": .current(.init(session: "ses_dispatch", version: Self.version)),
            "agent_vector_runner": .current(.init(session: "ses_runner", version: "bv2-678ae4c5cd84799e23bbc2843099a8f7")),
            "agent_unknown": .refused(code: "not_found"),
        ])
        try await Self.expectRequest(from: client, fixture: "versions-agent.request.json")
    }

    @Test func nativeBatchReadsVersionsWithoutSessionsAndKeepsRefusals() async throws {
        let client = ScriptedBoard([try agentBoardSample("board-versions-v3", "versions.json")])
        let versions = try await client.boardVersions(
            agentIDs: ["ag_unwritten_head", "ag_unwritten_runner", "ag_missing"])
        #expect(versions == [
            "ag_unwritten_head": .current(.init(session: nil, version: "bv2-332310d21663b0f814c6f7c4a792a1f6")),
            "ag_unwritten_runner": .current(.init(session: nil, version: "bv2-5953b1f24e6ba1aaabfe4bd52ca3701e")),
            "ag_missing": .refused(code: "not_found"),
        ])
    }

    @Test func batchDropsAnEntryWithNeitherAVersionNorAnError() async throws {
        let client = ScriptedBoard([FleetTestReplies.data(["boards": [
            ["agentId": "no_version"],
            ["agentId": "empty_version", "version": ""],
        ]])])
        #expect(try await client.boardVersions(agentIDs: ["no_version", "empty_version"]).isEmpty)
    }

    @Test func compatibilityBatchKeepsBothKindsOfSessionAndTheRefusal() async throws {
        let client = ScriptedBoard([try agentBoardSample("board-versions-v3.1", "versions.json")])
        let versions = try await client.boardVersions(
            agentIDs: ["ag_live_sample", "ag_sessionless_sample", "ag_missing"])
        #expect(versions == [
            "ag_live_sample": .current(.init(session: "ses_live_board_sample", version: "bv2-55509be738342c10f53d098c91c92c88")),
            "ag_sessionless_sample": .current(.init(session: "ag_sessionless_sample", version: "bv2-b1a583d616b094df2c5fc08d67eadec0")),
            "ag_missing": .refused(code: "not_found"),
        ])
    }

    @Test func nativeFullReplyNamesItsAgentAndVersionWithoutSession() async throws {
        let client = ScriptedBoard([try agentBoardSample("board-versions-v3", "state.json")])
        guard case let .board(state, _, version) = try await client.boardStateRead(agentID: "ag_unwritten_head")
        else { Issue.record("the native reply wasn't read as a full board"); return }
        #expect(state.agentID == "ag_unwritten_head")
        #expect(state.sessionID == nil)
        #expect(version == "bv2-332310d21663b0f814c6f7c4a792a1f6")
    }

    @Test(arguments: [
        ("state.json", "ag_live_sample", "ses_live_board_sample", "bv2-55509be738342c10f53d098c91c92c88"),
        ("state-no-session.json", "ag_sessionless_sample", "ag_sessionless_sample", "bv2-b1a583d616b094df2c5fc08d67eadec0"),
    ])
    func compatibilityFullReplyKeepsItsSessionField(
        file: String, agentID: String, session: String, version: String
    ) async throws {
        let client = ScriptedBoard([try agentBoardSample("board-versions-v3.1", file)])
        guard case let .board(state, _, readVersion) = try await client.boardStateRead(agentID: agentID)
        else { Issue.record("the compatibility reply wasn't read as a full board"); return }
        #expect(state.agentID == agentID)
        #expect(state.sessionID == session)
        #expect(readVersion == version)
    }

    @Test func nativeUnchangedReplyKeepsTheNamedVersion() async throws {
        let client = ScriptedBoard([try agentBoardSample("board-versions-v3", "unchanged.json")])
        let version = "bv2-332310d21663b0f814c6f7c4a792a1f6"
        let read = try await client.boardStateRead(agentID: "ag_unwritten_head", ifVersion: version)
        guard case let .unchanged(readVersion) = read
        else { Issue.record("the native reply wasn't read as unchanged"); return }
        #expect(readVersion == version)
    }

    private static func expectRequest(from client: ScriptedBoard, fixture: String) async throws {
        let expected = try #require(try JSONSerialization.jsonObject(with: reply(fixture)) as? NSDictionary)
        let method = try #require(await client.methods.first)
        let params = try #require(await client.requests.first)
        let wire = try FedManagementClient.wireParams(params, harness: "phone", sessionID: "phone-session",
                                                       callerDirectory: "phone-directory", method: method)
        let body = try JSONSerialization.jsonObject(with: wire.jsonData())
        #expect(["method": method, "params": body] as NSDictionary == expected)
    }

    /// More agents than one call accepts are split across calls, in order.
    @Test func aLongListIsSplitAcrossCalls() async throws {
        let agentIDs = (0..<70).map { "agent_\($0)" }
        let client = ScriptedBoard(Array(repeating: try Self.reply("versions-agent.reply.json"), count: 2))
        _ = try await client.boardVersions(agentIDs: agentIDs)
        let batches = await client.requests.map { $0["agentIds"] as? [String] ?? [] }
        #expect(batches.map(\.count) == [64, 6])
        #expect(batches.flatMap { $0 } == agentIDs)
    }
}

/// Waits on something outside the fleet, as the computer serves them: a
/// `board.state` reply copied byte for byte from prefrontal's tag
/// `board-external-waits-vectors-v1`, with one item waiting on a person's
/// reply to a GitHub issue and one on a CI run. Each wait's reference is
/// `external:` followed by the agent's own words for what it waits on.
@MainActor
struct ExternalWaitSampleTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/board-external-waits-v1")

    @Test func theSampleMatchesItsPinnedDigests() throws {
        let pinned = [
            "board-state.json": "19fd91099a9435092f3caad9b162df981e65750695c73430f6dc225cfe036449",
            "README.md": "b09869a45190b33e6bb840340513a6c667f1f5c9578be57c56488d24dc36f174",
        ]
        for (name, digest) in pinned {
            let data = try Data(contentsOf: Self.directory.appendingPathComponent(name))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest, "\(name) changed")
        }
    }

    /// Each item's line names what it waits on in the agent's words, whatever
    /// its `on` says: a person's handle for one, "CI" for the other.
    @Test func eachItemSaysWhatItWaitsFor() async throws {
        let data = try Data(contentsOf: Self.directory.appendingPathComponent("board-state.json"))
        guard case let .board(state, _, _) = try await ScriptedBoard([data]).boardStateRead(
            agentID: "agent_vector_head")
        else { Issue.record("the sample wasn't read as a whole board"); return }
        var labels: [String: String] = [:]
        for case let .lane(lane) in state.laneBlocks {
            for item in lane.items {
                let meta = AgentPagePresentation.meta(for: item, now: Date(timeIntervalSince1970: 1_791_936_529))
                if case let .waitingOn(label, agentID, _) = meta {
                    #expect(agentID == nil, "\(item.id) named an agent")
                    labels[item.id] = label
                }
            }
        }
        #expect(labels == [
            "d8143fa6": "GitHub issue cortexkit/aft#758, reply from somebody",
            "31b89dfd": "CI run 10000000001 on cortexkit/prefrontal",
        ])
    }
}

/// Waits whose asks finished, as the computer serves them. The sample has one
/// wait the computer called rotten, whose board owner went idle after the
/// referenced ask finished, and one it didn't, whose owner went idle before
/// the ask finished. Both have ended.
@MainActor
struct EndedWaitSampleTests {
    /// The waits in `state-rotten-wait.json`, by item id, decoded through
    /// `boardStateRead`, the call the phone reads every board with.
    private static func waits() async throws -> [String: BoardLaneWait] {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/board-versions-v2.1/state-rotten-wait.json"))
        guard case let .board(state, _, _) = try await ScriptedBoard([data]).boardStateRead(
            agentID: "agent_vector_head")
        else { throw ManagementCallError(message: "the sample wasn't read as a whole board") }
        var waits: [String: BoardLaneWait] = [:]
        for case let .lane(lane) in state.laneBlocks {
            for item in lane.items {
                if let wait = item.wait { waits[item.id] = wait }
            }
        }
        return waits
    }

    @Test func theSampleDecodesBothVerdicts() async throws {
        let waits = try await Self.waits()
        let rotten = try #require(waits["wait-rotten"])
        let fresh = try #require(waits["wait-not-rotten"])
        #expect(rotten.rotten == true)
        #expect(rotten.lastIdleTransitionMs == 1_700_000_000_001)
        #expect(fresh.rotten == nil, "the sample leaves the verdict out when it is false")
        #expect(fresh.refTerminalAtMs == 1_700_000_000_002)
        #expect(fresh.lastIdleTransitionMs == 1_700_000_000_001)
        // Both asks finished, so neither wait still needs the reader, rotten
        // or not.
        #expect(BoardLanePresentation.waitHasEnded(rotten))
        #expect(BoardLanePresentation.waitHasEnded(fresh),
                "a wait whose ask finished, but isn't rotten, still counted as waiting")
    }

    /// Even when a board poll changes nothing, the controller calls its minute
    /// update with the current time. Preparation uses that supplied time.
    @Test func theAgentPageRedrawsEachMinuteWithThatMinutesTime() throws {
        func source(_ path: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)
        }
        let page = try source("Alfonso/Home/AgentBoardPageController.swift")
        #expect(page.contains("final class AgentBoardPageController"), "the scan didn't find the agent page")
        // First, check the check: it must find a direct `Date()` call, and
        // must not mistake a passed-in `now` for one.
        #expect(Self.readsTheClock("AgentPagePresentation.meta(for: item, now: Date())"))
        #expect(!Self.readsTheClock("AgentPagePresentation.meta(for: item, now: now)"))

        #expect(page.contains("Task.sleep(for: .seconds(delay))"), "the board stopped updating on its own")
        #expect(page.contains("self.minuteTick(at: Date())"), "the board no longer passes the tick's time")
        #expect(page.contains("prepare(input, at: now)"))
        for path in ["Alfonso/Home/AgentBoardRows.swift", "Alfonso/Home/AgentPagePresentation.swift"] {
            #expect(!Self.readsTheClock(try source(path)), "\(path) ignores the supplied time")
        }
    }

    private static func readsTheClock(_ text: String) -> Bool { text.contains("Date()") }
}

/// Each read names the version of the board on screen, so when the board
/// hasn't changed the computer answers with a few bytes instead of the whole
/// board. These tests check which version a read names, and what the page
/// does with the answer.
@MainActor
struct BoardVersionModelTests {
    private let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("board-versions-\(UUID().uuidString)", isDirectory: true))

    private static func summary() throws -> BoardSummary {
        let raw: [String: Any] = ["harness": "opencode", "session": "ses_kept", "displayName": "ALF"]
        return try JSONDecoder().decode(
            BoardSummary.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    @Test func aSavedNativeBoardShowsBeforeAnyRead() async throws {
        let agentID = "ag_unwritten_head"
        store.save(try agentBoardSample("board-versions-v3", "state.json"), agentID: agentID)
        await store.settle()
        let client = ScriptedBoard([])

        let model = BoardDetailViewModel(agentID: agentID, summary: try Self.summary(), client: client, snapshots: store)

        #expect(model.board?.agentID == agentID)
        #expect(model.heldRevision == BoardRevision(session: nil, version: "bv2-332310d21663b0f814c6f7c4a792a1f6"))
        #expect(await client.requests.isEmpty)
    }

    @Test func aSavedCompatibilityBoardFromAnotherSessionDoesNotShow() async throws {
        let agentID = "ag_live_sample"
        store.save(try agentBoardSample("board-versions-v3.1", "state.json"), agentID: agentID)
        await store.settle()
        let client = ScriptedBoard([])

        let model = BoardDetailViewModel(agentID: agentID, summary: try Self.summary(), client: client, snapshots: store)

        #expect(model.board == nil)
        #expect(model.heldRevision == nil)
        #expect(await client.requests.isEmpty)
    }

    @Test func aKeptBoardsVersionIsNamedOnTheFirstRead() async throws {
        store.save(VersionedBoards.reply(session: "ses_kept", version: "v1", seq: 4),
                   agentID: "kept")
        await store.settle()
        let client = VersionedBoards(versions: ["ses_kept": "v1"], sessions: ["kept": "ses_kept"])
        let board = BoardDetailViewModel(agentID: "kept", summary: try Self.summary(), client: client, snapshots: store)

        await board.refresh()
        #expect(await client.boardReads.first?["ifVersion"] as? String == "v1",
                "the first read asked for the whole board the phone already holds")
        #expect(board.board?.servedSeq == 4, "an unchanged answer replaced the kept board")
        #expect(board.status == .live)
    }

    @Test func aFullReadsVersionIsNamedOnTheNextRead() async throws {
        let client = VersionedBoards(versions: ["ses_kept": "v2"], sessions: ["kept": "ses_kept"])
        let board = BoardDetailViewModel(agentID: "kept", summary: try Self.summary(), client: client, snapshots: store)

        await board.refresh()
        #expect(await client.boardReads.first?["ifVersion"] == nil)
        #expect(board.heldVersion == "v2")
        await board.refresh()
        #expect(await client.boardReads.last?["ifVersion"] as? String == "v2")
    }

    @Test func aReplyForANewHeadSessionReplacesTheAgentsSnapshot() async throws {
        let client = ScriptedBoard([
            VersionedBoards.reply(session: "ses_kept", version: "v1", seq: 4),
            VersionedBoards.reply(session: "ses_new", version: "v1", seq: 4),
        ])
        let board = BoardDetailViewModel(agentID: "kept", summary: try Self.summary(), client: client, snapshots: store)

        await board.refresh()
        #expect(board.board?.sessionID == "ses_kept")
        await board.refresh()
        #expect(board.board?.sessionID == "ses_new")
        #expect(board.heldRevision == BoardRevision(session: "ses_new", version: "v1"))
        await store.settle()
        let stored = try #require(store.load(agentID: "kept"))
        #expect(try BoardStateDecoding.presentation(from: stored).sessionID == "ses_new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).count == 1)
        #expect(await client.requests.compactMap { $0["agentId"] as? String } == ["kept", "kept"])
    }

    /// An unchanged answer stores nothing new, so it moves the stored copy's
    /// date instead, which keeps a board in use from being pruned.
    @Test func anUnchangedAnswerKeepsAKeptBoardFromBeingPruned() async throws {
        store.save(VersionedBoards.reply(session: "ses_kept", version: "v1", seq: 4),
                   agentID: "kept")
        await store.settle()
        let file = try #require(try FileManager.default.contentsOfDirectory(
            at: store.directory, includingPropertiesForKeys: nil).first)
        let longAgo = Date().addingTimeInterval(-(BoardSnapshotStore.retention + 3_600))
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path)

        let board = BoardDetailViewModel(
            agentID: "kept", summary: try Self.summary(),
            client: VersionedBoards(versions: ["ses_kept": "v1"], sessions: ["kept": "ses_kept"]),
            snapshots: store)
        await board.refresh()
        await store.settle()
        store.pruneStale()
        await store.settle()
        #expect(store.load(agentID: "kept") != nil,
                "a board still in use was pruned")
    }
}

/// The home screen batches board versions across harnesses and
/// reads only the boards that changed.
@MainActor
struct BackgroundBoardVersionTests {
    @Test func nativeVersionsReadEachKeptCompatibilityBoardOnceDespiteUnchangedTokens() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("board-background-native-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardSnapshotStore(directory: directory)
        let agents = ["same", "moved", "new", "pi"]
        for agentID in agents {
            let session = try #require(VersionedBoards.sessionByAgent[agentID])
            store.save(VersionedBoards.reply(session: session, version: "v-\(session)", seq: 1), agentID: agentID)
        }
        await store.settle()
        let sessions = agents.compactMap { VersionedBoards.sessionByAgent[$0] }
        let client = VersionedBoards(versions: Dictionary(uniqueKeysWithValues: sessions.map { ($0, "v-\($0)") }))
        let coordinator = HomeShellLiveCoordinator(client: client, boardSnapshots: store, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        let focused = try #require(controller.focusedAgentID)
        let focusedSession = try #require(VersionedBoards.sessionByAgent[focused])
        let page = try #require(coordinator.boardController(for: focused) as? AgentBoardPageController)
        let model = try #require(page.source.board)
        page.source.setPolling(true)
        defer { page.source.setPolling(false) }
        try #require(model.heldRevision == BoardRevision(session: focusedSession, version: "v-\(focusedSession)"))
        let now = Date()
        let checkInterval = HomeShellLiveCoordinator.backgroundBoardCheckInterval + 1

        await coordinator.refreshBoardsInBackground(now: now)
        #expect(await client.fullReads(excluding: nil).isEmpty)

        await client.switchToNativeReplies()
        await coordinator.refreshBoardsInBackground(now: now.addingTimeInterval(checkInterval))
        let fullReads = await client.fullReads(excluding: nil)
        #expect(fullReads.sorted() == sessions.sorted())
        #expect(model.heldRevision == BoardRevision(session: nil, version: "v-\(focusedSession)"))
        await store.settle()
        let stored = await store.storedRevisions(agentIDs: agents)
        #expect(stored.count == agents.count)
        for (agentID, revision) in stored {
            let session = try #require(VersionedBoards.sessionByAgent[agentID])
            #expect(revision == BoardRevision(session: nil, version: "v-\(session)"))
        }

        await coordinator.refreshBoardsInBackground(now: now.addingTimeInterval(2 * checkInterval))
        await model.refresh()
        #expect(await client.versionChecks.count == 3)
        #expect(await client.fullReads(excluding: nil) == fullReads)
    }

    @Test func onlyChangedBoardsAreReadAfterOneBatchedCheck() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("board-background-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardSnapshotStore(directory: directory)
        // Kept from an earlier launch: one board at the version the computer
        // still reports, and one at an older version.
        store.save(VersionedBoards.reply(session: "ses_same", version: "v-same", seq: 1),
                    agentID: "same")
        store.save(VersionedBoards.reply(session: "ses_moved", version: "v-old", seq: 1),
                    agentID: "moved")
        await store.settle()

        let client = VersionedBoards(versions: [
            "ses_same": "v-same", "ses_moved": "v-moved", "ses_new": "v-new", "pi_new": "v-pi",
        ])
        let coordinator = HomeShellLiveCoordinator(client: client, boardSnapshots: store, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        let focused = try #require(controller.focusedAgentID)
        let focusedSession = VersionedBoards.sessionByAgent[focused]
        let now = Date()

        await coordinator.refreshBoardsInBackground(now: now)
        let checks = await client.versionChecks
        #expect(checks.map { Set($0["agentIds"] as? [String] ?? []) } == [["same", "moved", "new", "refused", "pi"]])
        #expect(checks.map { Set($0.keys) } == [["agentIds"]])
        let expected = Set(["ses_moved", "ses_new", "pi_new"]).subtracting([focusedSession].compactMap { $0 })
        let firstRound = await client.fullReads(excluding: focusedSession)
        #expect(Set(firstRound) == expected && firstRound.count == expected.count,
                "the boards read weren't exactly the changed ones, once each: \(firstRound)")

        // Within the check interval nothing is checked or read again.
        await coordinator.refreshBoardsInBackground(now: now.addingTimeInterval(5))
        #expect(await client.versionChecks.count == 1)
        #expect(await client.fullReads(excluding: focusedSession) == firstRound,
                "a board was read again although its version hadn't moved")

        // A board that moves is read after the next check, and only that one.
        await client.move("ses_same", to: "v-same-2")
        await coordinator.refreshBoardsInBackground(
            now: now.addingTimeInterval(HomeShellLiveCoordinator.backgroundBoardCheckInterval + 1))
        #expect(await client.versionChecks.count == 2)
        if focusedSession != "ses_same" {
            #expect(await client.fullReads(excluding: focusedSession) == firstRound + ["ses_same"],
                    "after ses_same moved, the reads weren't exactly that board")
        }
    }

    @Test func aBatchRefusalDoesNotClearThePagesHeldBoard() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("board-batch-refusal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardSnapshotStore(directory: directory)
        store.save(VersionedBoards.reply(session: "ses_refused", version: "v1", seq: 4), agentID: "refused")
        await store.settle()

        let client = VersionedBoards(versions: [:])
        let coordinator = HomeShellLiveCoordinator(client: client, boardSnapshots: store, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        await coordinator.pollOnce()
        let page = try #require(coordinator.boardController(for: "refused") as? AgentBoardPageController)
        let model = try #require(page.source.board)
        try #require(model.board?.servedSeq == 4)

        await coordinator.refreshBoardsInBackground()
        #expect(await client.versionChecks.contains { ($0["agentIds"] as? [String])?.contains("refused") == true })
        #expect(await client.boardReads.allSatisfy { $0["agentId"] as? String != "refused" })
        #expect(model.board?.servedSeq == 4)
        #expect(model.status == .idle)
        await store.settle()
        #expect(store.load(agentID: "refused") != nil)
    }
}

/// Answers each call with the next scripted reply, and records its params.
private actor ScriptedBoard: ManagementClient {
    private var replies: [Data]
    private(set) var methods: [String] = []
    private(set) var requests: [[String: any Sendable]] = []

    init(_ replies: [Data]) {
        self.replies = replies
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        methods.append(method)
        requests.append(params)
        guard !replies.isEmpty else { throw ManagementCallError(message: "no scripted reply left") }
        return replies.removeFirst()
    }
}

/// A computer serving a small fleet and each agent's board at a set version.
/// It answers `unchanged` to a read that names the current version, and
/// refuses the board of the agent named Refused.
private actor VersionedBoards: ManagementClient {
    static let sessionByAgent = [
        "same": "ses_same", "moved": "ses_moved", "new": "ses_new", "refused": "ses_refused",
        "pi": "pi_new",
    ]

    private var versions: [String: String]
    private let sessions: [String: String]
    private var sendsNativeReplies = false
    private(set) var versionChecks: [[String: any Sendable]] = []
    private(set) var boardReads: [[String: any Sendable]] = []
    /// The sessions answered with a whole board, in order.
    private var fullReadSessions: [String] = []
    private let projects = ProjectsFixtureClient()

    init(versions: [String: String], sessions: [String: String] = VersionedBoards.sessionByAgent) {
        self.versions = versions
        self.sessions = sessions
    }

    func move(_ session: String, to version: String) {
        versions[session] = version
    }

    func switchToNativeReplies() {
        sendsNativeReplies = true
    }

    /// The sessions answered with a whole board, in order, other than
    /// `excluded`: the focused agent's page may read its own board.
    func fullReads(excluding excluded: String?) -> [String] {
        fullReadSessions.filter { $0 != excluded }
    }

    static func reply(session: String, version: String, seq: Int) -> Data {
        FleetTestReplies.data([
            "roomId": "rm_\(session)", "sessionId": session, "vocabulary": "v1",
            "servedSeq": seq, "version": version, "lanes": ["status"],
            "blocks": [[
                "blockId": "status.main", "lane": "status", "kind": "status", "rev": seq,
                "props": ["text": "Working \(seq)"], "digest": ["title": "Working"],
            ]],
        ])
    }

    private static func residence(_ harness: String, _ session: String) -> [String: Any] {
        ["harness": harness, "state": "active", "session": session]
    }

    private static var rows: [[String: Any]] { [
        ["agentId": "same", "displayName": "Same", "residence": residence("opencode", "ses_same")],
        ["agentId": "moved", "displayName": "Moved", "residence": residence("opencode", "ses_moved")],
        ["agentId": "new", "displayName": "New", "residence": residence("opencode", "ses_new")],
        ["agentId": "refused", "displayName": "Refused", "residence": residence("opencode", "ses_refused")],
        ["agentId": "pi", "displayName": "Pi", "residence": residence("pi", "pi_new")],
    ] }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(Self.rows, method: method)
        case FedOperation.boardVersions.rawValue:
            versionChecks.append(params)
            let agentIDs = params["agentIds"] as? [String] ?? []
            return FleetTestReplies.data(["boards": agentIDs.map { id -> [String: Any] in
                guard let session = sessions[id], let version = versions[session] else {
                    return ["agentId": id, "session": NSNull(),
                            "error": ["code": "not_found", "message": "no board for this agent"]]
                }
                if sendsNativeReplies { return ["agentId": id, "version": version] }
                return ["agentId": id, "session": session, "version": version]
            }])
        case FedOperation.boardState.rawValue:
            boardReads.append(params)
            guard let id = params["agentId"] as? String, let session = sessions[id],
                  let version = versions[session] else {
                throw ManagementCallError(message: "no board", code: "not_found")
            }
            if params["ifVersion"] as? String == version {
                return FleetTestReplies.data(["agentId": id, "unchanged": true, "version": version])
            }
            fullReadSessions.append(session)
            if sendsNativeReplies {
                return FleetTestReplies.data([
                    "agentId": id, "version": version, "vocabulary": "board-wire-v1",
                    "servedSeq": 1, "blocks": [], "laneBlocks": [], "servedBlocks": 0, "totalBlocks": 0,
                ])
            }
            return Self.reply(session: session, version: version, seq: 2)
        default:
            return try await projects.call(method: method, params: params)
        }
    }
}
