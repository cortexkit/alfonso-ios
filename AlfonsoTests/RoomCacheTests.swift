import Foundation
import Testing
@testable import Alfonso

/// Rooms keep what they showed last on the phone: the rooms list, and the
/// newest page of each room the reader opened. A room opens on its stored
/// posts at once and then reads only what is new, unless the stored posts
/// can't be continued, when the room's newest page replaces them.
@MainActor
struct RoomCacheTests {
    @Test func aRoomOpensOnItsStoredPostsAndReadsOnlyWhatIsNew() async throws {
        let store = Self.store()
        store.saveRoom(Self.stored("rm", seqs: 41...60, computer: "computer 0"))
        await store.settle()
        let log = RoomLog(rooms: ["rm": 62])
        let model = RoomsViewModel(client: LogClient(log: log), cache: store)
        await model.refreshRooms()

        model.prepareRoom("rm")
        #expect(model.events.map(\.seq) == Array(41...60), "the room didn't show its stored posts before any read")
        #expect(model.transcriptState == .read)

        await model.openRoom("rm")
        #expect(await log.reads == [RoomLog.Read(roomId: "rm", since: 60, limit: 500)],
                "opening the room didn't continue from its newest stored post")
        #expect(model.events.map(\.seq) == Array(41...62))
        #expect(model.reachedStart == false)
    }

    /// Posts stored more than a page behind the room's head are replaced by
    /// its newest page, rather than read up to it event by event.
    @Test func storedPostsFarBehindTheListedHeadGiveWayToTheNewestPage() async throws {
        let store = Self.store()
        store.saveRoom(Self.stored("rm", seqs: 41...60, computer: "computer 0"))
        await store.settle()
        let log = RoomLog(rooms: ["rm": 500])
        let model = RoomsViewModel(client: LogClient(log: log), cache: store)
        await model.refreshRooms()

        await model.openRoom("rm")
        #expect(await log.reads == [RoomLog.Read(roomId: "rm", since: 350, limit: 500)])
        #expect(model.events.map(\.seq) == Array(351...500), "the stored posts stayed beside the newest page, with a gap between")
        #expect(model.reachedStart == false)
    }

    /// A room the list doesn't have yet is read one page past its stored
    /// posts. When the reply shows more beyond that page, the newest page
    /// replaces the posts.
    @Test func anUnlistedRoomWithMoreThanAPageNewOpensOnTheNewestPage() async throws {
        let store = Self.store()
        store.saveRoom(Self.stored("rm", seqs: 41...60, computer: "computer 0"))
        await store.settle()
        let log = RoomLog(rooms: ["rm": 400])
        let model = RoomsViewModel(client: LogClient(log: log), cache: store)

        await model.openRoom("rm")
        #expect(await log.reads == [
            RoomLog.Read(roomId: "rm", since: 60, limit: 150),
            RoomLog.Read(roomId: "rm", since: 250, limit: 500),
        ])
        #expect(model.events.map(\.seq) == Array(251...400))
    }

    /// Stored posts numbered beyond the room's head can't come from the log
    /// that serves the room now, so the room's own posts replace them,
    /// whether the head is known from the list or only from the read.
    @Test func storedPostsBeyondTheRoomsHeadAreReadAfresh() async throws {
        for listed in [true, false] {
            let store = Self.store()
            store.saveRoom(Self.stored("rm", seqs: 581...600, computer: "computer 0"))
            await store.settle()
            let log = RoomLog(rooms: ["rm": 40])
            let model = RoomsViewModel(client: LogClient(log: log), cache: store)
            if listed { await model.refreshRooms() }

            await model.openRoom("rm")
            #expect(model.events.map(\.seq) == Array(1...40),
                    "with the head \(listed ? "listed" : "read"), posts from another log stayed on screen")
            #expect(model.reachedStart)
        }
    }

    /// A room's posts are numbered in the log of the computer that serves
    /// it, so posts stored from another computer, or from one no longer
    /// paired, aren't shown.
    @Test func postsStoredFromAnotherComputerAreNotShown() async throws {
        let store = Self.store()
        store.saveRoom(Self.stored("rm", seqs: 1...5, computer: "B"))
        store.saveRoom(Self.stored("gone", seqs: 1...5, computer: "C"))
        await store.settle()
        let a = RoomLog(rooms: ["rm": 9, "gone": 9])
        let b = RoomLog(rooms: [:])
        let model = RoomsViewModel(
            clients: [LogClient(log: a), LogClient(log: b)], computerKeys: ["A", "B"], cache: store)
        await model.refreshRooms()

        model.prepareRoom("rm")
        #expect(model.events.isEmpty, "a room listed by computer A showed posts stored from computer B")
        #expect(model.transcriptState == .notRead)
        model.prepareRoom("gone")
        #expect(model.events.isEmpty, "a room showed posts from a computer that is no longer paired")
    }

    /// Each read stores the room's newest page, with the computer that
    /// served it and whether it begins at the room's first post.
    @Test func readsStoreTheNewestPageWithItsComputer() async throws {
        let store = Self.store()
        let log = RoomLog(rooms: ["rm": 100])
        let model = RoomsViewModel(
            clients: [LogClient(log: log)], computerKeys: ["A"], cache: store)
        await model.refreshRooms()
        await model.openRoom("rm")
        await store.settle()
        var stored = try #require(store.loadRoom("rm"))
        #expect(stored.events.map(\.seq) == Array(1...100) && stored.reachedStart && stored.computer == "A")

        await log.setHead("rm", 200)
        await model.refreshOpenRoom()
        await store.settle()
        stored = try #require(store.loadRoom("rm"))
        #expect(stored.events.map(\.seq) == Array(51...200), "more than a page was stored")
        #expect(stored.lastSeq == 200)
        #expect(!stored.reachedStart, "a page cut from a longer transcript was stored as the room's start")
    }

    /// The Rooms page opens on the list stored at the last launch, each room
    /// read through the computer that served it then. A room from a computer
    /// that is no longer paired is left out.
    @Test func theRoomsListOpensOnItsStoredRows() async throws {
        let store = Self.store()
        store.saveList(.init(rows: [
            .init(row: Self.row("rm_a", activity: 3), computer: "A"),
            .init(row: Self.row("rm_b", activity: 2), computer: "B"),
            .init(row: Self.row("rm_c", activity: 1), computer: "C"),
        ]))
        await store.settle()
        let a = RoomLog(rooms: [:])
        let b = RoomLog(rooms: ["rm_b": 3])
        let model = RoomsViewModel(
            clients: [LogClient(log: a), LogClient(log: b)], computerKeys: ["A", "B"], cache: store)

        #expect(model.rooms.map(\.id) == ["rm_a", "rm_b"])
        #expect(model.listRead, "a stored list was treated as never read")
        await model.openRoom("rm_b")
        #expect(await b.reads.map(\.roomId) == ["rm_b"], "the stored room wasn't read through the computer that served it")
        #expect(await a.reads.isEmpty)
    }

    @Test func eachListReadIsStoredWithItsComputers() async throws {
        let store = Self.store()
        let model = RoomsViewModel(
            clients: [LogClient(log: RoomLog(rooms: ["rm_a": 1])), LogClient(log: RoomLog(rooms: ["rm_b": 1]))],
            computerKeys: ["A", "B"], cache: store)
        await model.refreshRooms()
        await store.settle()

        let stored = try #require(store.loadList())
        #expect(Dictionary(uniqueKeysWithValues: stored.rows.map { ($0.row.id, $0.computer) })
                == ["rm_a": "A", "rm_b": "B"])
    }

    /// The screens may only call the list or a room empty once a read said
    /// so. Before the first read answers, and after a read fails, there is
    /// nothing to show either, and saying "empty" then is wrong.
    @Test func emptinessIsClaimedOnlyAfterAReadFoundNothing() async throws {
        let model = RoomsViewModel(client: LogClient(log: RoomLog(rooms: ["rm": 0])))
        #expect(!model.listRead)
        await model.refreshRooms()
        #expect(model.listRead)

        model.prepareRoom("rm")
        #expect(RoomTranscriptController.placeholder(hasPosts: false, state: model.transcriptState) == .reading)
        await model.openRoom("rm")
        #expect(RoomTranscriptController.placeholder(hasPosts: false, state: model.transcriptState) == .empty)

        let failing = RoomsViewModel(client: FailingClient())
        await failing.openRoom("rm")
        #expect(RoomTranscriptController.placeholder(hasPosts: false, state: failing.transcriptState) == .unreadable)
        #expect(RoomTranscriptController.placeholder(hasPosts: true, state: .failed) == .posts)
    }

    /// A room stored with `canPost` false opens without a message bar and
    /// says the reader can't post there, rather than offering the bar until
    /// its first read comes back and then taking it away.
    @Test func aRoomThatTookNoPostsOpensWithoutAMessageBar() async throws {
        let store = Self.store()
        var room = Self.stored("rm", seqs: 1...3, computer: "computer 0")
        room.canPost = false
        store.saveRoom(room)
        await store.settle()
        let model = RoomsViewModel(client: LogClient(log: RoomLog(rooms: ["rm": 3])), cache: store)

        model.prepareRoom("rm")
        #expect(model.postAvailability == .notInThisRoom, "the room offered a message bar before its first read answered")
    }

    /// A room stored with `canPost` true offers its message bar as soon as
    /// the catalog of the computer serving it has been checked, without
    /// waiting for the room's first read. A room stored without `canPost`
    /// waits for that read, as a room with nothing stored does.
    @Test func aStoredRoomOffersItsBarOnceItsComputerIsAsked() async throws {
        let store = Self.store()
        var posts = Self.stored("rm", seqs: 1...3, computer: "computer 0")
        posts.canPost = true
        store.saveRoom(posts)
        store.saveRoom(Self.stored("silent", seqs: 1...3, computer: "computer 0"))
        await store.settle()
        let model = RoomsViewModel(client: LogClient(log: RoomLog(rooms: [:])), cache: store)

        model.prepareRoom("rm")
        #expect(!RoomScreenController.composerState(of: model).mayPost,
                "the bar was offered before the catalog was asked")
        await model.refreshActionAvailability()
        #expect(RoomScreenController.composerState(of: model).mayPost)

        model.prepareRoom("silent")
        await model.refreshActionAvailability()
        #expect(!RoomScreenController.composerState(of: model).mayPost,
                "a room stored without an answer offered the bar before a read")
    }

    /// Computers that predate `canPost` send room reads without it. Such a
    /// read still lets the message bar appear once it comes back; whether
    /// the bar is offered then rests on the catalog's grant alone.
    @Test func aReadWithoutAPostingAnswerStillOffersTheBar() async throws {
        let model = RoomsViewModel(client: LogClient(log: RoomLog(rooms: ["rm": 3])))
        await model.openRoom("rm")
        #expect(RoomScreenController.composerState(of: model).mayPost,
                "a room whose read didn't say whether it takes posts never offered the bar")
    }

    /// Each computer grants this phone its own operations, so a room on
    /// another computer doesn't inherit the last room's catalog answer.
    @Test func aRoomOnAnotherComputerAsksItsOwnCatalog() async throws {
        let store = Self.store()
        var posts = Self.stored("rm_b", seqs: 1...3, computer: "B")
        posts.canPost = true
        store.saveRoom(posts)
        await store.settle()
        let a = LogClient(log: RoomLog(rooms: ["rm_a": 3]))
        let b = LogClient(log: RoomLog(rooms: ["rm_b": 3]), postsAllowed: false)
        let model = RoomsViewModel(clients: [a, b], computerKeys: ["A", "B"], cache: store)
        await model.refreshRooms()
        await model.openRoom("rm_a")
        #expect(RoomScreenController.composerState(of: model).mayPost, "setup: computer A takes posts")

        model.prepareRoom("rm_b")
        #expect(!RoomScreenController.composerState(of: model).mayPost,
                "a room on computer B offered the bar on computer A's catalog answer")
        await model.refreshActionAvailability()
        #expect(model.postAvailability == .notPermitted)
    }

    /// A room's screen puts the stored posts in place while its view loads,
    /// before the transcript is built, so its first frame shows them.
    @Test func aRoomScreenShowsStoredPostsFromItsFirstFrame() async throws {
        let store = Self.store()
        store.saveRoom(Self.stored("rm", seqs: 1...12, computer: "computer 0"))
        await store.settle()
        let model = RoomsViewModel(client: LogClient(log: RoomLog(rooms: ["rm": 12])), cache: store)
        let screen = RoomScreenController(model: model, roomId: "rm")

        screen.loadViewIfNeeded()
        #expect(model.activeRoomId == "rm")
        #expect(model.events.map(\.seq) == Array(1...12), "the screen was built before the room's stored posts were in place")
    }

    /// The page must not show an empty list before a read has settled.
    @Test func theRoomsPageCallsTheListEmptyOnlyAfterARead() throws {
        func gatesEmptyState(_ body: Substring) -> Bool {
            guard let empty = body.range(of: "setEmpty(true)") else { return false }
            return body[..<empty.lowerBound].contains("model.listRead")
        }
        // Controls: the matcher flags the old shape and passes the new one.
        #expect(!gatesEmptyState("if model.rooms.isEmpty { setEmpty(true) }"))
        #expect(gatesEmptyState("if !model.rooms.isEmpty { setEmpty(false) } else if model.listRead { setEmpty(true) }"))

        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Rooms/RoomsListView.swift"),
            encoding: .utf8)
        let start = try #require(source.range(of: "func render() {"))
        let end = try #require(source.range(of: "private static func isEnded", range: start.upperBound..<source.endIndex))
        #expect(gatesEmptyState(source[start.upperBound..<end.lowerBound]),
                "the Rooms page can say there are no rooms before the list was read")
    }

    /// A few new posts glide into view; anything that would scroll the
    /// reader through many posts jumps instead.
    @Test func onlyAFewNewPostsGlideIntoView() {
        let events = (1...20).map { RoomEvent(seq: UInt64($0), kind: "post") }
        #expect(!RoomTranscriptController.glidesToNewest(previousNewest: 0, events: events), "a room's first posts glided in")
        #expect(RoomTranscriptController.glidesToNewest(previousNewest: 17, events: events))
        #expect(!RoomTranscriptController.glidesToNewest(previousNewest: 16, events: events), "four new posts glided in")
        #expect(!RoomTranscriptController.glidesToNewest(previousNewest: 99, events: events),
                "posts replaced by a newer page glided in")
    }

    @Test func pruningKeepsTheListAndRoomsInUse() async throws {
        let store = Self.store()
        store.saveList(.init(rows: []))
        store.saveRoom(Self.stored("old", seqs: 1...2, computer: "A"))
        store.saveRoom(Self.stored("new", seqs: 1...2, computer: "A"))
        await store.settle()
        let past = Date().addingTimeInterval(-RoomCacheStore.retention - 60)
        for name in try FileManager.default.contentsOfDirectory(atPath: store.directory.path) {
            try FileManager.default.setAttributes(
                [.modificationDate: past], ofItemAtPath: store.directory.appendingPathComponent(name).path)
        }
        // Storing the same posts again marks the room in use without
        // rewriting it.
        store.saveRoom(Self.stored("new", seqs: 1...2, computer: "A"))
        store.pruneStale()
        await store.settle()

        #expect(store.loadRoom("old") == nil)
        #expect(store.loadRoom("new") != nil, "a room stored again just now was pruned")
        #expect(store.loadList() != nil, "pruning removed the rooms list")
    }

    // MARK: Fixtures

    private static func store() -> RoomCacheStore {
        RoomCacheStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("room-cache-\(UUID().uuidString)", isDirectory: true))
    }

    private static func stored(_ roomId: String, seqs: ClosedRange<Int>, computer: String) -> RoomCacheStore.StoredRoom {
        .init(roomId: roomId, computer: computer, snapshot: nil,
              events: seqs.map { RoomEvent(seq: UInt64($0), kind: "post") },
              lastSeq: UInt64(seqs.upperBound), reachedStart: seqs.lowerBound == 1)
    }

    private static func row(_ roomId: String, activity: Double) -> RoomsListRow {
        RoomsListRow(room: RoomInfo(roomId: roomId, state: "active"), headSeq: 1, lastActivityAt: activity)
    }
}

/// Rooms on one computer, each a log of posts numbered from 1 to its head.
/// Records every read.
private actor RoomLog {
    struct Read: Equatable, Sendable {
        var roomId: String
        var since: UInt64
        var limit: Int
    }

    private var heads: [String: UInt64]
    private(set) var reads: [Read] = []

    init(rooms: [String: UInt64]) {
        heads = rooms
    }

    func setHead(_ roomId: String, _ head: UInt64) {
        heads[roomId] = head
    }

    func list() throws -> Data {
        let rows: [[String: Any]] = heads.keys.sorted().map { id in
            ["room": ["roomId": id, "state": "active", "mode": "channel"], "headSeq": heads[id] ?? 0]
        }
        return try JSONSerialization.data(withJSONObject: ["rooms": rows])
    }

    /// Answers a room read as `rooms.read_for_user` does: the events after
    /// `since`, at most `limit` of them, with the room's head.
    func read(roomId: String, since: UInt64, limit: Int) throws -> Data {
        reads.append(Read(roomId: roomId, since: since, limit: limit))
        let head = heads[roomId] ?? 0
        let last = min(head, since + UInt64(limit))
        let events: [[String: Any]] = since < last
            ? (since + 1...last).map { ["seq": $0, "kind": "post", "createdAt": 1, "body": ["text": "post \($0)"]] }
            : []
        return try JSONSerialization.data(withJSONObject: [
            "snapshot": ["room": ["roomId": roomId, "state": "active"], "headSeq": head],
            "events": events,
            "servedSeq": since <= head ? last : head,
        ] as [String: Any])
    }
}

private struct LogClient: ManagementClient {
    let log: RoomLog
    /// Whether this computer's catalog lets the phone post in rooms.
    var postsAllowed = true

    func isOperationAvailable(_ method: String) async -> Bool {
        postsAllowed || method != FedOperation.roomsPost.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            return try await log.list()
        case FedOperation.roomsReadForUser.rawValue:
            let roomId = (params["roomId"] as? String) ?? ""
            let since = (params["sinceSeq"] as? UInt64) ?? UInt64((params["sinceSeq"] as? Int) ?? 0)
            let limit = (params["limit"] as? Int) ?? 500
            return try await log.read(roomId: roomId, since: since, limit: limit)
        case FedOperation.roomsAck.rawValue:
            return try JSONSerialization.data(withJSONObject: [:])
        default:
            throw ManagementCallError(message: "\(method): not scripted")
        }
    }
}

private struct FailingClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "disconnected")
    }
}
