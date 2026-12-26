import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The operator's room read state (prefrontal), copied byte for byte
/// from its repository at the tag `rooms-operator-read-v1.3` and pinned by
/// digest. The two list rows carry the counts the Rooms list shows: how many
/// posts are unread (`unreadCount`) and how many of them name the reader
/// (`mentionCount`), either with `@operator` or with the reader's room
/// display name. An `@all` post is unread but never a named mention, and the
/// reader's own posts never count. `mark-read.json` is the `rooms.mark_read`
/// exchange naming the room and the newest post shown (`throughSeq`); its
/// reply carries the room's resulting position and its current counts, so the
/// list updates without waiting for its next read. The older-sequence reply
/// succeeds without moving anything. The two push plaintexts are pinned here
/// so the copy stays exact, but the app builds no notifications from them:
/// push payloads are pinned from the push corpora instead. Testing against
/// the served bytes catches a mismatch between what the phone expects and
/// what the computer sends.
@MainActor
struct RoomsOperatorReadVectorTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/rooms-operator-read-v1")

    private static let digests = [
        "README.md": "225ed745e7d12166e20a2dccd19738e593d15b87a573e1eb453ba13c2128d2a3",
        "SHA256SUMS": "edad32069d8443b0c052100b10e23144e6ccb8607764c13bbfd8e7a9f125ad58",
        "mark-read-older-through-seq.json": "85a9de9e6f66011004f81b0619a902e6508a29d7117b245539afacf80feb27c1",
        "mark-read.json": "0b6ab618bb20902bd21b74fdf17881859748666c347379676b115cae49057728",
        "room-floor-push-plaintext.json": "7986d383d540c44666476081eb6520de07123d2f4be6dd32ed89f14ae3fa49ca",
        "room-members-stored-name-rendered.json": "b6146072c01981388e0302e7bc25d408e6ed8b3014ea72782113dff0c5746ff1",
        "room-mention-push-plaintext.json": "b37a155e3c1ea4f867f7bfdd906c9f8f443e493abef56752f09f62ab55fa3c42",
        "rooms-list-after-mark-read.json": "73223bfc63355811b012afdcc4077b0c544f8cec291273b6eb132bfc0d92c5fb",
        "rooms-list-member-stored-name.json": "60f56009d8ac421907b2df13fd312b85eec6a3985d19b6055bc90a92647b53cd",
        "rooms-list-member-unread.json": "8d3cdae2326144444587bed5cdb40757babe8dc3b2d88ee3713c123e3e18d6a1",
        "rooms-list-stored-name-unread.json": "00a32e462c54fe7389a6d46d24bc742c7774087a82460b46c65d02180b859842",
        "rooms-list-unread.json": "4b287f393f531a5ce30e944d9746cc8b8cf543c34883cf4653be34bbb69917d7",
    ]

    private static func file(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    @Test func theRepliesMatchThePinnedDigests() throws {
        for (name, pinned) in Self.digests {
            let digest = SHA256.hash(data: try Self.file(name))
                .map { String(format: "%02x", $0) }.joined()
            #expect(digest == pinned, "\(name) changed")
        }
    }

    /// The files match the manifest the producer published, so a file added,
    /// removed or reworded without its manifest entry fails here by name.
    @Test func theFilesMatchTheirManifest() throws {
        let manifest = try #require(String(data: try Self.file("SHA256SUMS"), encoding: .utf8))
        #expect(
            SHA256.hash(data: Data(manifest.utf8)).map { String(format: "%02x", $0) }.joined()
                == Self.digests["SHA256SUMS"])
        var listed: [String: String] = [:]
        for row in manifest.split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(try #require(parts.last))] = String(parts[0])
        }
        #expect(Set(listed.keys) == Set(Self.digests.keys).subtracting(["README.md", "SHA256SUMS"]))
        for (name, digest) in listed {
            let actual = SHA256.hash(data: try Self.file(name))
                .map { String(format: "%02x", $0) }.joined()
            #expect(actual == digest, "\(name) changed")
        }
    }

    // MARK: List rows

    /// The observer row decodes through the list row, with the counts the
    /// Rooms list shows.
    @Test func theObserverRowCarriesUnreadAndMentionCounts() throws {
        let row = try JSONDecoder().decode(RoomsListRow.self, from: Self.file("rooms-list-unread.json"))
        #expect(row.room.roomId == "rm_read_vector_channel")
        #expect(row.room.title == "Release planning")
        #expect(row.headSeq == 8)
        #expect(row.unreadCount == 3)
        #expect(row.mentionCount == 1)
    }

    /// The member row of the same room decodes the same way, with the same
    /// counts.
    @Test func theMemberRowCarriesTheSameCounts() throws {
        let row = try JSONDecoder().decode(RoomsListRow.self, from: Self.file("rooms-list-member-unread.json"))
        #expect(row.room.roomId == "rm_read_vector_channel")
        #expect(row.unreadCount == 3)
        #expect(row.mentionCount == 1)
    }

    /// After the named post is read, the observer row keeps only the `@all`
    /// post unread, and no named mention.
    @Test func theRowAfterMarkReadKeepsOnlyTheAllPostUnread() throws {
        let row = try JSONDecoder().decode(RoomsListRow.self, from: Self.file("rooms-list-after-mark-read.json"))
        #expect(row.room.roomId == "rm_read_vector_channel")
        #expect(row.unreadCount == 1)
        #expect(row.mentionCount == 0)
    }

    // MARK: Marking read

    /// The request and reply shapes of `rooms.mark_read`, through the
    /// production call and reply types.
    private static func exchange(_ name: String) throws -> (params: [String: Any], reply: RoomsMarkReadResult) {
        let sample = try #require(
            try JSONSerialization.jsonObject(with: Self.file(name)) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.roomsMarkRead.rawValue)
        let params = try #require(request["params"] as? [String: Any])
        let replyData = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        let reply = try JSONDecoder().decode(RoomsMarkReadResult.self, from: replyData)
        return (params, reply)
    }

    /// Marking the named post read moves the position and reports the room's
    /// current counts, which the list shows at once.
    @Test func theMarkReadExchangeMovesThePositionAndReportsCounts() throws {
        let (params, reply) = try Self.exchange("mark-read.json")
        #expect(params["roomId"] as? String == "rm_read_vector_channel")
        #expect((params["throughSeq"] as? Int) == 6)
        #expect(reply.roomId == "rm_read_vector_channel")
        #expect(reply.moved == true)
        #expect(reply.readSeq == 6)
        #expect(reply.lastSeq == 8)
        #expect(reply.unreadCount == 1)
        #expect(reply.mentionCount == 0)
    }

    /// An older position succeeds without moving anything, and still reports
    /// the room's counts now.
    @Test func anOlderMarkReadIsANoOpThatStillReportsCounts() throws {
        let (params, reply) = try Self.exchange("mark-read-older-through-seq.json")
        #expect(params["roomId"] as? String == "rm_read_vector_channel")
        #expect((params["throughSeq"] as? Int) == 5)
        #expect(reply.moved == false)
        #expect(reply.readSeq == 6)
        #expect(reply.lastSeq == 8)
        #expect(reply.unreadCount == 1)
        #expect(reply.mentionCount == 0)
    }

    /// The phone's mark-read call sends exactly the fields the sample's
    /// request carries: the room and the newest post shown.
    @Test func thePhoneMarksReadWithTheRoomAndTheNewestPostShown() async throws {
        let reply = try JSONSerialization.data(
            withJSONObject: try #require(
                (try JSONSerialization.jsonObject(with: Self.file("mark-read.json")) as? [String: Any])?["reply"]))
        let client = MarkReadClient(markReadReply: reply)
        let model = RoomsViewModel(client: client)
        model.prepareRoom("rm_read_vector_channel")
        model.didShowNewestPost(roomId: "rm_read_vector_channel", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 1 })
        let sent = await client.requests.first
        #expect(sent?.roomId == "rm_read_vector_channel")
        #expect(sent?.throughSeq == 6)
        let recorded = try Self.exchange("mark-read.json").params
        #expect(sent?.keys == Set(recorded.keys))
    }

    // MARK: Push plaintexts

    /// The pinned mention and floor payloads parse with the keys the sample
    /// describes, without decoding through a notification type the app does
    /// not build from them.
    @Test func thePushPlaintextsCarryTheirDocumentedKeys() throws {
        for name in ["room-mention-push-plaintext.json", "room-floor-push-plaintext.json"] {
            let object = try #require(
                try JSONSerialization.jsonObject(with: Self.file(name)) as? [String: Any])
            #expect(object["kind"] as? String == "room_mention")
            #expect(object["roomId"] != nil)
            #expect(object["postSeq"] != nil)
        }
        let mention = try #require(
            try JSONSerialization.jsonObject(with: Self.file("room-mention-push-plaintext.json")) as? [String: Any])
        #expect(mention["reason"] == nil)
        let floor = try #require(
            try JSONSerialization.jsonObject(with: Self.file("room-floor-push-plaintext.json")) as? [String: Any])
        #expect(floor["reason"] as? String == "floor")
    }
}

/// How the room reports its newest post as read: once per newer post shown,
/// never while the app is in the background, and never when the computer
/// does not offer the operation. A failure waits for the next on-screen
/// event rather than looping.
@MainActor
struct RoomMarkReadTests {
    private func reply(unread: Int = 1, mention: Int = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "roomId": "rm_mark_read", "readSeq": 6, "lastSeq": 8,
            "moved": true, "unreadCount": unread, "mentionCount": mention,
        ])
    }

    private func model(
        client: MarkReadClient, rows: [RoomsListRow]? = nil
    ) async -> RoomsViewModel {
        let model: RoomsViewModel
        if let rows {
            await client.setList(rows)
            model = RoomsViewModel(client: client)
            await model.refreshRooms()
        } else {
            model = RoomsViewModel(client: client)
        }
        model.prepareRoom("rm_mark_read")
        return model
    }

    private func row(unread: Int, mention: Int) -> RoomsListRow {
        RoomsListRow(
            room: RoomInfo(roomId: "rm_mark_read", title: "Release planning", state: "active", mode: "channel"),
            headSeq: 8, unreadCount: unread, mentionCount: mention)
    }

    /// The first showing of a newer post sends once; showing it again, or an
    /// older post, sends nothing more.
    @Test func markReadFiresOncePerNewerSequence() async throws {
        let client = MarkReadClient(markReadReply: try reply())
        let model = await model(client: client)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 1 })
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 5, isForeground: true)
        await WatchTestSupport.settle()
        #expect(await client.requests.count == 1, "the same or an older post sent again")
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 7, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 2 })
        #expect(await client.requests.last?.throughSeq == 7)
    }

    /// A post on screen is noted for its alerts, but not one shown while the
    /// app is in the background.
    @Test func aShownPostIsNotedForItsAlerts() async throws {
        let app = SeenInApp(pause: .zero) { _ in }
        let model = RoomsViewModel(clients: [MarkReadClient(markReadReply: try reply())], seenInApp: app)
        model.prepareRoom("rm_mark_read")
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: false)
        #expect(app.seen.posts.isEmpty)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(app.seen.posts == ["rm_mark_read": 6])
    }

    /// While the app is in the background, an on-screen post is not being
    /// read, so nothing is sent; showing it again in the foreground sends.
    @Test func markReadNeverFiresWhileBackgrounded() async throws {
        let client = MarkReadClient(markReadReply: try reply())
        let model = await model(client: client)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: false)
        await WatchTestSupport.settle()
        #expect(await client.requests.isEmpty, "a backgrounded room marked its posts read")
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 1 })
    }

    /// A computer that does not list the operation gets no call at all.
    @Test func markReadIsSkippedWhenTheComputerDoesNotOfferIt() async throws {
        let client = MarkReadClient(markReadReply: try reply())
        await client.setUnavailable([FedOperation.roomsMarkRead.rawValue])
        let model = await model(client: client)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        await WatchTestSupport.settle()
        #expect(await client.requests.isEmpty)
    }

    /// A failed send waits for the next on-screen event instead of looping,
    /// and that event tries the same position again.
    @Test func aFailedMarkReadRetriesOnTheNextOnScreenEvent() async throws {
        let client = MarkReadClient(markReadReply: try reply())
        await client.setFailures(1)
        let model = await model(client: client)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 1 })
        await WatchTestSupport.settle()
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 2 })
    }

    /// The reply's counts update the list at once, without waiting for the
    /// next list read.
    @Test func theMarkReadReplyUpdatesTheListCounts() async throws {
        let client = MarkReadClient(markReadReply: try reply(unread: 1, mention: 0))
        let model = await model(client: client, rows: [row(unread: 3, mention: 1)])
        #expect(model.rooms.first?.unreadCount == 3)
        model.didShowNewestPost(roomId: "rm_mark_read", seq: 6, isForeground: true)
        #expect(await WatchTestSupport.eventually { model.rooms.first?.unreadCount == 1 })
        #expect(model.rooms.first?.mentionCount == 0)
    }
}

/// Records `rooms.mark_read` calls and answers them, with a scripted rooms
/// list behind them so the reply's counts have a list to update.
private actor MarkReadClient: ManagementClient {
    struct Request: Sendable {
        var roomId: String?
        var throughSeq: UInt64?
        var keys: Set<String>
    }

    private(set) var requests: [Request] = []
    private var list: [RoomsListRow] = []
    private let markReadReply: Data
    private var unavailable: Set<String> = []
    private var failures = 0

    init(markReadReply: Data) { self.markReadReply = markReadReply }

    func setList(_ rows: [RoomsListRow]) { list = rows }

    func setUnavailable(_ methods: Set<String>) { unavailable = methods }

    func setFailures(_ count: Int) { failures = count }

    func isOperationAvailable(_ method: String) async -> Bool {
        !unavailable.contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            return try JSONEncoder().encode(["rooms": list])
        case FedOperation.roomsReadForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
        case FedOperation.roomsMarkRead.rawValue:
            let roomId = params["roomId"] as? String
            let through = (params["throughSeq"] as? UInt64)
                ?? UInt64((params["throughSeq"] as? Int) ?? 0)
            requests.append(Request(roomId: roomId, throughSeq: through, keys: Set(params.keys)))
            if failures > 0 {
                failures -= 1
                throw ManagementCallError(message: "mark_read failed")
            }
            return markReadReply
        default:
            return try JSONSerialization.data(withJSONObject: ["rooms": []])
        }
    }
}
