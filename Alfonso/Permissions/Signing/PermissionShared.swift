import CoreFoundation
import Foundation

// A permission or a "Don't allow" can count on several of the person's computers. It then has one signed record, and each
// computer lists its rows. What a row says about that is read here. Nothing of it is believed when something is signed:
// SignedKit compares it with the bytes.

/// The signed record behind a row, and how it stands on each computer.
struct PermissionShared: Codable, Equatable, Sendable {
    struct Record: Codable, Equatable, Sendable {
        /// 32 hex digits. The id of the permission or of the refusal, not of the row.
        let id: String
        let digest: String
        let rowKey: String
        /// The machine ids of its computers in one fixed order, or nil for all that the person has, also later ones. A list can name them in
        /// another order each time, and that's no change.
        let computers: [String]?
    }

    struct Computer: Codable, Equatable, Sendable {
        let machineID: String
        let name: String
        let state: PermissionKeptRemoval.GrantState
        /// The computer that serves the list.
        let isThis: Bool
    }

    /// Nil if it can't be read. Nothing is signed for such a row.
    let record: Record?
    /// What each computer has said. Empty if nobody could ask them.
    var computers: [Computer]
    /// The computer that serves the list can remove this permission from all of them. It says so itself, for each row and as things are
    /// now.
    var revokesEverywhere: Bool

    /// `fleet` is the normalized member of a row. Nil for a row without a record.
    static func read(_ fleet: [String: Any]?, refuses: Bool) -> Self? {
        guard let fleet, let id = fleet[refuses ? "denyId" : "grantId"] as? String else { return nil }
        let everywhere = fleet["computers"] as? String == "fleet"
        let entries = fleet[everywhere ? "states" : "computers"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        let computers = entries.compactMap { entry -> Computer? in
            guard let machineID = entry["machineId"] as? String, !machineID.isEmpty, seen.insert(machineID).inserted else { return nil }
            let isThis = (entry["thisComputer"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
            return Computer(machineID: machineID, name: ServiceNotice.read(entry["name"], maximumLength: 200) ?? String(localized: .Permissions.permUnnamedComputer),
                            state: (entry["state"] as? String).flatMap(PermissionKeptRemoval.GrantState.init) ?? .unknown, isThis: isThis)
        }
        var record: Record?
        if let digest = fleet["recordDigest"] as? String, let rowKey = fleet["rowKey"] as? String,
           everywhere ? refuses : !computers.isEmpty && computers.count == entries.count {
            record = Record(id: id, digest: digest, rowKey: rowKey, computers: everywhere ? nil : computers.map(\.machineID).sorted())
        }
        let everywhereFlag = (fleet["revokeAll"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
        return Self(record: record, computers: computers, revokesEverywhere: everywhereFlag && !refuses)
    }
}

/// Why an allowing row doesn't count on the computer that lists it. A word that this app doesn't know is kept as one: such a
/// row never reads as a permission in force.
enum PermissionHold: Codable, Equatable, Sendable {
    /// The person has allowed it with a tap, and this computer wants them to verify it's them.
    case needsCheck
    /// A "Don't allow" of the same list covers it. The id is that row's.
    case stopped(by: String)
    case unknown

    /// `row` is a normalized row of the list.
    static func read(_ row: [String: Any]) -> Self? {
        if let waiting = row["waiting"], !(waiting is NSNull) {
            return (waiting as? [String: Any])?["reason"] as? String == "needs_check" ? .needsCheck : .unknown
        }
        guard let stop = row["stoppedBy"], !(stop is NSNull) else { return nil }
        guard let id = stop as? String, !id.isEmpty else { return .unknown }
        return .stopped(by: id)
    }
}

extension PermissionGrant {
    /// A "Don't allow" with a signed record. It's taken back only with a signature, so today's removal isn't offered for it.
    var isSharedRefusal: Bool { effect == "deny" && shared != nil }
    /// Whether the person can do something about the row not counting here.
    var needsCheck: Bool { grantsAccess && hold == .needsCheck }

    /// Everything that the person reads before they remove or sign this row. How far it has come on each computer, and what its computer
    /// can do about that, changes by itself and isn't part of it.
    var terms: Self {
        var terms = self
        terms.displayRecord = nil
        terms.shared?.computers = []
        terms.shared?.revokesEverywhere = false
        return terms
    }
}
