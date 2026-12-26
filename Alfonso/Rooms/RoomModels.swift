import Foundation

// Wire types for the rooms.* management surface on the executive module (meeting and
// channel rooms: transcripts of agent/human posts plus lightweight participation).
//
// Defined locally because SubcChatAskSupport ships no room types: these mirror
// the daemon's room replies as observed on the wire. If that dependency ever
// exposes equivalent models, switch to them and delete this file — shared types
// track the daemon's contract, while these track one reader's observation of it.
//
// Decode tolerance: only the fields the daemon always sends are non-optional;
// everything else is optional, and beat/room kinds stay plain strings kept
// verbatim, so a kind added on the server never breaks decoding.

/// A room's identity and lifecycle. `roomId` and `state` are the load-bearing
/// fields the list and detail screens cannot render without; the rest are optional.
struct RoomInfo: Codable {
    var roomId: String
    var title: String?
    /// Lifecycle state, verbatim from the server (active, convened, starting,
    /// adjourned, cancelled, …). Kept as a string so unknown states still decode.
    var state: String
    /// Room mode: "meeting" or "channel". Not in the published wire contract yet —
    /// local addition for the mode badge; promote upstream with the rest.
    var mode: String?
    var minQuorum: Int?
    var hubFault: RoomHubFault?
}

/// A member's identity. The server camelizes this one (`sessionId`), unlike event
/// authors which have been observed with snake_case `session_id`.
struct MemberIdentity: Codable, Equatable {
    var harness: String
    var sessionId: String
}

struct RoomMember: Codable {
    var identity: MemberIdentity
    var agentId: String?
    var displayName: String?
    var role: String?
    var rsvp: String?
    var ackCursor: UInt64?
}

struct StageInfo: Codable {
    var holder: MemberIdentity?
    var generation: UInt64?
}

/// The room's current state as served alongside a transcript read: membership and
/// the head sequence number. Board/stage detail is optional — the transcript
/// renders without it.
struct RoomSnapshot: Codable {
    var room: RoomInfo
    var callerMember: RoomMember?
    var enteredMembers: [MemberIdentity]?
    var members: [RoomMember]?
    var headSeq: UInt64?
    var stage: StageInfo?
}

/// Who caused a beat. Authors arrive with inconsistent casing on the wire
/// (`sessionId` vs `session_id`, a live-verified drift), so both spellings decode.
struct EventAuthor: Codable {
    /// The computer a Fonso was on when it wrote. Missing where the room's
    /// computer doesn't know it for sure, and for a person.
    struct Computer: Codable {
        /// Its machine ID (`ComputerMachineIDs`).
        var id: String
    }

    var kind: String
    var harness: String?
    var sessionId: String?
    var agentId: String?
    var computer: Computer?

    enum CodingKeys: String, CodingKey {
        case kind, harness, sessionId, agentId, computer
        case sessionIdSnake = "session_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        harness = try container.decodeIfPresent(String.self, forKey: .harness)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
            ?? container.decodeIfPresent(String.self, forKey: .sessionIdSnake)
        agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        // Only files that the post names need it, so it never costs the post.
        computer = try? container.decodeIfPresent(Computer.self, forKey: .computer)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(computer, forKey: .computer)
        try container.encodeIfPresent(harness, forKey: .harness)
        try container.encodeIfPresent(sessionId, forKey: .sessionId)
        try container.encodeIfPresent(agentId, forKey: .agentId)
    }
}

/// Union body across beat kinds: posts carry text/replyToSeq, signals carry
/// kind/note/beatSeq, invitations and floor grants carry a target, and
/// lifecycle beats carry reason. Optional fields cover every arm.
struct EventBody: Codable {
    var text: String?
    var replyToSeq: UInt64?
    var kind: String?
    var note: String?
    var reason: String?
    /// The room beat current when the signal was written, not its target.
    var beatSeq: UInt64?
    /// Who an invitation or a floor grant names.
    var target: RoomTargetIdentity?
    /// The name an invitation gives its invitee.
    var displayName: String?
    /// An invitee's answer, such as accepted or declined.
    var rsvp: String?
    /// The person's exact words, checked and frozen by the computer when posted.
    var verifiedWords: [RoomVerifiedWords]?
    var sendId: String?
}

extension EventBody {
    enum CodingKeys: String, CodingKey {
        case text, replyToSeq, kind, note, reason, beatSeq, target, displayName, rsvp, verifiedWords, sendId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        replyToSeq = try container.decodeIfPresent(UInt64.self, forKey: .replyToSeq)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        beatSeq = try container.decodeIfPresent(UInt64.self, forKey: .beatSeq)
        target = try container.decodeIfPresent(RoomTargetIdentity.self, forKey: .target)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        rsvp = try container.decodeIfPresent(String.self, forKey: .rsvp)
        sendId = try container.decodeIfPresent(String.self, forKey: .sendId)
        if var entries = try? container.nestedUnkeyedContainer(forKey: .verifiedWords) {
            verifiedWords = []
            while !entries.isAtEnd {
                // Taking the decoder advances past even a malformed entry, so
                // one bad citation cannot hide the post or its other quotes.
                let entry = try entries.superDecoder()
                if let words = try? RoomVerifiedWords(from: entry) {
                    verifiedWords?.append(words)
                }
            }
        }
    }
}

/// The member an invitation or a floor grant names. Its fields are optional,
/// unlike `MemberIdentity`, because a target the computer names some other
/// way must not stop the whole transcript from decoding.
struct RoomTargetIdentity: Codable, Equatable {
    var harness: String?
    var sessionId: String?
    var agentId: String?
}

/// One transcript beat. `seq` orders the beat in the room log and `kind` classifies
/// it; both are guaranteed by the wire contract. Author/body/timestamp are optional
/// (system beats have no author).
struct RoomEvent: Codable, Identifiable {
    var seq: UInt64
    /// Beat kind, verbatim (post, signal, enter, agenda_advance, cancelled, …).
    /// Unknown kinds stay intact and render as a generic beat — see `beat`.
    var kind: String
    var author: EventAuthor?
    var authorLabel: String?
    var targetLabel: String?
    var body: EventBody?
    /// Epoch milliseconds.
    var createdAt: Double?
    var eventId: String?
    /// The post a targeted signal answers, distinct from the signal's own sequence.
    var targetSeq: UInt64?

    var id: UInt64 { seq }
}

extension RoomEvent {
    /// How the transcript classifies this beat. Targeted signals may draw on their
    /// posts; other signals and lifecycle beats draw as captions. A kind the client
    /// has never seen falls into `.generic` (caption) rather than failing to decode,
    /// because the server grows new beat kinds without an app release.
    enum Beat: Equatable {
        case post
        case signal
        case generic
    }

    var beat: Beat {
        switch kind {
        case "post": return .post
        case "signal": return .signal
        default: return .generic
        }
    }

    var createdAtDate: Date? {
        createdAt.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }
}

/// One row of `rooms.list`. `unreadCount` is the posts the reader hasn't read;
/// `mentionCount` is how many of those posts name the reader, either with
/// `@operator` or with the reader's room display name. An `@all` post is
/// unread but never a named mention, and the reader's own posts never count.
/// `lastActivityAt` (epoch ms) is a local addition for the last-activity time —
/// not in the published wire contract yet, promote upstream with `RoomInfo.mode`.
struct RoomsListRow: Codable, Identifiable {
    var room: RoomInfo
    var member: RoomMember?
    var headSeq: UInt64?
    var unreadCount: Int?
    var mentionCount: Int?
    var pendingInvite: Bool?
    var lastActivityAt: Double?
    var hubFault: RoomHubFault?

    var id: String { room.roomId }

    var lastActivityDate: Date? {
        lastActivityAt.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }
}

/// Reply shape of `rooms.read`: the room snapshot plus the served window of beats.
/// `events` defaults to an empty list when the server omits it so a sparse reply
/// never fails the transcript screen.
struct RoomsReadResult: Codable {
    var snapshot: RoomSnapshot?
    var events: [RoomEvent]
    var servedSeq: UInt64?
    /// Whether the reader may post in this room, which also decides the Agree
    /// signal. The computer works it out for the reader on every read. Nil
    /// when the reply doesn't say.
    var canPost: Bool?
    /// Whether the reader may mark this room's posts read. Nil when the reply
    /// doesn't say.
    var canAck: Bool?
    var pending: [PendingRoomWrite]
    var hub: RoomHubAvailability?

    enum CodingKeys: String, CodingKey {
        case snapshot, events, servedSeq, canPost, canAck, pending, hub
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        snapshot = try container.decodeIfPresent(RoomSnapshot.self, forKey: .snapshot)
        events = try container.decodeIfPresent([RoomEvent].self, forKey: .events) ?? []
        servedSeq = try container.decodeIfPresent(UInt64.self, forKey: .servedSeq)
        canPost = try container.decodeIfPresent(Bool.self, forKey: .canPost)
        canAck = try container.decodeIfPresent(Bool.self, forKey: .canAck)
        pending = try container.decodeIfPresent([PendingRoomWrite].self, forKey: .pending) ?? []
        hub = try container.decodeIfPresent(RoomHubAvailability.self, forKey: .hub)
    }
}

/// A write returns its receipt; the room's contents come from a separate read.
struct RoomsMutationResult: Decodable {
    let receipt: RoomWriteReceipt
    var requestSendId: String? = nil

    init(from decoder: Decoder) throws {
        receipt = try RoomWriteReceipt(from: decoder)
    }
}

/// Reply shape of `rooms.mark_read`: the room's read position after the call
/// and its current unread and mention counts. `moved` is false when the
/// position sent was not newer than the one held, in which case the counts
/// still describe the room now.
struct RoomsMarkReadResult: Codable {
    var roomId: String
    var readSeq: UInt64?
    var lastSeq: UInt64?
    var moved: Bool?
    var unreadCount: Int?
    var mentionCount: Int?
}
