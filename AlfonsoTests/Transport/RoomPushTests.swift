import Foundation
import Testing
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room post that names the reader, from tap to transcript.
///
/// The extension carries the room and the post through the same version 2
/// gate as asks and cards; the tap opens the room on the computer whose key
/// verified the push, scrolled to the post. For an older post the phone
/// doesn't hold yet, the room pages back until the post is found, or lands at
/// the oldest held post when the start is reached without it. A post newer
/// than any held waits for the next poll.
@MainActor
struct RoomPushTests {
    // MARK: The tap

    @Test func aRoomTapClaimsItsRoomAndPost() {
        #expect(NotificationTapClaim(userInfo: [
            PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: 4,
        ]) == .room(RoomRoute(roomID: "rm_1", postSeq: 4)))
        #expect(NotificationTapClaim(userInfo: [
            PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: UInt64(5),
        ]) == .room(RoomRoute(roomID: "rm_1", postSeq: 5)))
        // An ask wins over a room, as it does over a card: the extension
        // carries only one record, so a notification naming two records is
        // invalid and the ask is claimed.
        #expect(NotificationTapClaim(userInfo: [
            PushPayloadKeys.askID: "ask_1",
            PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: 4,
        ]) == .ask("ask_1"))
    }

    @Test func aRoomTapNeedsBothTheRoomAndAPositivePost() {
        for userInfo: [AnyHashable: Any] in [
            [:],
            [PushPayloadKeys.roomID: "rm_1"],
            [PushPayloadKeys.postSeq: 4],
            [PushPayloadKeys.roomID: "", PushPayloadKeys.postSeq: 4],
            [PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: 0],
            [PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: -3],
            [PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: "4"],
            [PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: 4.5],
            [PushPayloadKeys.roomID: "rm_1", PushPayloadKeys.postSeq: true],
        ] {
            #expect(NotificationTapClaim(userInfo: userInfo) == .nothing, "\(userInfo)")
        }
    }

    @Test func aRoomRouteCarriesItsPost() {
        #expect(RoomRoute(roomID: "rm_1") == RoomRoute(roomID: "rm_1", postSeq: nil))
        #expect(RoomRoute(roomID: "rm_1", postSeq: 4) != RoomRoute(roomID: "rm_1"))
        #expect(RoomRoute(roomID: "rm_1", postSeq: 4) == RoomRoute(roomID: "rm_1", postSeq: 4))
    }

    // MARK: The computer

    /// The tap reads the room from the computer whose key verified the push,
    /// like an ask whose notification named its computer first.
    @Test func aRoomTapReadsFromTheComputerThatSentIt() async throws {
        let first = ManyPostsClient(count: 1, computerID: "computer-a")
        let second = ManyPostsClient(count: 1, computerID: "computer-b")
        let model = RoomsViewModel(clients: [first, second])
        await model.refreshRooms()
        // The tap names the second computer.
        model.notePushOrigin(roomID: "rm_many", computer: 1)
        #expect(model.computerID(ofRoom: "rm_many") == "computer-b")
        // An index outside the paired computers is ignored.
        model.notePushOrigin(roomID: "rm_many", computer: 9)
        #expect(model.computerID(ofRoom: "rm_many") == "computer-b")
    }

    // MARK: Not a live event or withdrawal

    @Test func aRoomMentionIsNeitherALiveEventNorAWithdrawal() throws {
        for name in ["room-mention", "room-mention-floor", "room-mention-unregistered"] {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(name).jcs")
            #expect(LiveEvent.fromSealedPlaintext(plaintext) == nil, "\(name)")
            #expect(PushPayloadReader.retraction(inPlaintext: plaintext) == nil, "\(name)")
            #expect(SilentPushRoute(plaintext: plaintext) == .notActionable, "\(name)")
        }
    }

    // MARK: Still version 2 only

    @Test func anUnsignedRoomPushIsRefusedWithoutReadingKeys() {
        #expect(AppPushOpening.open(
            Data([SealedPushPayload.baseModeVersion]),
            sealingKeys: { Issue.record("an unsigned push read the phone's keys"); return [] },
            senderComputers: { Issue.record("an unsigned push read sender keys"); return [] },
            marks: nil) == .refused(PushExtensionStage.unsignedRefused))
    }

    // MARK: Paging to the post

    /// Opening at the newest page, then paging back until the post is held.
    /// The view does this with `loadEarlier` when the tapped post isn't in
    /// the first page; the transcript then grows its window to draw it, like
    /// a tapped quote, or lands at the oldest held post when the start is
    /// reached without it.
    @Test func pagingBackReachesAnOlderPostOrStopsAtTheStart() async throws {
        let model = RoomsViewModel(client: ManyPostsClient(count: 200))
        await model.openRoom("rm_many")
        // The room opens at its newest page of 150 posts.
        #expect(model.events.first?.seq == 51 && model.events.last?.seq == 200)
        #expect(!model.events.contains { $0.seq == 4 })
        // The view pages back while the target is older than anything held.
        var pages = 0
        while !model.events.contains(where: { $0.seq == 4 }), !model.reachedStart, pages < 10 {
            await model.loadEarlier()
            pages += 1
        }
        #expect(model.events.contains { $0.seq == 4 }, "paging never reached post 4")
        // The window draws it like a tapped quote.
        let window = RoomRenderWindow().resolved(for: model.events)
        #expect(window.including(4, in: model.events).drawn(from: model.events).contains { $0.seq == 4 })
        // A post no log holds lands at the oldest held post.
        #expect(!model.events.contains { $0.seq == 9_999 })
        #expect(model.reachedStart, "the 200-post log should have paged to its start")
        let oldest = try #require(model.events.first?.seq)
        let grown = window.including(oldest, in: model.events)
        #expect(grown.drawn(from: model.events).contains { $0.seq == oldest })
    }
}

/// Serves one room of `count` posts, so paging back can be driven without a
/// device. Reads follow the same `sinceSeq`/`limit` contract as the live
/// computer: the window after `sinceSeq`, at most `limit` events.
private struct ManyPostsClient: ManagementClient {
    let count: Int
    let roomID = "rm_many"
    var computerID: String?

    init(count: Int, computerID: String? = nil) {
        self.count = count
        self.computerID = computerID
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsListForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["rooms": [[
                "room": ["roomId": roomID, "title": "Many", "state": "active", "mode": "channel"],
                "headSeq": count,
            ]]])
        case FedOperation.roomsReadForUser.rawValue:
            let since: Int = (params["sinceSeq"] as? Int) ?? Int((params["sinceSeq"] as? UInt64) ?? 0)
            let limit = (params["limit"] as? Int) ?? 500
            let seqs = Array(((since + 1)...count).prefix(limit))
            let events = seqs.map { seq -> [String: Any] in
                ["seq": seq, "kind": "post",
                 "author": ["kind": "member", "harness": "mason", "sessionId": "agent-mason"],
                 "body": ["text": "Post \(seq)"]]
            }
            // The served sequence is what this window served, not the head:
            // the room's second read for its newest page depends on it.
            let served = seqs.last ?? since
            return try JSONSerialization.data(withJSONObject: [
                "snapshot": ["room": ["roomId": roomID, "title": "Many", "state": "active", "mode": "channel"],
                             "headSeq": count],
                "events": events,
                "servedSeq": served,
            ])
        default:
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        }
    }
}
