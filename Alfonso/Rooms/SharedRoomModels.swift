import Foundation

struct RoomWriteState: RawRepresentable, Codable, Equatable {
    let rawValue: String
    static let sending = Self(rawValue: "sending")
    static let committed = Self(rawValue: "committed")
    static let rejected = Self(rawValue: "rejected")
}

struct RoomWriteReceipt: Codable, Equatable {
    var roomId: String
    var eventId: String
    var state: RoomWriteState
    var reason: String?
}

struct RoomHubFault: RawRepresentable, Codable, Equatable {
    let rawValue: String
    static let collided = Self(rawValue: "collided")
    static let gapped = Self(rawValue: "gapped")
}

struct RoomHubState: RawRepresentable, Codable, Equatable {
    let rawValue: String
    static let notSetUp = Self(rawValue: "not_set_up")
    static let unreachable = Self(rawValue: "unreachable")
    static let moving = Self(rawValue: "moving")
}

struct RoomHubAvailability: Codable, Equatable {
    var state: RoomHubState
    var reason: String?
}

struct PendingRoomCreate: Codable, Equatable, Identifiable {
    var roomId: String
    var eventId: String
    var title: String
    var kind: String
    var state: RoomWriteState
    var reason: String?
    var sendId: String?
    var waiting: RoomHubState?

    var id: String { eventId }
}

struct PendingRoomWrite: Codable, Equatable, Identifiable {
    struct Invitee: Codable, Equatable {
        var agentId: String?
        var displayName: String?
    }

    var eventId: String
    var kind: String?
    var state: RoomWriteState
    var reason: String?
    var sendId: String?
    var text: String?
    var createdAt: Double?
    var invitee: Invitee?
    var replyToSeq: UInt64?
    var waiting: RoomHubState?

    var id: String { eventId }
    var isPost: Bool { kind == "post" || (kind == nil && text != nil) }
}

struct RoomsListResult: Decodable {
    var rooms: [RoomsListRow]
    var pending: [PendingRoomCreate]
    var hub: RoomHubAvailability?

    private enum CodingKeys: String, CodingKey { case rooms, pending, hub }

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try object.decode([RoomsListRow].self, forKey: .rooms)
        pending = try object.decodeIfPresent([PendingRoomCreate].self, forKey: .pending) ?? []
        hub = try object.decodeIfPresent(RoomHubAvailability.self, forKey: .hub)
    }
}

struct RoomRepairReply: Decodable {
    struct Outcome: RawRepresentable, Decodable, Equatable {
        let rawValue: String
        static let keptLocal = Self(rawValue: "kept_local")
        static let rebuilding = Self(rawValue: "rebuilding_copy")
    }
    var roomId: String
    var outcome: Outcome
}

struct RoomDismissReply: Decodable {
    var dismissed: Bool
}

struct RoomWriteRejected: Error {
    var reason: String?
}
