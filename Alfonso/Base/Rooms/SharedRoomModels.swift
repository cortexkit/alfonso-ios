import Foundation

package struct RoomWriteState: RawRepresentable, Codable, Equatable {
    package let rawValue: String
    package static let sending = Self(rawValue: "sending")
    package static let committed = Self(rawValue: "committed")
    package static let rejected = Self(rawValue: "rejected")

    package init(rawValue: String) {
        self.rawValue = rawValue
    }
}

package struct RoomWriteReceipt: Codable, Equatable {
    package var roomId: String
    package var eventId: String
    package var state: RoomWriteState
    package var reason: String?

    package init(roomId: String, eventId: String, state: RoomWriteState, reason: String? = nil) {
        self.roomId = roomId
        self.eventId = eventId
        self.state = state
        self.reason = reason
    }
}

package struct RoomHubFault: RawRepresentable, Codable, Equatable {
    package let rawValue: String
    package static let collided = Self(rawValue: "collided")
    package static let gapped = Self(rawValue: "gapped")

    package init(rawValue: String) {
        self.rawValue = rawValue
    }
}

package struct RoomHubState: RawRepresentable, Codable, Equatable {
    package let rawValue: String
    package static let notSetUp = Self(rawValue: "not_set_up")
    package static let unreachable = Self(rawValue: "unreachable")
    package static let moving = Self(rawValue: "moving")

    package init(rawValue: String) {
        self.rawValue = rawValue
    }
}

package struct RoomHubAvailability: Codable, Equatable {
    package var state: RoomHubState
    package var reason: String?

    package init(state: RoomHubState, reason: String? = nil) {
        self.state = state
        self.reason = reason
    }
}

package struct PendingRoomCreate: Codable, Equatable, Identifiable {
    package var roomId: String
    package var eventId: String
    package var title: String
    package var kind: String
    package var state: RoomWriteState
    package var reason: String?
    package var sendId: String?
    package var waiting: RoomHubState?

    package var id: String { eventId }

    package init(roomId: String, eventId: String, title: String, kind: String, state: RoomWriteState, reason: String? = nil, sendId: String? = nil, waiting: RoomHubState? = nil) {
        self.roomId = roomId
        self.eventId = eventId
        self.title = title
        self.kind = kind
        self.state = state
        self.reason = reason
        self.sendId = sendId
        self.waiting = waiting
    }
}

package struct PendingRoomWrite: Codable, Equatable, Identifiable {
    package struct Invitee: Codable, Equatable {
        package var agentId: String?
        package var displayName: String?

        package init(agentId: String? = nil, displayName: String? = nil) {
            self.agentId = agentId
            self.displayName = displayName
        }
    }

    package var eventId: String
    package var kind: String?
    package var state: RoomWriteState
    package var reason: String?
    package var sendId: String?
    package var text: String?
    package var createdAt: Double?
    package var invitee: Invitee?
    package var replyToSeq: UInt64?
    package var waiting: RoomHubState?

    package var id: String { eventId }
    package var isPost: Bool { kind == "post" || (kind == nil && text != nil) }

    package init(eventId: String, kind: String? = nil, state: RoomWriteState, reason: String? = nil, sendId: String? = nil, text: String? = nil, createdAt: Double? = nil, invitee: Invitee? = nil, replyToSeq: UInt64? = nil, waiting: RoomHubState? = nil) {
        self.eventId = eventId
        self.kind = kind
        self.state = state
        self.reason = reason
        self.sendId = sendId
        self.text = text
        self.createdAt = createdAt
        self.invitee = invitee
        self.replyToSeq = replyToSeq
        self.waiting = waiting
    }
}

package struct RoomsListResult: Decodable {
    package var rooms: [RoomsListRow]
    package var pending: [PendingRoomCreate]
    package var hub: RoomHubAvailability?

    private enum CodingKeys: String, CodingKey { case rooms, pending, hub }

    package init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try object.decode([RoomsListRow].self, forKey: .rooms)
        pending = try object.decodeIfPresent([PendingRoomCreate].self, forKey: .pending) ?? []
        hub = try object.decodeIfPresent(RoomHubAvailability.self, forKey: .hub)
    }
}

package struct RoomRepairReply: Decodable {
    package struct Outcome: RawRepresentable, Decodable, Equatable {
        package let rawValue: String
        package static let keptLocal = Self(rawValue: "kept_local")
        package static let rebuilding = Self(rawValue: "rebuilding_copy")

        package init(rawValue: String) {
            self.rawValue = rawValue
        }
    }
    package var roomId: String
    package var outcome: Outcome

    package init(roomId: String, outcome: Outcome) {
        self.roomId = roomId
        self.outcome = outcome
    }
}

package struct RoomDismissReply: Decodable {
    package var dismissed: Bool

    package init(dismissed: Bool) {
        self.dismissed = dismissed
    }
}

package struct RoomWriteRejected: Error {
    package var reason: String?

    package init(reason: String? = nil) {
        self.reason = reason
    }
}
