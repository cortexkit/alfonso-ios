import CoreFoundation
import Foundation

/// A kept row describes removal, not permission on the computer that served it.
/// Keep even an unreadable removal marker so it cannot turn back into a live row.
enum PermissionKeptRemoval: Codable, Equatable, Sendable {
    enum GrantState: String, Codable, Sendable {
        case applied, removed, expired, superseded, queued, pending, unconfirmed, unknown
    }

    enum RemovalState: String, Codable, Sendable {
        case applied, queued, pending, unconfirmed, unknown
    }

    struct Computer<State: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        let machineID: String
        let name: String
        let state: State
        /// The computer that serves the list.
        let isThis: Bool
    }

    case notKept
    case local
    case awaitingRecord([Computer<RemovalState>])
    case inProgress([Computer<RemovalState>])
    case complete([Computer<RemovalState>])
    case failed([Computer<GrantState>])
    case unreadable

    var isKept: Bool { self != .notKept }

    /// Reads the normalized list reply. `applied` on a grant and `applied` on
    /// its removal have opposite meanings, so the two lists stay typed apart.
    static func read(from row: [String: Any]) -> Self {
        guard let value = row["revoke"] else { return .notKept }
        guard let revoke = value as? [String: Any], row["revokePending"] == nil else { return .unreadable }
        let hasRecord = revoke["record"] != nil
        let hasComplete = revoke["complete"] != nil
        let hasFailure = revoke["failed"] != nil
        switch revoke["scope"] as? String {
        case "this_computer":
            guard !hasRecord, !hasComplete, !hasFailure, revoke["computers"] == nil else { return .unreadable }
            return .local
        case "all_computers":
            break
        default:
            return .unreadable
        }

        if hasFailure {
            guard !hasRecord, !hasComplete,
                  let failure = revoke["failed"] as? [String: Any], let code = failure["code"] as? String,
                  validFailureCode(code), let fleet = row["fleet"] as? [String: Any],
                  let grants = computers(fleet["computers"], state: { GrantState(rawValue: $0) ?? .unknown }) else {
                return .unreadable
            }
            // The failure code is only a validity check; the phone never keeps or shows it.
            return .failed(grants)
        }
        guard let removals = computers(revoke["computers"], state: { RemovalState(rawValue: $0) ?? .unknown }) else {
            return .unreadable
        }
        if !hasRecord {
            guard !hasComplete, removals.allSatisfy({ $0.state == .unconfirmed }) else { return .unreadable }
            return .awaitingRecord(removals)
        }
        guard let record = revoke["record"] as? [String: Any],
              let id = record["id"] as? String, isLowerHex(id, bytes: 32),
              let digest = record["digest"] as? String, isLowerHex(digest, bytes: 64) else { return .unreadable }
        if hasComplete {
            guard let complete = revoke["complete"] as? NSNumber,
                  CFGetTypeID(complete) == CFBooleanGetTypeID() else { return .unreadable }
            if complete.boolValue {
                guard removals.count <= 64, removals.allSatisfy({ $0.state == .applied }),
                      let entries = revoke["computers"] as? [[String: Any]], entries.allSatisfy({ entry in
                          PermissionsReplyParser.integer(entry["resultAtMs"]).map { $0 >= 0 } == true
                      }),
                      let fleet = row["fleet"] as? [String: Any],
                      let grants = computers(fleet["computers"], state: { GrantState(rawValue: $0) ?? .unknown }),
                      Set(grants.map { Array($0.machineID.utf8) }) == Set(removals.map { Array($0.machineID.utf8) }) else {
                    return .unreadable
                }
                return .complete(removals)
            }
        }
        return .inProgress(removals)
    }

    private static func computers<State>(_ value: Any?, state: (String) -> State) -> [Computer<State>]? {
        guard let entries = value as? [[String: Any]], !entries.isEmpty else { return nil }
        var seen = Set<String>()
        var result: [Computer<State>] = []
        for entry in entries {
            guard let id = entry["machineId"] as? String, !id.isEmpty, seen.insert(id).inserted,
                  let wireState = entry["state"] as? String, !wireState.isEmpty else { return nil }
            let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let safe = !name.isEmpty && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            result.append(Computer(machineID: id, name: safe ? name : String(localized: .Permissions.permUnnamedComputer), state: state(wireState),
                                   isThis: (entry["thisComputer"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false))
        }
        return result
    }

    private static func validFailureCode(_ code: String) -> Bool {
        (1...64).contains(code.utf8.count) && code.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }
    }

    private static func isLowerHex(_ value: String, bytes: Int) -> Bool {
        value.utf8.count == bytes && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
