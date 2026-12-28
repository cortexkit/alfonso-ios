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
package struct RoomInfo: Codable {
    package var roomId: String
    package var title: String?
    /// Lifecycle state, verbatim from the server (active, convened, starting,
    /// adjourned, cancelled, …). Kept as a string so unknown states still decode.
    package var state: String
    /// Room mode: "meeting" or "channel". Not in the published wire contract yet —
    /// local addition for the mode badge; promote upstream with the rest.
    package var mode: String?
    package var minQuorum: Int?
    package var hubFault: RoomHubFault?

    package init(roomId: String, title: String? = nil, state: String, mode: String? = nil, minQuorum: Int? = nil, hubFault: RoomHubFault? = nil) {
        self.roomId = roomId
        self.title = title
        self.state = state
        self.mode = mode
        self.minQuorum = minQuorum
        self.hubFault = hubFault
    }
}

/// A member's identity. The server camelizes this one (`sessionId`), unlike event
/// authors which have been observed with snake_case `session_id`.
package struct MemberIdentity: Codable, Equatable {
    package var harness: String
    package var sessionId: String

    package init(harness: String, sessionId: String) {
        self.harness = harness
        self.sessionId = sessionId
    }
}

package struct RoomMember: Codable {
    package var identity: MemberIdentity
    package var agentId: String?
    package var displayName: String?
    package var role: String?
    package var rsvp: String?
    package var ackCursor: UInt64?

    package init(identity: MemberIdentity, agentId: String? = nil, displayName: String? = nil, role: String? = nil, rsvp: String? = nil, ackCursor: UInt64? = nil) {
        self.identity = identity
        self.agentId = agentId
        self.displayName = displayName
        self.role = role
        self.rsvp = rsvp
        self.ackCursor = ackCursor
    }
}

package struct StageInfo: Codable {
    package var holder: MemberIdentity?
    package var generation: UInt64?

    package init(holder: MemberIdentity? = nil, generation: UInt64? = nil) {
        self.holder = holder
        self.generation = generation
    }
}

/// The room's current state as served alongside a transcript read: membership and
/// the head sequence number. Board/stage detail is optional — the transcript
/// renders without it.
package struct RoomSnapshot: Codable {
    package var room: RoomInfo
    package var callerMember: RoomMember?
    package var enteredMembers: [MemberIdentity]?
    package var members: [RoomMember]?
    package var headSeq: UInt64?
    package var stage: StageInfo?

    package init(room: RoomInfo, callerMember: RoomMember? = nil, enteredMembers: [MemberIdentity]? = nil, members: [RoomMember]? = nil, headSeq: UInt64? = nil, stage: StageInfo? = nil) {
        self.room = room
        self.callerMember = callerMember
        self.enteredMembers = enteredMembers
        self.members = members
        self.headSeq = headSeq
        self.stage = stage
    }
}

/// Who caused a beat. Authors arrive with inconsistent casing on the wire
/// (`sessionId` vs `session_id`, a live-verified drift), so both spellings decode.
package struct EventAuthor: Codable {
    /// The computer a Fonso was on when it wrote. Missing where the room's
    /// computer doesn't know it for sure, and for a person.
    package struct Computer: Codable {
        /// Its machine ID (`ComputerMachineIDs`).
        package var id: String

        package init(id: String) {
            self.id = id
        }
    }

    package var kind: String
    package var harness: String?
    package var sessionId: String?
    package var agentId: String?
    package var computer: Computer?

    package enum CodingKeys: String, CodingKey {
        case kind, harness, sessionId, agentId, computer
        case sessionIdSnake = "session_id"
    }

    package init(kind: String, harness: String?, sessionId: String?) {
        self.kind = kind
        self.harness = harness
        self.sessionId = sessionId
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        harness = try container.decodeIfPresent(String.self, forKey: .harness)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
            ?? container.decodeIfPresent(String.self, forKey: .sessionIdSnake)
        agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        // Only files that the post names need it, so it never costs the post.
        computer = try? container.decodeIfPresent(Computer.self, forKey: .computer)
    }

    package func encode(to encoder: Encoder) throws {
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
package struct EventBody: Codable {
    package var text: String?
    package var replyToSeq: UInt64?
    package var kind: String?
    package var note: String?
    package var reason: String?
    /// The room beat current when the signal was written, not its target.
    package var beatSeq: UInt64?
    /// Who an invitation or a floor grant names.
    package var target: RoomTargetIdentity?
    /// The name an invitation gives its invitee.
    package var displayName: String?
    /// An invitee's answer, such as accepted or declined.
    package var rsvp: String?
    /// The person's exact words, checked and frozen by the computer when posted.
    package var verifiedWords: [RoomVerifiedWords]?
    package var sendId: String?

    package init(text: String? = nil, replyToSeq: UInt64? = nil, kind: String? = nil, note: String? = nil, reason: String? = nil, beatSeq: UInt64? = nil, target: RoomTargetIdentity? = nil, displayName: String? = nil, rsvp: String? = nil, verifiedWords: [RoomVerifiedWords]? = nil, sendId: String? = nil) {
        self.text = text
        self.replyToSeq = replyToSeq
        self.kind = kind
        self.note = note
        self.reason = reason
        self.beatSeq = beatSeq
        self.target = target
        self.displayName = displayName
        self.rsvp = rsvp
        self.verifiedWords = verifiedWords
        self.sendId = sendId
    }
}

extension EventBody {
    package enum CodingKeys: String, CodingKey {
        case text, replyToSeq, kind, note, reason, beatSeq, target, displayName, rsvp, verifiedWords, sendId
    }

    package init(from decoder: Decoder) throws {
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
package struct RoomTargetIdentity: Codable, Equatable {
    package var harness: String?
    package var sessionId: String?
    package var agentId: String?

    package init(harness: String? = nil, sessionId: String? = nil, agentId: String? = nil) {
        self.harness = harness
        self.sessionId = sessionId
        self.agentId = agentId
    }
}

/// One transcript beat. `seq` orders the beat in the room log and `kind` classifies
/// it; both are guaranteed by the wire contract. Author/body/timestamp are optional
/// (system beats have no author).
package struct RoomEvent: Codable, Identifiable {
    package var seq: UInt64
    /// Beat kind, verbatim (post, signal, enter, agenda_advance, cancelled, …).
    /// Unknown kinds stay intact and render as a generic beat — see `beat`.
    package var kind: String
    package var author: EventAuthor?
    package var authorLabel: String?
    package var targetLabel: String?
    package var body: EventBody?
    /// Epoch milliseconds.
    package var createdAt: Double?
    package var eventId: String?
    /// The post a targeted signal answers, distinct from the signal's own sequence.
    package var targetSeq: UInt64?

    package var id: UInt64 { seq }

    package init(seq: UInt64, kind: String, author: EventAuthor? = nil, authorLabel: String? = nil, targetLabel: String? = nil, body: EventBody? = nil, createdAt: Double? = nil, eventId: String? = nil, targetSeq: UInt64? = nil) {
        self.seq = seq
        self.kind = kind
        self.author = author
        self.authorLabel = authorLabel
        self.targetLabel = targetLabel
        self.body = body
        self.createdAt = createdAt
        self.eventId = eventId
        self.targetSeq = targetSeq
    }
}

extension RoomEvent {
    /// How the transcript classifies this beat. Targeted signals may draw on their
    /// posts; other signals and lifecycle beats draw as captions. A kind the client
    /// has never seen falls into `.generic` (caption) rather than failing to decode,
    /// because the server grows new beat kinds without an app release.
    package enum Beat: Equatable {
        case post
        case signal
        case generic
    }

    package var beat: Beat {
        switch kind {
        case "post": return .post
        case "signal": return .signal
        default: return .generic
        }
    }

    package var createdAtDate: Date? {
        createdAt.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }
}

/// One row of `rooms.list`. `unreadCount` is the posts the reader hasn't read;
/// `mentionCount` is how many of those posts name the reader, either with
/// `@operator` or with the reader's room display name. An `@all` post is
/// unread but never a named mention, and the reader's own posts never count.
/// `lastActivityAt` (epoch ms) is a local addition for the last-activity time —
/// not in the published wire contract yet, promote upstream with `RoomInfo.mode`.
package struct RoomsListRow: Codable, Identifiable {
    package var room: RoomInfo
    package var member: RoomMember?
    package var headSeq: UInt64?
    package var unreadCount: Int?
    package var mentionCount: Int?
    package var pendingInvite: Bool?
    package var lastActivityAt: Double?
    package var hubFault: RoomHubFault?

    package var id: String { room.roomId }

    package var lastActivityDate: Date? {
        lastActivityAt.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }

    package init(room: RoomInfo, member: RoomMember? = nil, headSeq: UInt64? = nil, unreadCount: Int? = nil, mentionCount: Int? = nil, pendingInvite: Bool? = nil, lastActivityAt: Double? = nil, hubFault: RoomHubFault? = nil) {
        self.room = room
        self.member = member
        self.headSeq = headSeq
        self.unreadCount = unreadCount
        self.mentionCount = mentionCount
        self.pendingInvite = pendingInvite
        self.lastActivityAt = lastActivityAt
        self.hubFault = hubFault
    }
}

/// Reply shape of `rooms.read`: the room snapshot plus the served window of beats.
/// `events` defaults to an empty list when the server omits it so a sparse reply
/// never fails the transcript screen.
package struct RoomsReadResult: Codable {
    package var snapshot: RoomSnapshot?
    package var events: [RoomEvent]
    package var servedSeq: UInt64?
    /// Whether the reader may post in this room, which also decides the Agree
    /// signal. The computer works it out for the reader on every read. Nil
    /// when the reply doesn't say.
    package var canPost: Bool?
    /// Whether the reader may mark this room's posts read. Nil when the reply
    /// doesn't say.
    package var canAck: Bool?
    package var pending: [PendingRoomWrite]
    package var hub: RoomHubAvailability?

    package enum CodingKeys: String, CodingKey {
        case snapshot, events, servedSeq, canPost, canAck, pending, hub
    }

    package init(from decoder: Decoder) throws {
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
package struct RoomsMutationResult: Decodable {
    package let receipt: RoomWriteReceipt
    package var requestSendId: String? = nil

    package init(from decoder: Decoder) throws {
        receipt = try RoomWriteReceipt(from: decoder)
    }
}

/// Reply shape of `rooms.mark_read`: the room's read position after the call
/// and its current unread and mention counts. `moved` is false when the
/// position sent was not newer than the one held, in which case the counts
/// still describe the room now.
package struct RoomsMarkReadResult: Codable {
    package var roomId: String
    package var readSeq: UInt64?
    package var lastSeq: UInt64?
    package var moved: Bool?
    package var unreadCount: Int?
    package var mentionCount: Int?

    package init(roomId: String, readSeq: UInt64? = nil, lastSeq: UInt64? = nil, moved: Bool? = nil, unreadCount: Int? = nil, mentionCount: Int? = nil) {
        self.roomId = roomId
        self.readSeq = readSeq
        self.lastSeq = lastSeq
        self.moved = moved
        self.unreadCount = unreadCount
        self.mentionCount = mentionCount
    }
}
