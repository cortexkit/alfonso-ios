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

enum SharedRoomWording {
    enum Action { case post(reply: Bool), create, invite, join, leave(meeting: Bool), other }

    static func reason(_ code: String?, for action: Action, computer: String) -> String {
        switch (code, action) {
        case ("terminal", _): "The room has closed."
        case ("unknown_member", _): "You're no longer in this room."
        case ("forbidden", _): "You don't have permission to do that here."
        case ("invalid_state", _): "The room can't take that right now."
        case ("invalid_request", .post(reply: true)): "The post it replies to is gone."
        case ("rate_limited", _): "You posted too fast. Wait a moment, then send it again."
        case ("stale_lease", _): "The floor moved to someone else first."
        case ("validation", .leave(meeting: true)): "That would leave the meeting unable to continue."
        case ("driver_cap_exceeded", _): "Try again shortly."
        case ("wrong_kind", _): "That doesn't match this kind of room."
        case ("payload_too_large", _): "The message is too long."
        case ("not_found", _): "The room no longer exists."
        case ("room_repaired", _): "Dropped when the room was repaired. Send it again if you still want it."
        case ("already_exists", _): "It already exists with different settings."
        default: "\(sentenceComputer(computer)) didn't accept it."
        }
    }

    static let creating = "Creating…"
    static let creatingRoom = "Creating the room…"
    static let creatingTimeout = "The room is still being created. Try again in a moment."
    static let notSyncing = "Not syncing with your other computers"
    static let stoppedSyncing = "This room stopped syncing with your other computers."
    static let refusedCreate = "Couldn't be created"
    static let refusedPost = "Couldn't be sent"
    static let sending = "Sending…"
    static let waitingForHub = "Waiting for the hub"

    static func hubLine(_ hub: RoomHubAvailability, computer: String) -> String {
        switch hub.state {
        case .notSetUp: "\(sentenceComputer(computer)) has no hub set up yet. Shared rooms wait for one."
        case .unreachable: "\(sentenceComputer(computer)) can't reach the hub. Shared rooms wait until it can."
        case .moving: "The hub is moving to another computer. Shared rooms wait until it's done."
        default: "Shared rooms are waiting for the hub."
        }
    }

    static func pendingLine(waiting: RoomHubState?, otherwise label: String = sending) -> String {
        waiting == nil ? label : waitingForHub
    }

    static func repairConfirmation(computer: String) -> String {
        "\(sentenceComputer(computer)) chooses how. It can keep the room on \(computer) only, for good, or copy the room again."
    }

    static func repairResult(_ outcome: RoomRepairReply.Outcome, computer: String) -> String? {
        switch outcome {
        case .keptLocal: "Repaired. This room now lives only on \(computer)."
        case .rebuilding: "Repairing. \(sentenceComputer(computer)) is copying the room again."
        default: nil
        }
    }

    static func repairRefusal(_ code: String?) -> String? {
        switch code {
        case "room_not_damaged": "This room doesn't need a repair."
        case "room_repair_in_progress": "A repair is already running."
        default: nil
        }
    }

    private static func sentenceComputer(_ name: String) -> String { name == "the computer" ? "The computer" : name }
}
