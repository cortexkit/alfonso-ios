import Foundation

/// `computer` is nil in all of these for a computer without a name.
enum SharedRoomWording {
    enum Action { case post(reply: Bool), create, invite, join, leave(meeting: Bool), other }

    static func reason(_ code: String?, for action: Action, computer: String?) -> String {
        switch (code, action) {
        case ("terminal", _): String(localized: .Rooms.stopRoomClosed)
        case ("unknown_member", _): String(localized: .Rooms.stopNotInRoom)
        case ("forbidden", _): String(localized: .Rooms.roomNoRight)
        case ("invalid_state", _): String(localized: .Rooms.roomNotNow)
        case ("invalid_request", .post(reply: true)): String(localized: .Rooms.roomAnswersGone)
        case ("rate_limited", _): String(localized: .Rooms.roomTooFast)
        case ("stale_lease", _): String(localized: .Rooms.roomFloorMoved)
        case ("validation", .leave(meeting: true)): String(localized: .Rooms.roomNeedsMembers)
        case ("driver_cap_exceeded", _): String(localized: .Rooms.roomTryShortly)
        case ("wrong_kind", _): String(localized: .Rooms.roomWrongKind)
        case ("payload_too_large", _): String(localized: .Rooms.writingRoomTooLong)
        case ("not_found", _): String(localized: .Rooms.roomGone)
        case ("room_repaired", _): String(localized: .Rooms.roomPostDropped)
        case ("already_exists", _): String(localized: .Rooms.roomExists)
        default: String(localized: .Rooms.roomNotAccepted(computer: computer))
        }
    }

    static let creating = String(localized: .Rooms.roomCreating)
    static let creatingRoom = String(localized: .Rooms.roomCreatingTitle)
    static let creatingTimeout = String(localized: .Rooms.roomCreatingSlow)
    static let notSyncing = String(localized: .Rooms.roomNotSyncing)
    static let stoppedSyncing = String(localized: .Rooms.roomStoppedSyncing)
    static let refusedCreate = String(localized: .Rooms.roomNotCreated)
    static let refusedPost = String(localized: .Rooms.stopTitle)
    static let sending = String(localized: .Rooms.postSending)
    static let waitingForHub = String(localized: .Rooms.postHub)

    static func hubLine(_ hub: RoomHubAvailability, computer: String?) -> String {
        switch hub.state {
        case .notSetUp: String(localized: .Rooms.roomHubNone(computer: computer))
        case .unreachable: String(localized: .Rooms.roomHubAway(computer: computer))
        case .moving: String(localized: .Rooms.roomHubMoving)
        default: String(localized: .Rooms.roomHubWaits)
        }
    }

    static func pendingLine(waiting: RoomHubState?, otherwise label: String = sending) -> String {
        waiting == nil ? label : waitingForHub
    }

    static func repairConfirmation(computer: String?) -> String {
        guard let computer else { return String(localized: .Rooms.memberRepairTextTheComputer) }
        return String(localized: .Rooms.memberRepairText(computer: computer, computerThere: computer))
    }

    static func repairResult(_ outcome: RoomRepairReply.Outcome, computer: String?) -> String? {
        switch outcome {
        case .keptLocal: String(localized: .Rooms.memberRepaired(computer: computer))
        case .rebuilding: String(localized: .Rooms.memberRepairing(computer: computer))
        default: nil
        }
    }

    static func repairRefusal(_ code: String?) -> String? {
        switch code {
        case "room_not_damaged": String(localized: .Rooms.memberNoRepair)
        case "room_repair_in_progress": String(localized: .Rooms.memberRepairRuns)
        default: nil
        }
    }
}
