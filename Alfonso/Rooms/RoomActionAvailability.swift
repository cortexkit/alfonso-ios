import Foundation

/// Whether the reader may perform a room action: what the daemon's catalog
/// offers this device, narrowed by what the computer says about the open room.
///
/// A phone observes rooms it is not a member of, so reading a transcript and
/// writing to it are separate grants and one is routinely held without the
/// other. The catalog answer is resolved from the catalog the daemon already
/// sent, so asking costs no round trip and a grant added later is picked up
/// without a new app build. The room's own answer arrives with each read of
/// the room.
enum RoomActionAvailability: Equatable {
    /// Not yet resolved — before a room has been opened.
    case unknown
    case permitted
    /// The daemon does not offer this action to this device. Deliberately one
    /// case rather than "not served" and "not granted": from the phone those are
    /// the same fact, and separating them would mean guessing which.
    case notPermitted
    /// This device may post and signal, but the computer says the open room
    /// takes neither from the reader: a channel that has ended, or a room of
    /// another kind the reader isn't a member of.
    case notInThisRoom

    /// Unknown counts as permitted so a transient inability to resolve the
    /// catalog never disables an action that works. The daemon remains the
    /// authority: an attempt that is genuinely refused still fails at the wire.
    var isPermitted: Bool { self == .unknown || self == .permitted }

    static let postRefusalText = "The computer does not accept room posts from this device."
    static let signalRefusalText = "The computer does not accept room signals from this device."
    static let roomPostRefusalText = "You can't post in this room."
    static let roomSignalRefusalText = "You can't agree in this room."

    /// The computer's code for a post or signal from a caller who isn't a
    /// member of the room.
    static let notMemberCode = "unknown_member"
    /// Shown when the computer refuses a post or an Agree for that reason. The
    /// computer's own refusal names the phone's internal identity and the
    /// room's id, which mean nothing to a reader.
    static let postNotMemberText = "You aren't a member of this room, so your message wasn't sent."
    static let signalNotMemberText = "You aren't a member of this room, so your agreement wasn't recorded."

    /// Why posting is off, shown beside the disabled composer, or nil when
    /// posting works.
    var postRefusal: String? {
        switch self {
        case .notPermitted: return Self.postRefusalText
        case .notInThisRoom: return Self.roomPostRefusalText
        case .unknown, .permitted: return nil
        }
    }

    /// Why the Agree signal is off, or nil when signals work.
    var signalRefusal: String? {
        switch self {
        case .notPermitted: return Self.signalRefusalText
        case .notInThisRoom: return Self.roomSignalRefusalText
        case .unknown, .permitted: return nil
        }
    }

    /// What the reader may do in the open room. A device the catalog refuses
    /// stays refused whatever the room says. A room whose read didn't say
    /// leaves the catalog's answer, as before the computer sent one.
    static func combined(catalog: Self, roomTakesPosts: Bool?) -> Self {
        if catalog == .notPermitted { return .notPermitted }
        if roomTakesPosts == false { return .notInThisRoom }
        return catalog
    }
}
