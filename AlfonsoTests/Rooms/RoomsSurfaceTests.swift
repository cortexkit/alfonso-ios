import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

// Coverage of the Rooms vertical against the fixture client: the same
// list → open → read → post → refresh path the live daemon drives. Assertions are
// non-vacuous — they fail if the seam stops decoding the rooms reply shapes, if
// unknown beat kinds break decoding, or if a failed mutation disturbs the transcript.

// @MainActor: the view model is main-actor-isolated, so assertions on its state run
// on the same actor.
@Suite @MainActor struct RoomsSurfaceTests {

    // MARK: List

    @Test func roomsListDecodesAndPreservesServerOrder() async throws {
        let client = RoomsFixtureClient()
        let rooms = try await client.roomsList()

        #expect(rooms.count == 2)

        // Server order is preserved, not re-sorted client-side. The meeting room has
        // the OLDER last-activity of the two but is listed first; a client that
        // sorted by activity would flip these and fail.
        let meeting = try #require(rooms.first)
        #expect(meeting.room.mode == "meeting")
        #expect(meeting.room.title == "Release go/no-go")
        #expect(meeting.unreadCount == 2)

        let channel = try #require(rooms.last)
        #expect(channel.room.mode == "channel")
        #expect(channel.room.title == "standup")

        // The fixture deliberately gives the channel the newer activity; if the order
        // above held, the meeting's activity must be the older timestamp.
        let meetingTime = try #require(meeting.lastActivityAt)
        let channelTime = try #require(channel.lastActivityAt)
        #expect(meetingTime < channelTime)
    }

    // MARK: Transcript decode tolerance

    @Test func transcriptDecodesMixedBeatKinds() async throws {
        let client = RoomsFixtureClient()
        let read = try await client.roomsRead(roomId: "room_fixture_meeting", sinceSeq: 0)

        // Posts, a signal beat, and an agenda/system beat all decode; nothing dropped.
        #expect(read.events.count == 4)
        let kinds = read.events.map(\.kind)
        #expect(kinds.contains("post"))
        #expect(kinds.contains("signal"))
        #expect(kinds.contains("agenda_advance"))

        // Beats stay ordered oldest→newest by sequence.
        let seqs = read.events.map(\.seq)
        #expect(seqs == seqs.sorted())

        // Classification drives rendering: the agenda beat is a generic caption, the
        // post a bubble, the signal a signal caption.
        let agenda = try #require(read.events.first { $0.kind == "agenda_advance" })
        #expect(agenda.beat == .generic)
        #expect(agenda.author == nil) // system beat has no author
        let post = try #require(read.events.first { $0.kind == "post" })
        #expect(post.beat == .post)
        let signal = try #require(read.events.first { $0.kind == "signal" })
        #expect(signal.beat == .signal)
        #expect(signal.body?.kind == "ACK_AGREE")
    }

    @Test func unknownBeatKindDecodesAsGenericBeat() async throws {
        // A fabricated beat kind the client has never seen. It must decode (not be
        // dropped or fail the whole transcript), stay verbatim, and classify as a
        // generic caption.
        let json = """
        {
          "events": [
            {"seq": 1, "kind": "post",
             "author": {"kind": "member", "harness": "mason", "sessionId": "agent-mason"},
             "body": {"text": "hello"}},
            {"seq": 2, "kind": "holodeck_malfunction",
             "body": {"note": "something the client does not know about yet"}}
          ],
          "servedSeq": 2
        }
        """
        let client = ScriptedRoomsClient(readReply: Data(json.utf8))
        let read = try await client.roomsRead(roomId: "any", sinceSeq: 0)

        // Both beats survived decoding — the unknown one was not dropped.
        #expect(read.events.count == 2)
        let unknown = try #require(read.events.first { $0.seq == 2 })
        #expect(unknown.kind == "holodeck_malfunction") // verbatim, not normalized away
        #expect(unknown.beat == .generic)

        // End-to-end through the view model: the unknown beat renders in the
        // transcript as a generic beat rather than blanking the screen.
        let model = RoomsViewModel(client: client)
        await model.openRoom("any")
        #expect(model.events.count == 2)
        #expect(model.events.contains { $0.kind == "holodeck_malfunction" && $0.beat == .generic })
    }

    // MARK: Posting

    @Test func postingAppendsAndNextRefreshShowsPost() async throws {
        // Client level: a post appends to the room log, so a from-scratch read (the
        // next poll) returns it.
        let client = RoomsFixtureClient()
        _ = try await client.roomsPost(
            roomId: "room_fixture_meeting", text: "from the client", sendId: "send-1")
        let read = try await client.roomsRead(roomId: "room_fixture_meeting", sinceSeq: 0)
        #expect(read.events.count == 5)
        #expect(read.events.contains { $0.body?.text == "from the client" })

        // View-model level: the receipt tracks the post until the next read
        // shows it in the transcript.
        let roomClient = HeldPostClient()
        let model = RoomsViewModel(client: roomClient, outbox: RoomSendingFixture([roomClient]).outbox)
        await model.openRoom("room_fixture_meeting")
        #expect(model.events.count == 4)

        model.composerText = "Human signing off — ship it."
        await model.post()
        #expect(model.composerText.isEmpty) // cleared on success
        #expect(model.events.count == 4)
        let pending = try #require(model.pendingPosts.first)
        #expect(pending.write.text == "Human signing off — ship it.")
        try #require(await WatchTestSupport.eventually { await roomClient.isWaiting })
        let event = try #require(await roomClient.postEvent)
        await roomClient.release()

        await model.refreshOpenRoom()
        #expect(model.events.count == 5)
        #expect(model.events.last?.eventId == event.id && model.events.last?.body?.sendId == pending.id)
        #expect(model.events.last?.body?.text == "Human signing off — ship it.")
        #expect(await WatchTestSupport.eventually { model.pendingPosts.isEmpty })
    }

    private actor HeldPostClient: ManagementClient {
        private let fixture = RoomsFixtureClient()
        private(set) var postEvent: (id: String, sendID: String)?
        private var reply: CheckedContinuation<Void, Never>?
        private var didRelease = false
        var isWaiting: Bool { reply != nil }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            let response = try await fixture.call(method: method, params: params)
            if method == FedOperation.roomsPost.rawValue, let sendID = params["sendId"] as? String {
                let receipt = try JSONDecoder().decode(RoomWriteReceipt.self, from: response)
                postEvent = (receipt.eventId, sendID)
                if !didRelease { await withCheckedContinuation { reply = $0 } }
            } else if method == FedOperation.roomsReadForUser.rawValue, let postEvent,
                      var read = try JSONSerialization.jsonObject(with: response) as? [String: Any],
                      var events = read["events"] as? [[String: Any]],
                      let index = events.firstIndex(where: { $0["eventId"] as? String == postEvent.id }),
                      var body = events[index]["body"] as? [String: Any] {
                body["sendId"] = postEvent.sendID
                events[index]["body"] = body
                read["events"] = events
                return try JSONSerialization.data(withJSONObject: read)
            }
            return response
        }

        func release() {
            didRelease = true
            reply?.resume()
            reply = nil
        }
    }

    @Test func roomDraftsStayInTheirRoomAndSurviveAnOlderSendReply() async {
        let client = HeldPostClient()
        let model = RoomsViewModel(client: client, outbox: RoomSendingFixture([client]).outbox)
        let a = "room_fixture_channel"
        let b = "room_fixture_meeting"
        await model.openRoom(a)
        model.composerText = "First post"
        model.composerUrgent = true

        await model.openRoom(b)
        #expect(model.composerText.isEmpty)
        #expect(!model.composerUrgent)
        model.composerText = "Meeting draft"
        model.composerUrgent = false

        await model.openRoom(a)
        #expect(model.composerText == "First post")
        #expect(model.composerUrgent)
        model.composerText = "First post"
        let sending = Task { await model.post() }
        let reachedSend = await WatchTestSupport.eventually { await client.isWaiting }
        #expect(reachedSend, "the first draft did not reach the held send")
        #expect(model.composerText.isEmpty)
        #expect(!model.composerUrgent)
        let rows = RoomRowSource(model: model, roomID: a, opensAsks: false)
            .rows(window: .init().resolved(for: model.events), unfolded: [])
        if let row = rows.last, case .post(let post) = row.content {
            #expect(post.body == "First post")
            #expect(post.mine)
            #expect(post.pending?.statusLine == "Sending…")
            #expect(PreparedRoomRow.height(for: row, width: 390) > 0)
        } else {
            Issue.record("The first post wasn't drawn while its request was still in flight")
        }
        model.composerText = "Next draft"
        model.composerUrgent = true
        await model.openRoom(b)
        await client.release()
        await sending.value
        #expect(model.composerText == "Meeting draft")
        #expect(!model.composerUrgent)

        await model.openRoom(a)
        #expect(model.composerText == "Next draft")
        #expect(model.composerUrgent)
    }

    @Test func aLostReplyKeepsTheTranscriptAndTheLocalPost() async throws {
        let client = RoomsFixtureClient()
        let sending = RoomSendingFixture([client])
        let model = RoomsViewModel(client: client, outbox: sending.outbox)
        await model.openRoom("room_fixture_meeting")

        let before = model.events.map(\.seq)
        #expect(before.count == 4)

        await client.setMutateFailure("rooms.post unavailable")
        model.composerText = "this send will fail"
        await model.post()

        // Read-only degradation: the transcript is untouched by the failed send.
        #expect(model.events.map(\.seq) == before)
        #expect(model.composerText.isEmpty)
        let post = try #require(model.pendingPosts.first)
        #expect(post.write.text == "this send will fail")
        #expect(post.local)
        #expect(await WatchTestSupport.eventually {
            if case .waiting? = sending.outbox.message(post.id)?.state { true } else { false }
        })
        #expect(model.pendingPosts.first?.trouble?.text.contains("rooms.post unavailable") != true)
    }

    /// Refuses posts and signals the way the computer does for a caller that
    /// isn't a member of the room, and serves everything else from the room
    /// fixture.
    private struct NotMemberClient: ManagementClient {
        let rooms = RoomsFixtureClient()

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == FedOperation.roomsPost.rawValue || method == FedOperation.roomsSignal.rawValue {
                throw ManagementCallError(
                    message: "\(method): unknown_member: ck-app:ckios-6F5C4AD8 is not a member of room_fixture_meeting",
                    code: "unknown_member")
            }
            return try await rooms.call(method: method, params: params)
        }
    }

    /// A refusal because the reader isn't a member of the room reads as a plain
    /// sentence, not the computer's text with the phone's internal identity
    /// and the room's id, and the post stays available to edit.
    @Test func aRefusalForMembershipSaysSoPlainly() async throws {
        let client = NotMemberClient()
        let model = RoomsViewModel(client: client, outbox: RoomSendingFixture([client]).outbox)
        await model.openRoom("room_fixture_meeting")

        model.composerText = "Can I post here?"
        await model.post()
        #expect(model.composerText.isEmpty)
        try #require(await WatchTestSupport.eventually { model.pendingPosts.first?.trouble?.isStopped == true })
        let refused = try #require(model.pendingPosts.first)
        #expect(refused.write.text == "Can I post here?")
        #expect(refused.trouble?.title == "Couldn’t be sent")
        #expect(refused.trouble?.text == "You’re no longer in this room.")
        #expect(refused.trouble?.buttons.map(\.command) == [.edit, .delete])

        await model.signal("ACK_AGREE")
        #expect(model.status.message == RoomActionAvailability.signalNotMemberText)
    }

    @Test func agreeSignalAppearsOnlyWhileRoomIsLive() async throws {
        let model = RoomsViewModel(client: RoomsFixtureClient())
        // No snapshot yet → no agree affordance.
        #expect(!model.showsAgreeSignal)

        await model.openRoom("room_fixture_meeting") // state: active
        #expect(model.showsAgreeSignal)
    }

    @Test func closingRoomStopsTranscriptReadsOnLaterPollTicks() async throws {
        actor WireCallRecorder {
            private var readCount = 0

            func call(method: String) throws -> Data {
                guard method == "rooms.read_for_user" else {
                    throw ManagementCallError(message: "\(method): not scripted")
                }
                readCount += 1
                return try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
            }

            func reset() { readCount = 0 }
            func reads() -> Int { readCount }
        }

        struct RecordingClient: ManagementClient {
            let recorder: WireCallRecorder

            func call(method: String, params: [String: any Sendable]) async throws -> Data {
                try await recorder.call(method: method)
            }
        }

        let recorder = WireCallRecorder()
        let model = RoomsViewModel(client: RecordingClient(recorder: recorder))
        await model.openRoom("room_fixture_meeting")
        await recorder.reset()

        model.closeRoom("room_fixture_meeting")
        await model.pollTick(refreshList: false)

        #expect(await recorder.reads() == 0,
                "a dismissed room must not reach the transcript read operation")
    }

    /// Switching rooms must not stop the room being switched TO.
    ///
    /// SwiftUI runs an arriving view's `task` before the departing view's
    /// `onDisappear`, so the close for the room being left arrives AFTER the
    /// open for the room being entered. A close that cleared whatever happened
    /// to be active would therefore cancel the transcript that had just started,
    /// leaving an open room frozen with no error anywhere — which is why the
    /// close is keyed to the room it belongs to.
    @Test func aDepartingRoomDoesNotStopTheRoomArrivingAfterIt() async throws {
        actor ReadRecorder {
            private(set) var rooms: [String] = []
            func record(_ params: [String: any Sendable]) {
                if let roomId = params["roomId"] as? String { rooms.append(roomId) }
            }
            func reset() { rooms = [] }
        }

        struct RecordingClient: ManagementClient {
            let recorder: ReadRecorder
            func call(method: String, params: [String: any Sendable]) async throws -> Data {
                guard method == "rooms.read_for_user" else {
                    throw ManagementCallError(message: "\(method): not scripted")
                }
                await recorder.record(params)
                return try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
            }
        }

        let recorder = ReadRecorder()
        let model = RoomsViewModel(client: RecordingClient(recorder: recorder))

        // The real order: the arriving room opens first, then the departing one
        // reports that it went away.
        await model.openRoom("room_leaving")
        await model.openRoom("room_arriving")
        model.closeRoom("room_leaving")
        await recorder.reset()

        await model.pollTick(refreshList: false)

        let read = await recorder.rooms
        #expect(read == ["room_arriving"], """
            after leaving one room and entering another, the poll must keep \
            reading the room now open; it read \(read)
            """)
    }
}

/// A minimal scripted seam: returns a fixed reply for `rooms.read_for_user` and throws for
/// anything else. Lets the tests fabricate wire shapes (like an unknown beat kind)
/// the fixture does not produce.
private struct ScriptedRoomsClient: ManagementClient {
    let readReply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "rooms.read_for_user" else {
            throw ManagementCallError(message: "\(method): not scripted")
        }
        return readReply
    }
}

/// Which operation the transcript read asks for.
///
/// A phone observes the fleet rather than joining it, so it is a member of no
/// room — and the member-scoped `rooms.read` refuses a non-member. Calling it
/// from here means every drill-down fails while the listing beside it succeeds,
/// which is invisible from the app: the call is allowed, routed, and answered,
/// and only the daemon's outcome says no.
struct RoomsReadOperationTests {

    /// A recording seam: answers only the operations it is told to serve, and
    /// remembers the order it was asked.
    private actor CallRecorder {
        private(set) var methods: [String] = []
        let serves: Set<String>
        let reply: Data

        init(serves: Set<String>, reply: Data) {
            self.serves = serves
            self.reply = reply
        }

        func record(_ method: String) throws -> Data {
            methods.append(method)
            guard serves.contains(method) else {
                throw ManagementCallError(message: "\(method): not served")
            }
            return reply
        }
    }

    private struct RecordingClient: ManagementClient {
        let recorder: CallRecorder

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await recorder.record(method)
        }
    }

    private static func emptyRead() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
    }

    /// The observer read is asked for first, so a daemon that serves it never
    /// sees the member-scoped call at all.
    @Test func theObserverReadIsPreferred() async throws {
        let recorder = CallRecorder(
            serves: ["rooms.read_for_user"], reply: try Self.emptyRead())
        let client = RecordingClient(recorder: recorder)

        _ = try await client.roomsRead(roomId: "rm_x", sinceSeq: 0)

        let methods = await recorder.methods
        #expect(methods == ["rooms.read_for_user"],
                "the observer read must be the only call when it is served")
    }

}

/// The read-cursor update must not be attempted when this device cannot perform
/// it, and must not advance its local cursor past a failure.
///
/// A device that observes rooms without joining them holds no read cursor, so
/// the operation is not exposed to it. Calling anyway failed on every room open
/// and nothing recorded it, because the outcome was discarded — the app could
/// not tell a permission it never had from a call that happened to fail.
@MainActor
struct RoomAckTests {

    private actor CallLog {
        private(set) var acks = 0
        private(set) var availabilityChecks = 0
        func noteAck() { acks += 1 }
        func noteCheck() { availabilityChecks += 1 }
    }

    private struct AckClient: ManagementClient {
        let log: CallLog
        let ackAvailable: Bool
        var ackFails = false

        func isOperationAvailable(_ method: String) async -> Bool {
            await log.noteCheck()
            return method == "rooms.ack" ? ackAvailable : true
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == "rooms.ack" {
                await log.noteAck()
                if ackFails { throw ManagementCallError(message: "rooms.ack: scripted failure") }
                return try JSONSerialization.data(withJSONObject: [:])
            }
            if method == "rooms.read_for_user" {
                return try JSONSerialization.data(withJSONObject: [
                    "events": [["seq": 7, "kind": "post", "createdAt": 1, "body": ["text": "hi"]]],
                    "servedSeq": 7,
                ])
            }
            throw ManagementCallError(message: "\(method): not scripted")
        }
    }

    /// An unavailable operation is not called at all.
    @Test func anUnavailableAckIsNeverAttempted() async throws {
        let log = CallLog()
        let model = RoomsViewModel(client: AckClient(log: log, ackAvailable: false))

        await model.openRoom("rm_1")
        await model.pollTick(refreshList: false)
        try? await Task.sleep(for: .milliseconds(150))

        #expect(await log.acks == 0, """
            the cursor update was attempted on a device the daemon does not offer \
            it to, which fails on every room open with nothing recording it
            """)
        #expect(await log.availabilityChecks > 0, "availability must actually be consulted")
    }

    /// When it IS available, it is called \u2014 so the guard cannot be satisfied by
    /// refusing everything.
    @Test func anAvailableAckIsAttempted() async throws {
        let log = CallLog()
        let model = RoomsViewModel(client: AckClient(log: log, ackAvailable: true))

        await model.openRoom("rm_1")
        await model.pollTick(refreshList: false)
        try? await Task.sleep(for: .milliseconds(150))

        #expect(await log.acks > 0)
    }
}

/// Posting must not skip what other members said just before.
///
/// The receipt may already name a later event, but the next read must still
/// start from the last event actually read, so it includes intervening posts.
@MainActor
struct RoomCursorAfterMutationTests {

    private actor ScriptedRoom {
        private(set) var readSinces: [UInt64] = []
        private(set) var acks: [UInt64] = []

        private static func beat(_ seq: Int, _ text: String) -> [String: Any] {
            ["seq": seq, "eventId": "event-\(seq)", "kind": "post", "createdAt": 1, "body": ["text": text],
             "author": ["kind": "member", "harness": "mason", "sessionId": "agent"]]
        }

        func call(method: String, params: [String: any Sendable]) throws -> Data {
            switch method {
            case "rooms.read_for_user":
                let since = (params["sinceSeq"] as? UInt64)
                    ?? UInt64((params["sinceSeq"] as? Int) ?? 0)
                readSinces.append(since)
                // Seq 41 and 42 were posted by agents after the first read; 43 is
                // this device's own post.
                let all = [Self.beat(40, "before"), Self.beat(41, "agent one"),
                           Self.beat(42, "agent two"), Self.beat(43, "mine")]
                let served = readSinces.count == 1 ? 40 : 43
                let window = all.filter {
                    let seq = $0["seq"] as! Int
                    return seq > Int(since) && seq <= served
                }
                return try JSONSerialization.data(withJSONObject: [
                    "events": window, "servedSeq": served,
                ])
            case "rooms.post":
                return try JSONEncoder().encode(RoomWriteReceipt(roomId: "rm_1", eventId: "event-43", state: .committed))
            case "rooms.ack":
                if let seq = params["ackSeq"] as? UInt64 { acks.append(seq) }
                else if let seq = params["ackSeq"] as? Int { acks.append(UInt64(seq)) }
                return try JSONSerialization.data(withJSONObject: [:])
            default:
                throw ManagementCallError(message: "\(method): not scripted")
            }
        }
    }

    private struct Client: ManagementClient {
        let room: ScriptedRoom
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await room.call(method: method, params: params)
        }
    }

    @Test func postingDoesNotSkipOtherMembersBeats() async throws {
        let room = ScriptedRoom()
        let client = Client(room: room)
        let sending = RoomSendingFixture([client])
        let model = RoomsViewModel(client: client, outbox: sending.outbox)
        await model.openRoom("rm_1")
        #expect(model.events.map(\.seq) == [40])

        model.composerText = "mine"
        await model.post()
        #expect(model.events.map(\.seq) == [40])
        let post = try #require(model.pendingPosts.first)
        try #require(await WatchTestSupport.eventually {
            if case .taken? = sending.outbox.message(post.id)?.state { true } else { false }
        })

        await model.refreshOpenRoom()
        let since = await room.readSinces
        #expect(since.last == 40, """
            the read after posting started from \(since.last.map(String.init) ?? "nothing"), \
            past beats other members posted before it
            """)
        #expect(model.events.map(\.seq) == [40, 41, 42, 43])
        #expect(model.events.last?.eventId == "event-43")
    }
}

/// An empty transcript and an unreadable one are different claims.
///
/// A failed read produces no events, exactly like a room with nothing in it. The
/// screen showed "The transcript is empty" in both cases, directly beneath a
/// banner reporting the failure — telling the reader two contradictory things at
/// once, with the confident one wrong.
@MainActor
struct RoomEmptyVersusUnreadableTests {

    #if DEBUG
    private final class MeasuringPlaceholder: UIContentUnavailableView {
        private(set) var intrinsicSizeReads = 0

        override var intrinsicContentSize: CGSize {
            intrinsicSizeReads += 1
            return super.intrinsicContentSize
        }
    }

    @Test func emptyPlaceholderFillsViewportWithoutIntrinsicConstraintSizing() async throws {
        let roomID = "rm_empty_layout"
        let model = RoomsViewModel(client: EmptyRoomClient())
        await model.openRoom(roomID)
        try #require(model.transcriptState == .read)

        let clearance = RoomComposerClearance()
        let transcript = RoomTranscriptController(model: model, roomId: roomID, clearance: clearance, followsRoom: false)
        transcript.makeUnavailableViewForTesting = { MeasuringPlaceholder(configuration: $0) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let navigation = UINavigationController(rootViewController: transcript)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = navigation
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let placeholder = try #require(transcript.view.subviews.compactMap { $0 as? MeasuringPlaceholder }.first)
        let viewport = transcript.collection
        try #require(!viewport.frame.isEmpty)
        let originalFrame = viewport.frame
        #expect(placeholder.frame == originalFrame)

        for hidden in [true, false] {
            navigation.setNavigationBarHidden(hidden, animated: false)
            window.layoutIfNeeded()
            #expect(placeholder.frame == viewport.frame)
            #expect((viewport.frame == originalFrame) == !hidden)
        }

        // The placeholder can lay out its own labels, but its intrinsic size
        // must not feed back into the layout of the viewport that contains it.
        #expect(placeholder.intrinsicSizeReads == 0)
    }
    #endif

    private struct FailingClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            throw ManagementCallError(message: "disconnected")
        }
    }

    private struct EmptyRoomClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try JSONSerialization.data(withJSONObject: ["events": [], "servedSeq": 0])
        }
    }

    /// A failed read carries a status message, which is what the view uses to
    /// tell the two states apart.
    @Test func aFailedReadReportsItRatherThanClaimingEmptiness() async {
        let model = RoomsViewModel(client: FailingClient())

        await model.openRoom("rm_1")

        #expect(model.events.isEmpty)
        #expect(model.status.message != nil, """
            a failed read left no status, so the view cannot distinguish it from \
            a genuinely empty room and will assert emptiness
            """)
    }

    /// A room that really is empty reports no failure, so the empty state is
    /// still reachable and the distinction is not one-sided.
    @Test func aGenuinelyEmptyRoomReportsNoFailure() async {
        let model = RoomsViewModel(client: EmptyRoomClient())

        await model.openRoom("rm_1")

        #expect(model.events.isEmpty)
        #expect(model.status.message == nil)
    }

    /// A transport failure's detail survives to the screen.
    ///
    /// Failure text carries per-candidate stages and refusal codes whose TAIL is
    /// usually the part that identifies the fault, so the renderer must not
    /// truncate or summarise it away.
    @Test func aTransportFailureKeepsItsDetail() {
        let detailed = shortError(ManagementCallError(
            message: "rooms.read_for_user: disconnected after 3 candidates"))

        #expect(detailed.contains("3 candidates"))
        #expect(detailed.contains("rooms.read_for_user"))
    }
}
