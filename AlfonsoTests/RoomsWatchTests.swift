import Foundation
import Testing
@testable import Alfonso

/// One computer's prefrontal service for rooms: its rooms, each a log of posts
/// numbered from 1 to its head, and the two rooms watches. Each watch open
/// takes the next watch queued for its operation and is refused when none
/// is. Every read and every watch open is recorded.
private actor RoomsComputer: ManagementClient {
    nonisolated let computerID: String?
    struct WatchOpen: Equatable, Sendable {
        var method: String
        var params: [String: String]
    }

    private var heads: [String: UInt64]
    private var queued: [String: [ScriptedWatch]] = [:]
    private(set) var listReads = 0
    /// The `sinceSeq` value sent with each room read.
    private(set) var roomReads: [UInt64] = []
    private(set) var opens: [WatchOpen] = []
    private var holdsNextRead = false
    private var heldRead: CheckedContinuation<Void, Never>?
    private var holdsNextListRead = false
    private var heldListRead: CheckedContinuation<Void, Never>?

    init(rooms: [String: UInt64], computerID: String? = nil) {
        heads = rooms
        self.computerID = computerID
    }

    func holdNextListRead() { holdsNextListRead = true }
    func releaseListRead() {
        heldListRead?.resume()
        heldListRead = nil
    }

    func setHead(_ roomId: String, _ head: UInt64) { heads[roomId] = head }

    func queue(_ watch: ScriptedWatch, for operation: FedOperation) {
        queued[operation.rawValue, default: []].append(watch)
    }

    func opens(of operation: FedOperation) -> [WatchOpen] {
        opens.filter { $0.method == operation.rawValue }
    }

    /// Holds the next room read until `releaseRead()`. Its answer is the room
    /// as it stood when the read arrived.
    func holdNextRead() { holdsNextRead = true }
    var readIsHeld: Bool { heldRead != nil }
    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            listReads += 1
            if holdsNextListRead {
                holdsNextListRead = false
                await withCheckedContinuation { heldListRead = $0 }
            }
            let rows: [[String: Any]] = heads.keys.sorted().map { id in
                ["room": ["roomId": id, "state": "active", "mode": "channel"], "headSeq": heads[id] ?? 0]
            }
            return try JSONSerialization.data(withJSONObject: ["rooms": rows])
        case FedOperation.roomsReadForUser.rawValue:
            let roomId = params["roomId"] as? String ?? ""
            let since = (params["sinceSeq"] as? UInt64) ?? UInt64((params["sinceSeq"] as? Int) ?? 0)
            let limit = (params["limit"] as? Int) ?? 500
            roomReads.append(since)
            let head = heads[roomId] ?? 0
            if holdsNextRead {
                holdsNextRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            let last = min(head, since + UInt64(limit))
            let events: [[String: Any]] = since < last
                ? (since + 1...last).map { ["seq": $0, "kind": "post", "createdAt": 1, "body": ["text": "post \($0)"]] }
                : []
            return try JSONSerialization.data(withJSONObject: [
                "snapshot": ["room": ["roomId": roomId, "state": "active"], "headSeq": head],
                "events": events,
                "servedSeq": since <= head ? last : head,
            ] as [String: Any])
        case FedOperation.roomsAck.rawValue:
            return Data("{}".utf8)
        default:
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        opens.append(WatchOpen(method: method, params: params.mapValues { "\($0)" }))
        guard let next = queued[method]?.first else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        queued[method]?.removeFirst()
        return next
    }
}

private actor SeatComputer: ManagementClient {
    static let room = "rm_remote_seat_watch"
    let posts = ScriptedWatch()
    private let pending: Data
    private let seated: Data
    private let seatedSince: Data
    private var hasTakenOver = false
    private(set) var reads: [UInt64] = []
    private(set) var watchRequest: Data?

    init(labels: Bool = true, agentIDs: Bool = true, memberName: String = "Scout") throws {
        let operatorAddress = ["harness": "ck-operator", "sessionId": "operator"]
        let pendingAddress = ["harness": "ck-room-seat", "sessionId": "scout-id"]
        let seatedAddress = ["harness": "opencode", "sessionId": "ses_holder"]
        let operatorAuthor = operatorAddress.merging(["kind": "member"]) { _, kind in kind }
        var target = pendingAddress
        if agentIDs { target["agentId"] = "scout-id" }
        let scoutAuthor = target.merging(["kind": "member"]) { _, kind in kind }
        var invite: [String: Any] = ["seq": 2, "kind": "invite", "author": operatorAuthor,
                                    "body": ["role": "member", "target": target]]
        var enter: [String: Any] = ["seq": 3, "kind": "enter", "author": scoutAuthor,
                                   "body": ["implicitInviteAccept": true, "memberKey": ["agent_id": "scout-id"]]]
        if labels {
            invite["targetLabel"] = "Scout"
            enter["authorLabel"] = "Scout"
        }
        let events = [["seq": 1, "kind": "enter", "author": operatorAuthor], invite, enter]
        func reply(address: [String: String], since: Bool = false) throws -> Data {
            var scout: [String: Any] = ["identity": address, "displayName": memberName,
                                        "role": "member", "rsvp": "accepted"]
            if agentIDs { scout["agentId"] = "scout-id" }
            return try JSONSerialization.data(withJSONObject: [
                "snapshot": [
                    "room": ["roomId": Self.room, "state": "active", "mode": "channel"],
                    "headSeq": 3,
                    "members": [["identity": operatorAddress, "displayName": "User", "role": "human"], scout],
                    "enteredMembers": [operatorAddress, address],
                ],
                "events": since ? [] : events,
                "servedSeq": since ? 0 : 3,
            ] as [String: Any])
        }
        pending = try reply(address: pendingAddress)
        seated = try reply(address: seatedAddress)
        seatedSince = try reply(address: seatedAddress, since: true)
    }

    func takeOver() { hasTakenOver = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.roomsReadForUser.rawValue else { return Data("{}".utf8) }
        let since = params["sinceSeq"] as? UInt64 ?? 0
        reads.append(since)
        if !hasTakenOver { return pending }
        return since == 0 ? seated : seatedSince
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.roomsPostsWatch.rawValue else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        let body = try FedManagementClient.wireParams(params, harness: "ambient", sessionID: "unrelated",
                                                     callerDirectory: "/unrelated", method: method).jsonData()
        let fields = try JSONSerialization.jsonObject(with: body)
        watchRequest = try JSONSerialization.data(withJSONObject: ["method": method, "params": fields])
        return posts
    }
}

/// Set once a task under test has returned.
@MainActor private final class Finished {
    var value = false
}

/// The Rooms list's watch (`rooms.watch_for_user`) on every computer, and the
/// open room's posts watch (`rooms.posts_watch`) while its screen follows it.
/// A notice of either is a hint that starts one read.
@MainActor
@Suite(.serialized)
struct RoomsWatchTests {
    enum SeatRead: CaseIterable, Sendable {
        case full, since, postsResync
    }

    @Test(arguments: SeatRead.allCases)
    func takeoverKeepsInviteAndEnterWords(_ read: SeatRead) async throws {
        let computer = try SeatComputer()
        let model = RoomsViewModel(client: computer, creatures: AgentCreatureDirectory())
        await model.openRoom(SeatComputer.room)
        #expect(Self.seatLines(model) == Self.scoutLines)

        await computer.takeOver()
        switch read {
        case .full:
            model.closeRoom(SeatComputer.room)
            await model.openRoom(SeatComputer.room)
        case .since:
            await model.refreshOpenRoom()
        case .postsResync:
            let follow = Task { await model.followRoom(SeatComputer.room, interval: .seconds(60)) }
            defer { follow.cancel() }
            // The computer accepts a missing cursor but then starts at zero.
            // Check the whole request, not just that the watch opened.
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/rooms-operator-v1/invite/remote-seat-posts-watch.json")
            let example = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            let expected = try #require(example["request"] as? NSDictionary)
            try #require(await eventually { await computer.watchRequest != nil })
            let request = try #require(await computer.watchRequest)
            #expect(try JSONSerialization.jsonObject(with: request) as? NSDictionary == expected)
            let notice = try #require(example["notice"] as? [String: Any])
            computer.posts.send(WatchTestSupport.notice(notice))
            try #require(await eventually { model.snapshot?.members?.last?.identity.sessionId == "ses_holder" })
        }

        #expect(await computer.reads == [0, read == .full ? 0 : 3])
        #expect(model.snapshot?.members?.last?.identity == MemberIdentity(harness: "opencode", sessionId: "ses_holder"))
        #expect(model.events.map(\.seq) == [1, 2, 3])
        #expect(Self.seatLines(model) == Self.scoutLines)
    }

    @Test func eventLabelsWinOverTheMembersCurrentName() async throws {
        let computer = try SeatComputer(memberName: "Room name")
        let model = RoomsViewModel(client: computer, creatures: AgentCreatureDirectory())
        await model.openRoom(SeatComputer.room)
        #expect(Self.seatLines(model) == Self.scoutLines)
    }

    @Test func eventsWithoutLabelsFindTheMemberByAgentIDAfterTakeover() async throws {
        let computer = try SeatComputer(labels: false)
        let creatures = AgentCreatureDirectory()
        let model = RoomsViewModel(client: computer, creatures: creatures)
        await model.openRoom(SeatComputer.room)
        #expect(Self.seatLines(model) == Self.scoutLines)
        await computer.takeOver()
        creatures.update([.init(agentID: "another-id", name: "Another agent",
                                harness: "ck-room-seat", session: "scout-id", creature: nil)])
        await model.refreshOpenRoom()
        #expect(model.snapshot?.members?.last?.identity.sessionId == "ses_holder")
        #expect(Self.seatLines(model) == Self.scoutLines)
    }

    @Test func legacyEventsWithoutLabelsOrAgentIDsFindTheMemberByAddress() async throws {
        let computer = try SeatComputer(labels: false, agentIDs: false)
        let model = RoomsViewModel(client: computer, creatures: AgentCreatureDirectory())
        await model.openRoom(SeatComputer.room)
        #expect(Self.seatLines(model) == Self.scoutLines)
    }

    private static let scoutLines: [RoomRowInput.Content] = [
        .quiet(text: "You invited Scout", symbol: nil), .quiet(text: "Scout joined", symbol: nil),
    ]

    private static func seatLines(_ model: RoomsViewModel) -> [RoomRowInput.Content] {
        let source = RoomRowSource(model: model, roomID: SeatComputer.room, opensAsks: false)
        return source.rows(window: RoomRenderWindow().resolved(for: model.events), unfolded: [])
            .filter { $0.id == .system(2) || $0.id == .system(3) }.map(\.content)
    }

    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        await WatchTestSupport.eventually(condition)
    }

    private static func notice(_ file: String) throws -> ManagementWatchEvent {
        .notice(try CoreWatchVectors.data(file))
    }

    @Test func wakeRoomListReadsOnlyTheChatsComputerAndSharesTheRead() async {
        let other = RoomsComputer(rooms: ["other-room": 1], computerID: "other")
        let chat = RoomsComputer(rooms: ["chat-room": 1], computerID: "chat")
        let model = RoomsViewModel(clients: [other, chat])
        await chat.holdNextListRead()
        model.requestWakeRoomListIfNeeded(computerID: "chat")
        #expect(await eventually { await chat.listReads == 1 })
        #expect(await other.listReads == 0)

        model.requestWakeRoomListIfNeeded(computerID: "chat")
        let poll = Task { await model.pollTick(refreshList: true) }
        #expect(await eventually { await other.listReads == 1 })
        await chat.releaseListRead()
        await poll.value
        #expect(await eventually { model.rooms.contains { $0.id == "chat-room" } })

        model.requestWakeRoomListIfNeeded(computerID: "chat")
        await WatchTestSupport.settle()
        #expect(await chat.listReads == 1)
    }

    /// The list watch opens without a cursor, and each notice reads that
    /// computer's list at once.
    @Test func eachListNoticeReadsThatComputersRoomsAtOnce() async throws {
        let computer = RoomsComputer(rooms: ["rm": 3])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .roomsWatchForUser)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.refreshRooms()
        let task = Task { await model.runWatches() }
        #expect(await eventually { await computer.opens(of: .roomsWatchForUser).map(\.params) == [[:]] },
                "the list watch didn't open, or opened with a body")

        watch.send(try Self.notice("rooms.watch_for_user/resync.json"))
        #expect(await eventually { await computer.listReads == 2 }, "a resync didn't read the list")
        watch.send(try Self.notice("rooms.watch_for_user/changes.json"))
        #expect(await eventually { await computer.listReads == 3 }, "a change didn't read the list")
        task.cancel()
        await task.value
    }

    /// List notices on one computer start reads at least the gap apart, here
    /// one second: a notice a moment after a read waits for the gap, then one
    /// read covers it.
    @Test func listNoticesSoonerThanTheGapShareOneRead() async throws {
        let computer = RoomsComputer(rooms: ["rm": 3])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .roomsWatchForUser)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .seconds(1))
        await model.refreshRooms()
        let task = Task { await model.runWatches() }
        #expect(await eventually { await computer.opens(of: .roomsWatchForUser).count == 1 })
        watch.send(try Self.notice("rooms.watch_for_user/resync.json"))
        #expect(await eventually { await computer.listReads == 2 }, "the first notice didn't read at once")
        watch.send(try Self.notice("rooms.watch_for_user/changes.json"))
        watch.send(try Self.notice("rooms.watch_for_user/changes.json"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await computer.listReads == 2, "a notice a moment after a read wasn't paced")
        #expect(await eventually { await computer.listReads == 3 }, "the paced read never came")
        task.cancel()
        await task.value
    }

    /// The list's poll skips only a computer whose list watch is open, and a
    /// deliberate refresh still reads it.
    @Test func theListPollSkipsOnlyAComputerWhoseWatchIsOpen() async throws {
        let watched = RoomsComputer(rooms: ["a": 1])
        let unwatched = RoomsComputer(rooms: ["b": 1])
        let watch = ScriptedWatch()
        await watched.queue(watch, for: .roomsWatchForUser)
        let model = RoomsViewModel(clients: [watched, unwatched], listNoticeReadGap: .zero)
        await model.refreshRooms()
        let task = Task { await model.runWatches() }
        watch.send(try Self.notice("rooms.watch_for_user/resync.json"))
        #expect(await eventually { await watched.listReads == 2 })

        await model.pollTick(refreshList: true)
        await WatchTestSupport.settle()
        #expect(await watched.listReads == 2, "the poll read a computer whose list watch is open")
        #expect(await unwatched.listReads == 2, "the poll skipped a computer with no list watch")
        await model.refreshRooms()
        #expect(await watched.listReads == 3, "a deliberate refresh skipped the watched computer")
        task.cancel()
        await task.value
    }

    /// Once the room has been read, following it opens its posts watch on the
    /// room's computer, after the newest post held.
    @Test func followingARoomOpensItsPostsWatchAfterTheNewestPostHeld() async throws {
        let computer = RoomsComputer(rooms: ["rm": 7])
        await computer.queue(ScriptedWatch(), for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .seconds(60)) }
        #expect(await eventually {
            await computer.opens(of: .roomsPostsWatch).map(\.params) == [["roomId": "rm", "sinceSeq": "7"]]
        }, "the posts watch didn't open after the newest post held")
        task.cancel()
        await task.value
    }

    /// The posts watch resumes after the newest post held, so it waits for the
    /// room's first read: before it, that post can be far behind the room.
    @Test func thePostsWatchWaitsForTheRoomsFirstRead() async throws {
        let computer = RoomsComputer(rooms: ["rm": 9])
        await computer.queue(ScriptedWatch(), for: .roomsPostsWatch)
        await computer.holdNextRead()
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        model.prepareRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .milliseconds(20)) }
        #expect(await eventually { await computer.readIsHeld }, "following never read the room")
        await WatchTestSupport.settle()
        #expect(await computer.opens(of: .roomsPostsWatch).isEmpty, "the posts watch opened before the room was read")

        await computer.releaseRead()
        #expect(await eventually {
            await computer.opens(of: .roomsPostsWatch).map(\.params) == [["roomId": "rm", "sinceSeq": "9"]]
        }, "the posts watch didn't open after the read")
        task.cancel()
        await task.value
    }

    /// A posts watch the session ruled out tries again once the room's
    /// computer answers a read, since that read may come over a new session.
    @Test func aRoomReadReopensAPostsWatchTheSessionRuledOut() async throws {
        let computer = RoomsComputer(rooms: ["rm": 2])
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        // Nothing is queued, so every open is refused as `not_watch`, and the
        // room is read on a timer meanwhile.
        let task = Task { await model.followRoom("rm", interval: .milliseconds(20)) }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count >= 2 },
                "a room read didn't let the posts watch try again")
        task.cancel()
        await task.value
    }

    /// A list watch the session ruled out tries again once its computer
    /// answers a list read.
    @Test func aListReadReopensAListWatchTheSessionRuledOut() async throws {
        let computer = RoomsComputer(rooms: ["rm": 1])
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        let task = Task { await model.runWatches() }
        #expect(await eventually { await computer.opens(of: .roomsWatchForUser).count == 1 })
        await computer.queue(ScriptedWatch(), for: .roomsWatchForUser)
        await model.refreshRooms()
        #expect(await eventually { await computer.opens(of: .roomsWatchForUser).count == 2 },
                "a list read didn't let the list watch try again")
        task.cancel()
        await task.value
    }

    /// A posts notice reads the posts after the newest held, and the room
    /// shows the new post.
    @Test func aPostsNoticeReadsThePostsAfterTheNewestHeld() async throws {
        let computer = RoomsComputer(rooms: ["rm": 3])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .seconds(60)) }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count == 1 })

        await computer.setHead("rm", 4)
        watch.send(try Self.notice("rooms.posts_watch/changes.json"))
        #expect(await eventually { model.events.last?.seq == 4 }, "the new post never reached the room")
        #expect(await computer.roomReads.last == 3, "the read didn't start after the newest post held")
        task.cancel()
        await task.value
    }

    /// Two posts notices close together: the second arrives while the read
    /// the first started is still running. That read may have left before the
    /// second post, so another read must follow it.
    @Test func aPostsNoticeDuringAReadIsReadAfterIt() async throws {
        let computer = RoomsComputer(rooms: ["rm": 3])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .seconds(60)) }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count == 1 })

        await computer.holdNextRead()
        await computer.setHead("rm", 4)
        watch.send(try Self.notice("rooms.posts_watch/changes.json"))
        #expect(await eventually { await computer.readIsHeld })
        await computer.setHead("rm", 5)
        watch.send(try Self.notice("rooms.posts_watch/changes.json"))
        await WatchTestSupport.settle()
        await computer.releaseRead()
        #expect(await eventually { model.events.last?.seq == 5 }, "the post reported during a read was never read")
        task.cancel()
        await task.value
    }

    /// A followed room whose computer doesn't serve the posts watch is read
    /// every interval instead.
    @Test func aFollowedRoomWithoutAPostsWatchIsReadOnATimer() async throws {
        let computer = RoomsComputer(rooms: ["rm": 2])
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let readsBefore = await computer.roomReads.count
        let task = Task { await model.followRoom("rm", interval: .milliseconds(20)) }
        #expect(await eventually { await computer.roomReads.count >= readsBefore + 3 },
                "a room without a posts watch wasn't read on a timer")
        task.cancel()
        await task.value
    }

    /// While the posts watch is open, the followed room isn't read on a
    /// timer: the watch's notices start its reads.
    @Test func aFollowedRoomWithAnOpenPostsWatchIsntReadOnATimer() async throws {
        let computer = RoomsComputer(rooms: ["rm": 2])
        await computer.queue(ScriptedWatch(), for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .milliseconds(20)) }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count == 1 })
        // A tick that began before the watch opened may still read once.
        try? await Task.sleep(for: .milliseconds(60))
        let reads = await computer.roomReads.count
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await computer.roomReads.count == reads, "the room was read on a timer while its posts watch was open")
        task.cancel()
        await task.value
    }

    /// The poll loop leaves a room its screen follows to that screen, and
    /// reads the open room again once nothing follows it.
    @Test func thePollLeavesAFollowedRoomToItsScreen() async throws {
        let computer = RoomsComputer(rooms: ["rm": 2])
        await computer.queue(ScriptedWatch(), for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let task = Task { await model.followRoom("rm", interval: .seconds(60)) }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count == 1 })
        let reads = await computer.roomReads.count

        await model.pollTick(refreshList: false)
        #expect(await computer.roomReads.count == reads, "the poll read a room its screen follows")
        task.cancel()
        await task.value
        await model.pollTick(refreshList: false)
        #expect(await computer.roomReads.count == reads + 1, "the poll stopped reading the open room once nothing followed it")
    }

    /// Following ends once the room closes, and ending closes its posts watch.
    @Test func followingEndsWhenTheRoomCloses() async throws {
        let computer = RoomsComputer(rooms: ["rm": 2])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .roomsPostsWatch)
        let model = RoomsViewModel(clients: [computer], listNoticeReadGap: .zero)
        await model.openRoom("rm")
        let finished = Finished()
        let task = Task {
            await model.followRoom("rm", interval: .milliseconds(20))
            finished.value = true
        }
        #expect(await eventually { await computer.opens(of: .roomsPostsWatch).count == 1 })

        model.closeRoom("rm")
        #expect(await eventually { finished.value }, "following outlived its room")
        #expect(watch.cancelCalled || watch.readerStopped, "the posts watch outlived its room")
        task.cancel()
        await task.value
    }

    /// The Rooms page runs its list watches beside its poll, and a room's
    /// screen follows its room while the app is in the foreground. View
    /// lifetimes can't be driven here, so this reads the views' source.
    @Test func theRoomsScreensRunTheirWatches() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let list = try String(contentsOf: root.appendingPathComponent("Alfonso/Rooms/RoomsListView.swift"), encoding: .utf8)
        #expect(list.contains("async let watches: Void = model.runWatches()"), "the Rooms page doesn't run its list watches")
        let room = try String(contentsOf: root.appendingPathComponent("Alfonso/Rooms/RoomTranscriptController.swift"), encoding: .utf8)
        #expect(room.contains("setForeground(notification.name == UIScene.didActivateNotification)"),
                "scene changes don't control the room's watch")
        #expect(room.contains("let foreground = active && isVisible && followsRoom"),
                "a hidden room may follow posts")
        #expect(room.contains(/if foreground \{\s*followTask = Task \{ \[model, roomId\] in await model\.followRoom\(roomId\) \}/),
                "following the room isn't part of the foreground task")
        #expect(room.contains(/else \{\s*followTask\?\.cancel\(\)/), "the room's watch isn't cancelled in the background")
    }
}
