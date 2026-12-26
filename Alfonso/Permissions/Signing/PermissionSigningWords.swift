import Foundation
import SignedKit

/// What the person reads about "Confirm…" and "Allow again…", and on the same sheet for a plugin. `computer` is always this phone's own name for it.
enum PermissionSigningWords {
    // MARK: On the page

    static let confirm = "Confirm…"
    static let allowAgain = "Allow again…"

    static func needsConfirmation(on computer: String) -> String { "Needs your confirmation on \(computer)" }
    static func needConfirmation(_ count: Int, on computer: String) -> String { "\(count) need your confirmation on \(computer)" }

    static func confirm(_ taken: Int, of count: Int) -> String {
        taken < count ? "Confirm \(taken) of \(count)" : "Confirm all \(count)"
    }

    static func doesntCount(on computer: String) -> String { "Doesn't count on \(computer). Update Alfonso to see why." }
    static func stopped(by line: String) -> String { "Stopped by “\(line)”" }
    static func stopped(on computer: String) -> String { "Stopped on \(computer)." }
    static func notAllowed(on computers: [String]) -> String { "Not allowed on \(list(computers))" }

    /// In place of the button, until the list says more.
    static func sent(_ action: PreparedRecords.Action, computer: String) -> String {
        switch action {
        case .confirm: "Confirmed. Waiting for \(computer) to apply it."
        case .lift: "Sent. Waiting for the computers to apply it."
        }
    }

    static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }

    // MARK: On the sheet

    static func confirmTitle(_ count: Int) -> String { count == 1 ? "Confirm this permission?" : "Confirm these \(count) permissions?" }
    static func confirmReason(_ count: Int, computer: String, check: String) -> String {
        "\(computer) asks for \(check) before \(count == 1 ? "it counts" : "they count") there."
    }

    /// Whose "no" goes away.
    enum Who: Equatable {
        case everybody
        /// This phone's own name for a Fonso, or another name with its id.
        case fonso(String)
        case fonsos(Int)
        /// Whoever it is, as the beginning of a sentence.
        case other(String)
    }

    static func liftTitle(_ who: Who) -> String {
        switch who {
        case .everybody: "Let your Fonsos ask again?"
        case let .fonso(name): "Let \(name) ask again?"
        case let .fonsos(count): "Let \(count) Fonsos ask again?"
        case .other: liftTitle
        }
    }
    /// Also until it's known who it is for.
    static let liftTitle = "Allow this again?"

    /// An earlier yes that the refusal held back counts again at once, so this never promises a question.
    static func liftEffect(_ who: Who, computers: [String]?) -> String {
        let place = computers.map { "on \(list($0))" } ?? "on all your computers"
        let name = switch who {
        case .everybody: "Your Fonsos"
        case .fonsos: "They"
        case let .fonso(name), let .other(name): name
        }
        return "This “no” goes away \(place). \(name) can then do again what you allowed before, unless another refusal covers it."
    }

    /// The title for plugins. `who` comes from the signed bytes.
    static func turnOnTitle(_ who: Who, plugins: Int) -> String {
        let start = plugins == 1 ? "Turn this on" : "Turn these on"
        return if case let .fonso(name) = who { "\(start) for \(name)?" } else { "\(start)?" }
    }

    static func belongTogether(_ action: PreparedRecords.Action, _ count: Int) -> String {
        switch action {
        case .confirm: "These \(count) belong together, so you confirm all of them."
        case .lift: "These \(count) belong together, so all of them go away."
        }
    }

    static func left(_ count: Int) -> String { count == 1 ? "1 is left after this." : "\(count) are left after this." }
    static func button(_ purpose: RecordSigningPurpose, check: String) -> String {
        switch purpose {
        case .confirm: "Confirm with \(check)"
        case .lift: "Allow again with \(check)"
        case .turnOn: "Allow with \(check)"
        }
    }
    static func sending(_ purpose: RecordSigningPurpose) -> String {
        switch purpose {
        case .confirm: "Confirming…"
        case .lift: "Allowing again…"
        case .turnOn: "Saving…"
        }
    }

    static let reading = "Reading…"
    static let tryAgain = "Try again"
    static let unreadable = "This can't be read whole. Update Alfonso."
    static let changed = "This changed in the meantime."
    static let oneByOne = "These can't be confirmed together. Confirm them one by one."
    static let keyFailed = "This phone couldn't use its approval key."

    static func notDone(_ purpose: RecordSigningPurpose, _ why: String) -> String {
        switch purpose {
        case .confirm: "Not confirmed. \(why)"
        case .lift: "Not allowed again. \(why)"
        case .turnOn: "\(ConfigurationWords.notSaved) \(why)"
        }
    }

    static func someChanged(_ count: Int) -> String {
        count == 1 ? "1 changed in the meantime and isn't part of this." : "\(count) changed in the meantime and aren't part of this."
    }

    static func unreachable(_ module: String, on computer: String) -> String {
        "\(ModuleNames.name(for: module)) on \(computer) doesn't answer."
    }
    static func notAProvider(_ module: String, on computer: String) -> String {
        "\(ModuleNames.name(for: module)) on \(computer) no longer manages permissions."
    }
    static func notReached(_ computer: String) -> String { "Couldn't reach \(computer)." }
    static func notSent(_ computer: String) -> String { "Couldn't reach \(computer), so nothing was sent." }
    static func unconfirmed(_ computer: String) -> String { "Couldn't confirm that \(computer) has it." }
    static func refused(_ computer: String) -> String { "\(computer) refused it, so nothing changed." }
    static func refusedThisTime(_ computer: String) -> String {
        "\(computer) refused it this time. It may already have it from an earlier try."
    }

    private static func onceMore(_ purpose: RecordSigningPurpose, startsSentence: Bool = true) -> String {
        let please = startsSentence ? "Please" : "please"
        return switch purpose {
        case .confirm: "\(please) confirm it again."
        case .lift, .turnOn: "\(please) allow it again."
        }
    }
    static func otherKey(_ purpose: RecordSigningPurpose) -> String {
        "This phone's approval key has changed, so nothing was sent. \(onceMore(purpose))"
    }
    static func otherKeyAgain(_ purpose: RecordSigningPurpose, _ computer: String) -> String {
        "This phone's approval key has changed. \(computer) may already have this. "
            + "If it still waits in a moment, \(onceMore(purpose, startsSentence: false))"
    }
    static func tooLate(_ purpose: RecordSigningPurpose) -> String {
        "It's too late to send this, so nothing was sent. \(onceMore(purpose))"
    }
    static func tooLateAgain(_ computer: String) -> String { "It's too late to send this again. \(computer) may already have it." }
}
