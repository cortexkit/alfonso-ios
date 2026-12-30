import Foundation
import SignedKit

/// What the person reads on the sheet that turns plugins on for a Fonso. `computer` is always this phone's own name for it.
enum PermissionSigningWords {
    static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return String(localized: .Permissions.listTwo(first: names.dropLast().joined(separator: ", "), second: last))
    }

    /// Whom the signed permissions are for.
    enum Who: Hashable {
        case everybody
        /// This phone's own name for a Fonso, or another name with its id.
        case fonso(String)
        case fonsos(Int)
        /// Everybody who works in a project, by its name.
        case project(String)
        /// A program, by its name.
        case package(String)
        /// One holder that has no name.
        case whoever
        /// Several that have no word in common.
        case several
    }

    /// `who` comes from the signed bytes.
    static func turnOnTitle(_ who: Who, plugins: Int) -> String {
        if case let .fonso(name) = who { String(localized: .Permissions.permTurnOnFor(fonso: name, count: plugins)) } else { String(localized: .Permissions.permTurnOn(count: plugins)) }
    }

    static func button(_ check: DeviceOwnerCheck) -> String { String(localized: .Permissions.permSignButtonTurnOn(check: check.biometry)) }
    static let sending = String(localized: .Permissions.makeupSaving)
    static let reading = String(localized: .Permissions.permSignReading)
    static let tryAgain = String(localized: .Permissions.tryAgain)
    static let unreadable = String(localized: .Permissions.permSignUnreadable)
    static let changed = String(localized: .Permissions.permSignChanged)
    static let oneByOne = String(localized: .Permissions.permSignOneByOne)
    static let keyFailed = String(localized: .Permissions.permSignKeyFailed)

    static func notDone(_ why: String) -> String { "\(ConfigurationWords.notSaved) \(why)" }
    static func notReached(_ computer: String) -> String { String(localized: .Permissions.permSignNotReached(computer: computer)) }
    static func notSent(_ computer: String) -> String { String(localized: .Permissions.permSignNotSent(computer: computer)) }
    static func unconfirmed(_ computer: String) -> String { String(localized: .Permissions.permSignUnsure(computer: computer)) }
    static func refused(_ computer: String) -> String { String(localized: .Permissions.permSignRefused(computer: computer)) }
    static func refusedThisTime(_ computer: String) -> String {
        String(localized: .Permissions.permSignRefusedAgain(computer: computer))
    }

    private static let onceMore = String(localized: .Permissions.permSignPleaseAllow)
    static let otherKey = String(localized: .Permissions.permSignKeyChanged(request: onceMore))
    static func otherKeyAgain(_ computer: String) -> String { String(localized: .Permissions.permSignKeyChangedAllow(computer: computer)) }
    static let tooLate = String(localized: .Permissions.permSignTooLate(request: onceMore))
    static func tooLateAgain(_ computer: String) -> String { String(localized: .Permissions.permSignTooLateAgain(computer: computer)) }
}

extension DeviceOwnerCheck {
    /// The name of the check, or nil for the passcode, for which the sentences have a form of their own.
    var biometry: String? { self == .passcode ? nil : name }
}
