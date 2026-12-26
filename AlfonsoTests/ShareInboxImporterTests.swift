import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The app's side of sharing: the shares the share sheet left behind are sent
/// under their own ids, and the share sheet's list of agents and rooms follows
/// the app's lists.
@MainActor
@Suite(.serialized)
struct ShareInboxImporterTests: AsyncPredicateTestWaits {
    private static let computer = "k1"
    private static let session = "ses_share"

    private static func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func outbox(evidence: MessageDedupeEvidence = MessageDedupeEvidenceTests.fresh()) -> MessageOutbox {
        MessageOutbox(dedupeEvidence: evidence, retryInterval: .seconds(60))
    }

    private func agentShare(_ id: String, state: ShareInboxItem.State = .notSent) -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(timeIntervalSince1970: 100),
            target: .agent(agentId: "a1", session: Self.session, harness: "opencode", computer: Self.computer),
            text: "Look\n\n[Page](https://example.com)", state: state)
    }

    private func roomShare(_ id: String) -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(timeIntervalSince1970: 100),
            target: .room(roomId: "room_1", computer: Self.computer), text: "For the room", state: .notSent)
    }

    private func importer(
        root: URL, outbox: MessageOutbox, store: SentMessageStore, client: (any ManagementClient)?,
        sender: ScriptedSender, said: SaidLog
    ) -> ShareInboxImporter {
        ShareInboxImporter(
            root: root, outbox: outbox, store: store,
            client: { $0 == Self.computer ? client : nil },
            makeSender: { _, _ in sender },
            onShareRefused: { said.lines.append($0) })
    }


    // MARK: Agents

    @Test func aShareForAnAgentIsSentThroughTheOutboxUnderItsOwnID() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try agentShare("share-1").save(to: root)
        let sender = ScriptedSender([])
        let store = SentMessageStore(directory: Self.folder("share-records"))
        let said = SaidLog()
        // Held for the whole test: the outbox's sending task holds it weakly,
        // as the app's one shared outbox never goes away.
        let box = outbox()
        await importer(root: root, outbox: box, store: store, client: ShareRoomsClient(),
                       sender: sender, said: said).drain()

        #expect(ShareInboxItem.loadAll(from: root).isEmpty, "the share stayed in the inbox")
        #expect(await eventually { await sender.clientMessageIDs == ["share-1"] })
        #expect(await sender.sent == ["Look\n\n[Page](https://example.com)"])
        #expect(await store.messages(forSession: Self.session).map(\.id) == ["share-1"],
                "the chat has no record of the share")
        #expect(said.lines.isEmpty)
        withExtendedLifetime(box) {}
    }

    @Test func aRunningImporterTakesANewShareOnTheExtensionSignal() async throws {
        let root = Self.folder("share-inbox")
        let records = Self.folder("share-records")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: records)
        }
        try agentShare("at-start").save(to: root)
        let box = outbox()
        let sender = ScriptedSender([])
        let inbox = importer(root: root, outbox: box, store: SentMessageStore(directory: records),
                             client: ShareRoomsClient(), sender: sender, said: SaidLog())
        inbox.start()
        try #require(await eventually { await sender.clientMessageIDs == ["at-start"] })
        try agentShare("while-running").save(to: root)
        ShareInboxSignal.post()
        #expect(await eventually { await sender.clientMessageIDs == ["at-start", "while-running"] })
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        withExtendedLifetime((inbox, box)) {}
    }

    @Test func aShareThatMayHaveArrivedIsHeldWithoutRepeatEvidence() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try agentShare("share-2", state: .uncertain).save(to: root)
        let sender = ScriptedSender([])
        let box = outbox()
        await importer(root: root, outbox: box, store: SentMessageStore(directory: Self.folder("share-records")),
                       client: ShareRoomsClient(), sender: sender, said: SaidLog()).drain()

        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(box.visibleProblem(for: "share-2")?.kind == .uncertain
                    || box.standing(for: "share-2")?.problem?.kind == .uncertain,
                "an uncertain share wasn't held")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.sent.isEmpty, "a share that may have arrived was sent again without evidence")
    }

    /// A share that may have arrived is never sent again, even when its
    /// computer has shown it recognises repeated message ids: it may have run
    /// through the share sheet's own share session, whose record of it this
    /// session's repeat check can't see.
    @Test func aShareThatMayHaveArrivedIsNeverSentAgainEvenWhenRepeatsAreRecognised() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try agentShare("share-3", state: .uncertain).save(to: root)
        let evidence = MessageDedupeEvidenceTests.fresh()
        await evidence.note(receiptShowsRepeats: true, session: Self.session, computer: Self.computer)
        let sender = ScriptedSender([])
        let box = outbox(evidence: evidence)
        await importer(root: root, outbox: box,
                       store: SentMessageStore(directory: Self.folder("share-records")),
                       client: ShareRoomsClient(), sender: sender, said: SaidLog()).drain()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.clientMessageIDs.isEmpty, "a share that may have arrived was sent again")
        #expect(!box.allowsSendingAgain(recordID: "share-3"))
        withExtendedLifetime(box) {}
    }

    @Test func aShareForAComputerNoLongerPairedIsDroppedAndSaid() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try agentShare("share-4").save(to: root)
        let said = SaidLog()
        await importer(root: root, outbox: outbox(), store: SentMessageStore(directory: Self.folder("share-records")),
                       client: nil, sender: ScriptedSender([]), said: said).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(said.lines.count == 1)
    }

    // MARK: Rooms

    @Test func aRoomShareIsPostedUnderItsSendID() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try roomShare("share-5").save(to: root)
        let client = ShareRoomsClient()
        await importer(root: root, outbox: outbox(), store: SentMessageStore(directory: Self.folder("share-records")),
                       client: client, sender: ScriptedSender([]), said: SaidLog()).drain()
        #expect(client.posts.map(\.sendId) == ["share-5"])
        #expect(client.posts.map(\.text) == ["For the room"])
        #expect(client.posts.map(\.roomId) == ["room_1"])
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
    }

    @Test func aRoomShareThatCantReachItsComputerStaysForTheNextTry() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try roomShare("share-6").save(to: root)
        let client = ShareRoomsClient(failure: UndispatchedCallError(
            ManagementCallError(message: "no dialable candidates")))
        let said = SaidLog()
        let inbox = importer(root: root, outbox: outbox(),
                             store: SentMessageStore(directory: Self.folder("share-records")),
                             client: client, sender: ScriptedSender([]), said: said)
        await inbox.drain()
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == ["share-6"], "a passing failure dropped the share")
        #expect(said.lines.isEmpty)

        client.failure = nil
        await inbox.drain()
        #expect(client.posts.map(\.sendId) == ["share-6", "share-6"], "the retry didn't keep the share's id")
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
    }

    @Test func aRefusedRoomShareIsDroppedAndSaid() async throws {
        let root = Self.folder("share-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        try roomShare("share-7").save(to: root)
        let client = ShareRoomsClient(failure: ManagementCallError(
            message: "rooms.post: invalid_request: not a member", code: "invalid_request"))
        let said = SaidLog()
        await importer(root: root, outbox: outbox(), store: SentMessageStore(directory: Self.folder("share-records")),
                       client: client, sender: ScriptedSender([]), said: said).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(said.lines.count == 1)
    }

    // MARK: The share sheet's list

    @Test func eachHalfOfTheListReplacesOnlyItselfAndAnEarlierRunsFileStandsUntilThen() throws {
        let root = Self.folder("share-targets")
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = ShareTargets.Agent(agentId: "a1", name: "CKIOS", computer: "k1", computerName: "home-mac",
                                       session: "s1", harness: nil)
        let room = ShareTargets.Room(roomId: "r1", title: "release-notes", computer: "k1", computerName: "home-mac")
        let first = ShareTargetsPublisher(root: root)
        first.publishAgents([agent], namesComputers: false)
        first.publishRooms([room])

        // A new run of the app publishes its rooms before its agents arrive.
        let next = ShareTargetsPublisher(root: root)
        next.publishRooms([])
        #expect(ShareTargets.load(from: root)?.agents == [agent], "a launch emptied the agents")
        #expect(ShareTargets.load(from: root)?.rooms == [])
        next.publishAgents([], namesComputers: true)
        #expect(ShareTargets.load(from: root) == ShareTargets(agents: [], rooms: [], namesComputers: true))
    }

    @Test func theRoomsListOffersOpenChannelsThePersonIsIn() async throws {
        let root = Self.folder("share-targets")
        let cacheFolder = Self.folder("share-rooms-cache")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: cacheFolder)
        }
        let me = RoomMember(identity: MemberIdentity(harness: "ck-app", sessionId: "me"))
        func row(_ id: String, mode: String, state: String, member: RoomMember?) -> RoomCacheStore.StoredList.Row {
            .init(row: RoomsListRow(room: RoomInfo(roomId: id, title: "#\(id)", state: state, mode: mode),
                                    member: member),
                  computer: "AB12")
        }
        let cache = RoomCacheStore(directory: cacheFolder)
        cache.saveList(.init(rows: [
            row("open", mode: "channel", state: "active", member: me),
            row("meeting", mode: "meeting", state: "active", member: me),
            row("outside", mode: "channel", state: "active", member: nil),
            row("closed", mode: "channel", state: "adjourned", member: me),
        ]))
        await cache.settle()

        _ = RoomsViewModel(
            clients: [RoomsFixtureClient()], computerNames: ["home-mac"], computerKeys: ["AB12"],
            cache: cache, shareTargets: ShareTargetsPublisher(root: root))
        #expect(ShareTargets.load(from: root)?.rooms == [
            ShareTargets.Room(roomId: "open", title: "#open", computer: "ab12", computerName: "home-mac"),
        ])
    }
}

@MainActor
final class SaidLog {
    var lines: [String] = []
}

/// Answers room posts, recording each, or fails them while `failure` is set.
final class ShareRoomsClient: ManagementClient, @unchecked Sendable {
    struct Post: Equatable {
        var roomId: String
        var text: String
        var sendId: String
    }

    private let lock = NSLock()
    private var recorded: [Post] = []
    private var currentFailure: (any Error)?

    init(failure: (any Error)? = nil) {
        currentFailure = failure
    }

    var posts: [Post] { lock.withLock { recorded } }

    var failure: (any Error)? {
        get { lock.withLock { currentFailure } }
        set { lock.withLock { currentFailure = newValue } }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.roomsPost.rawValue else {
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        }
        let failure = lock.withLock { () -> (any Error)? in
            recorded.append(Post(
                roomId: params["roomId"] as? String ?? "", text: params["text"] as? String ?? "",
                sendId: params["sendId"] as? String ?? ""))
            return currentFailure
        }
        if let failure { throw failure }
        return try JSONEncoder().encode(RoomWriteReceipt(roomId: params["roomId"] as? String ?? "",
            eventId: params["sendId"] as? String ?? "", state: .committed))
    }
}
