import Foundation
import SignedKit

/// What the person reads about "Confirm…" and "Allow again…", and on the same sheet for a plugin. `computer` is always this phone's own name for it.
enum PermissionSigningWords {
    // MARK: On the page

    static let confirm = String(localized: .Permissions.permSignConfirmAction)
    static let allowAgain = String(localized: .Permissions.permSignLiftAction)

    static func needsConfirmation(on computer: String) -> String { String(localized: .Permissions.permSignNeeded(computer: computer)) }
    static func needConfirmation(_ count: Int, on computer: String) -> String { String(localized: .Permissions.permSignNeededCount(count: count, computer: computer)) }

    static func confirm(_ taken: Int, of count: Int) -> String {
        taken < count ? String(localized: .Permissions.permSignConfirmSome(taken: taken, count: count)) : String(localized: .Permissions.permSignConfirmAll(count: count))
    }

    static func doesntCount(on computer: String) -> String { String(localized: .Permissions.permHoldUnknown(computer: computer)) }
    static func stopped(by line: String) -> String { String(localized: .Permissions.permHoldStoppedBy(refusal: line)) }
    static func stopped(on computer: String) -> String { String(localized: .Permissions.permHoldStopped(computer: computer)) }
    static func notAllowed(on computers: [String]) -> String { String(localized: .Permissions.permNotAllowedOn(computers: list(computers))) }

    /// In place of the button, until the list says more.
    static func sent(_ action: PreparedRecords.Action, computer: String) -> String {
        switch action {
        case .confirm: String(localized: .Permissions.permSignSent(computer: computer))
        case .lift: String(localized: .Permissions.permSignLiftSent)
        }
    }

    static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return String(localized: .Permissions.listTwo(first: names.dropLast().joined(separator: ", "), second: last))
    }

    // MARK: On the sheet

    static func confirmTitle(_ count: Int) -> String { String(localized: .Permissions.permSignConfirmTitle(count: count)) }
    static func confirmReason(_ count: Int, computer: String, check: DeviceOwnerCheck) -> String {
        String(localized: .Permissions.permSignConfirmReason(computer: computer, check: check.biometry, count: count))
    }

    /// Whose "no" goes away.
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

    static func liftTitle(_ who: Who) -> String {
        switch who {
        case .everybody: String(localized: .Permissions.permLiftTitleAll)
        case let .fonso(name): String(localized: .Permissions.permLiftTitleOne(fonso: name))
        case let .fonsos(count): String(localized: .Permissions.permLiftTitleSome(count: count))
        case .project, .package, .whoever, .several: liftTitle
        }
    }
    /// Also until it's known who it is for.
    static let liftTitle = String(localized: .Permissions.permLiftTitle)

    /// An earlier yes that the refusal held back counts again at once, so this never promises a question.
    static func liftEffect(_ who: Who, computers: [String]?) -> String {
        let place = String(localized: .Permissions.permLiftWhere(computers: computers.map(list)))
        let effect = switch who {
        case .everybody: String(localized: .Permissions.permCanAgainYourFonsos)
        case .fonsos, .several: String(localized: .Permissions.permCanAgainThey)
        case let .fonso(name), let .package(name): String(localized: .Permissions.permCanAgain(holder: name))
        case let .project(name): String(localized: .Permissions.permCanAgainEverybodyIn(project: name))
        case .whoever: String(localized: .Permissions.permCanAgainWhoever)
        }
        return "\(place) \(effect)"
    }

    /// The title for plugins. `who` comes from the signed bytes.
    static func turnOnTitle(_ who: Who, plugins: Int) -> String {
        if case let .fonso(name) = who { String(localized: .Permissions.permTurnOnFor(fonso: name, count: plugins)) } else { String(localized: .Permissions.permTurnOn(count: plugins)) }
    }

    static func belongTogether(_ action: PreparedRecords.Action, _ count: Int) -> String {
        switch action {
        case .confirm: String(localized: .Permissions.permSignTogetherConfirm(count: count))
        case .lift: String(localized: .Permissions.permSignTogetherLift(count: count))
        }
    }

    static func left(_ count: Int) -> String { String(localized: .Permissions.permSignLeft(count: count)) }
    static func button(_ purpose: RecordSigningPurpose, check: DeviceOwnerCheck) -> String {
        switch purpose {
        case .confirm: String(localized: .Permissions.permSignButtonConfirm(check: check.biometry))
        case .lift: String(localized: .Permissions.permSignButtonLift(check: check.biometry))
        case .turnOn: String(localized: .Permissions.permSignButtonTurnOn(check: check.biometry))
        }
    }
    static func sending(_ purpose: RecordSigningPurpose) -> String {
        switch purpose {
        case .confirm: String(localized: .Permissions.permSignConfirming)
        case .lift: String(localized: .Permissions.permSignLifting)
        case .turnOn: String(localized: .Permissions.makeupSaving)
        }
    }

    static let reading = String(localized: .Permissions.permSignReading)
    static let tryAgain = String(localized: .Permissions.tryAgain)
    static let unreadable = String(localized: .Permissions.permSignUnreadable)
    static let changed = String(localized: .Permissions.permSignChanged)
    static let oneByOne = String(localized: .Permissions.permSignOneByOne)
    static let keyFailed = String(localized: .Permissions.permSignKeyFailed)

    static func notDone(_ purpose: RecordSigningPurpose, _ why: String) -> String {
        switch purpose {
        case .confirm: String(localized: .Permissions.permSignNotConfirmed(why: why))
        case .lift: String(localized: .Permissions.permSignNotLifted(why: why))
        case .turnOn: "\(ConfigurationWords.notSaved) \(why)"
        }
    }

    static func someChanged(_ count: Int) -> String {
        String(localized: .Permissions.permSignSomeChanged(count: count))
    }

    static func unreachable(_ module: String, on computer: String) -> String {
        String(localized: .Permissions.permSignModuleSilent(module: ModuleNames.name(for: module), computer: computer))
    }
    static func notAProvider(_ module: String, on computer: String) -> String {
        String(localized: .Permissions.permSignModuleGone(module: ModuleNames.name(for: module), computer: computer))
    }
    static func notReached(_ computer: String) -> String { String(localized: .Permissions.permSignNotReached(computer: computer)) }
    static func notSent(_ computer: String) -> String { String(localized: .Permissions.permSignNotSent(computer: computer)) }
    static func unconfirmed(_ computer: String) -> String { String(localized: .Permissions.permSignUnsure(computer: computer)) }
    static func refused(_ computer: String) -> String { String(localized: .Permissions.permSignRefused(computer: computer)) }
    static func refusedThisTime(_ computer: String) -> String {
        String(localized: .Permissions.permSignRefusedAgain(computer: computer))
    }

    private static func onceMore(_ purpose: RecordSigningPurpose) -> String {
        switch purpose {
        case .confirm: String(localized: .Permissions.permSignPleaseConfirm)
        case .lift, .turnOn: String(localized: .Permissions.permSignPleaseAllow)
        }
    }
    static func otherKey(_ purpose: RecordSigningPurpose) -> String {
        String(localized: .Permissions.permSignKeyChanged(request: onceMore(purpose)))
    }
    static func otherKeyAgain(_ purpose: RecordSigningPurpose, _ computer: String) -> String {
        switch purpose {
        case .confirm: String(localized: .Permissions.permSignKeyChangedConfirm(computer: computer))
        case .lift, .turnOn: String(localized: .Permissions.permSignKeyChangedAllow(computer: computer))
        }
    }
    static func tooLate(_ purpose: RecordSigningPurpose) -> String {
        String(localized: .Permissions.permSignTooLate(request: onceMore(purpose)))
    }
    static func tooLateAgain(_ computer: String) -> String { String(localized: .Permissions.permSignTooLateAgain(computer: computer)) }
}

extension DeviceOwnerCheck {
    /// The name of the check, or nil for the passcode, for which the sentences have a form of their own.
    var biometry: String? { self == .passcode ? nil : name }
}
