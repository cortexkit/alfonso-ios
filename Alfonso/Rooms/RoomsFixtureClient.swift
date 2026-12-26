import Foundation
import SubcChatAskSupport

/// Canned rooms.* replies for building and testing the Rooms surface before the
/// LAN-direct fed path exists. Scripted with one meeting room (a transcript mixing
/// posts, a signal beat, and an agenda/system beat) and one channel room. Posting
/// appends a beat to the room's log, so a send shows up on the next read — the same
/// append-then-poll loop the live daemon drives. Failures are scriptable so the
/// read-only degradation path can be exercised. An actor: mutation and reads
/// serialize without manual locking.
actor RoomsFixtureClient: ManagementClient {
    private struct FixtureRoom {
        var info: [String: Any]
        var members: [[String: Any]]
        var events: [[String: Any]]
        var headSeq: Int
        var unreadCount: Int
        var mentionCount: Int
        var lastActivityAt: Int64
    }

    private var rooms: [FixtureRoom]

    /// When set, mutation ops (rooms.post / rooms.signal) throw with this message;
    /// reads and the list keep working so the transcript still renders.
    private var mutateFailureMessage: String?
    /// When set, rooms.read throws with this message.
    private var readFailureMessage: String?

    /// - Parameter longRoom: also lists a channel of long posts, so the app's
    ///   demo mode shows how long posts lay out and scroll. Tests that count
    ///   the rooms leave it out.
    init(longRoom: Bool = false) {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let hour: Int64 = 3_600_000

        // Meeting room: listed first on purpose even though its last activity is the
        // OLDER of the two, so a client that wrongly re-sorts by activity would flip
        // the order and fail the ordering test.
        let meeting = FixtureRoom(
            info: [
                "roomId": "room_fixture_meeting",
                "title": "Release go/no-go",
                "state": "active",
                "mode": "meeting",
                "minQuorum": 2,
            ],
            members: [
                ["identity": ["harness": "mason", "sessionId": "agent-mason"], "displayName": "Mason", "role": "agent"],
                ["identity": ["harness": "athena", "sessionId": "agent-athena"], "displayName": "Athena", "role": "agent"],
            ],
            events: [
                // System/agenda beat: no author, lifecycle kind.
                [
                    "seq": 1,
                    "kind": "agenda_advance",
                    "body": ["note": "Agenda: ship the ingestion fix"],
                    "createdAt": now - 2 * hour,
                ],
                // Agent post.
                [
                    "seq": 2,
                    "kind": "post",
                    "author": ["kind": "member", "harness": "mason", "sessionId": "agent-mason"],
                    "body": ["text": "The fix is verified and the canary has been quiet for two hours."],
                    "createdAt": now - 90 * 60_000,
                ],
                // Signal beat.
                [
                    "seq": 3,
                    "kind": "signal",
                    "author": ["kind": "member", "harness": "athena", "sessionId": "agent-athena"],
                    "body": ["kind": "ACK_AGREE", "note": "audit looks clean"],
                    "createdAt": now - 60 * 60_000,
                ],
                // Second agent post.
                [
                    "seq": 4,
                    "kind": "post",
                    "author": ["kind": "member", "harness": "athena", "sessionId": "agent-athena"],
                    "body": ["text": "Agreed. Ready to ship when the human signs off."],
                    "createdAt": now - 30 * 60_000,
                ],
            ],
            headSeq: 4,
            unreadCount: 2,
            mentionCount: 1,
            lastActivityAt: now - 30 * 60_000)

        // Channel room: newer activity, listed second.
        let channel = FixtureRoom(
            info: [
                "roomId": "room_fixture_channel",
                "title": "standup",
                "state": "active",
                "mode": "channel",
            ],
            members: [
                ["identity": ["harness": "mason", "sessionId": "agent-mason"], "displayName": "Mason", "role": "agent"],
            ],
            events: [
                [
                    "seq": 1,
                    "kind": "post",
                    "author": ["kind": "member", "harness": "mason", "sessionId": "agent-mason"],
                    "body": ["text": "Morning. Picking up the rooms surface today."],
                    "createdAt": now - 10 * 60_000,
                ],
            ],
            headSeq: 1,
            unreadCount: 0,
            mentionCount: 0,
            lastActivityAt: now - 10 * 60_000)

        rooms = [meeting, channel]
        if longRoom { rooms.append(Self.longRoom(now: now)) }
    }

    /// A channel of 36 posts from two agents, a third of them long enough to
    /// fold behind "Show more". Posts this long are where a transcript built
    /// lazily estimates heights it hasn't measured, and opening such a room at
    /// its newest post is where that shows.
    private static func longRoom(now: Int64) -> FixtureRoom {
        let sentences = [
            "The phone now reads every paired computer at once and shows each answer as it arrives.",
            "A computer that never answers keeps the rows it served last, marked as the last update.",
            "The pairing dial uses only the code's address hints, so the phone has to reach one of them directly.",
            "Each read carries a sequence number, so an older reply can never overwrite a newer one.",
            "I checked the audit rows from twelve forty-four to one o'clock, and every call was answered within sixty milliseconds.",
            "The cache is keyed by the computer's static public key, never by its position in the list.",
            "Nothing here changes on the wire; both sides keep the frames they send today.",
            "The bar stands on the keyboard layout guide, and the transcript keeps the same space clear for it.",
        ]
        let lengths = [1, 3, 7, 2, 10, 4]
        let mason: [String: Any] = ["kind": "member", "harness": "mason", "sessionId": "agent-mason"]
        let athena: [String: Any] = ["kind": "member", "harness": "athena", "sessionId": "agent-athena"]
        var events: [[String: Any]] = []
        for seq in 1...36 {
            let count = lengths[seq % lengths.count]
            var paragraphs: [String] = []
            for index in 0..<count {
                let first = sentences[(seq + index) % sentences.count]
                let second = sentences[(seq * 3 + index) % sentences.count]
                paragraphs.append(index % 4 == 3 ? "- \(first)\n- \(second)" : "\(first) \(second)")
            }
            events.append([
                "seq": seq,
                "kind": "post",
                "author": seq % 3 == 0 ? athena : mason,
                "body": ["text": paragraphs.joined(separator: "\n\n")],
                "createdAt": now - Int64(37 - seq) * 4 * 60_000,
            ])
        }
        return FixtureRoom(
            info: [
                "roomId": "room_fixture_long",
                "title": "Design review",
                "state": "active",
                "mode": "channel",
            ],
            members: [
                ["identity": ["harness": "mason", "sessionId": "agent-mason"], "displayName": "Mason", "role": "agent"],
                ["identity": ["harness": "athena", "sessionId": "agent-athena"], "displayName": "Athena", "role": "agent"],
            ],
            events: events,
            headSeq: 36,
            unreadCount: 0,
            mentionCount: 0,
            lastActivityAt: now - 4 * 60_000)
    }

    // MARK: Failure scripting

    func setMutateFailure(_ message: String?) {
        mutateFailureMessage = message
    }

    func setReadFailure(_ message: String?) {
        readFailureMessage = message
    }

    // MARK: ManagementClient

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "rooms.list_for_user":
            let rows = rooms.map { room -> [String: Any] in
                [
                    "room": room.info,
                    "headSeq": room.headSeq,
                    "unreadCount": room.unreadCount,
                    "mentionCount": room.mentionCount,
                    "lastActivityAt": room.lastActivityAt,
                ]
            }
            return try Self.encode(JSONKeyNormalizer.camelize(["rooms": rows]))

        case "rooms.read_for_user":
            if let message = readFailureMessage {
                throw ManagementCallError(message: message)
            }
            guard let roomId = params["roomId"] as? String,
                  let room = rooms.first(where: { ($0.info["roomId"] as? String) == roomId })
            else {
                return try Self.encode(["events": [], "servedSeq": 0])
            }
            let sinceSeq = Self.intValue(params["sinceSeq"]) ?? 0
            let window = room.events.filter { (Self.intValue($0["seq"]) ?? 0) > sinceSeq }
            let snapshot: [String: Any] = [
                "room": room.info,
                "members": room.members,
                "headSeq": room.headSeq,
            ]
            return try Self.encode(JSONKeyNormalizer.camelize([
                "snapshot": snapshot,
                "events": window,
                "servedSeq": room.headSeq,
            ]))

        case "rooms.post":
            if let message = mutateFailureMessage {
                throw ManagementCallError(message: message)
            }
            guard let roomId = params["roomId"] as? String,
                  let text = params["text"] as? String,
                  let index = rooms.firstIndex(where: { ($0.info["roomId"] as? String) == roomId })
            else {
                throw ManagementCallError(message: "rooms.post: unknown room")
            }
            let event = Self.postEvent(seq: rooms[index].headSeq + 1, text: text)
            return try append(event, to: index, roomId: roomId)

        case "rooms.signal":
            if let message = mutateFailureMessage {
                throw ManagementCallError(message: message)
            }
            guard let roomId = params["roomId"] as? String,
                  let kind = params["kind"] as? String,
                  let index = rooms.firstIndex(where: { ($0.info["roomId"] as? String) == roomId })
            else {
                throw ManagementCallError(message: "rooms.signal: unknown room")
            }
            let event = Self.signalEvent(seq: rooms[index].headSeq + 1, kind: kind)
            return try append(event, to: index, roomId: roomId)

        case "rooms.ack":
            return try Self.encode(["ok": true])

        case "rooms.mark_read":
            guard let roomId = params["roomId"] as? String,
                  let index = rooms.firstIndex(where: { ($0.info["roomId"] as? String) == roomId })
            else {
                throw ManagementCallError(message: "rooms.mark_read: unknown room")
            }
            let through = Self.intValue(params["throughSeq"]) ?? 0
            rooms[index].unreadCount = 0
            rooms[index].mentionCount = 0
            return try Self.encode(JSONKeyNormalizer.camelize([
                "roomId": roomId,
                "readSeq": through,
                "lastSeq": rooms[index].headSeq,
                "moved": true,
                "unreadCount": 0,
                "mentionCount": 0,
            ]))

        default:
            throw ManagementCallError(message: "\(method): not supported by rooms fixtures")
        }
    }

    // MARK: Event construction

    /// Coerces a JSON number carried as `any Sendable` (Int or UInt64, depending on
    /// who built it) to an Int, since sequence numbers cross the seam as either.
    private static func intValue(_ any: Any?) -> Int? {
        if let value = any as? Int { return value }
        if let value = any as? UInt64 { return Int(value) }
        return (any as? NSNumber)?.intValue
    }

    /// A post authored by the human seat the app posts under.
    private static func postEvent(seq: Int, text: String) -> [String: Any] {
        [
            "seq": seq,
            "kind": "post",
            "author": ["kind": "member", "harness": RoomsViewModel.operatorHarness, "sessionId": "operator"],
            "body": ["text": text],
            "createdAt": Int64(Date().timeIntervalSince1970 * 1_000),
        ]
    }

    private static func signalEvent(seq: Int, kind: String) -> [String: Any] {
        [
            "seq": seq,
            "kind": "signal",
            "author": ["kind": "member", "harness": RoomsViewModel.operatorHarness, "sessionId": "operator"],
            "body": ["kind": kind],
            "createdAt": Int64(Date().timeIntervalSince1970 * 1_000),
        ]
    }

    private func append(_ event: [String: Any], to index: Int, roomId: String) throws -> Data {
        rooms[index].headSeq += 1
        let eventId = "\(roomId)-\(rooms[index].headSeq)"
        var event = event
        event["eventId"] = eventId
        rooms[index].events.append(event)
        rooms[index].lastActivityAt = Int64(Date().timeIntervalSince1970 * 1_000)
        return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomId, eventId: eventId, state: .committed))
    }

    /// The harness the fixture's human posts/signals under; matches the view model so
    /// `isSelf` recognizes the user's own beats.

    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }
}
