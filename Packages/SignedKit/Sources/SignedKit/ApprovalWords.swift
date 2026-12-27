import Foundation
import SignedCore

/// The app's own words on an approval page, the same in all Alfonso apps. The request's words (its title, its question, the labels of its
/// answers) stand in `ApprovalMachine.Page` and are never mixed into these.
public enum ApprovalWords {
    /// One sentence as its parts, in reading order. The spaces and marks between them are in it already.
    public struct Sentence: Decodable, Equatable, ApprovalPayload {
        public let parts: [Part]

        public init(_ parts: [Part]) { self.parts = parts }
        public init(from decoder: Decoder) throws { parts = try decoder.singleValueContainer().decode([Part].self) }
    }

    public enum Part: Decodable, Equatable, ApprovalPayload {
        case words(text: String)
        case name(text: String, of: Whose)
        /// Somebody else's words. The quotation marks stand in the words around them.
        case quoted(text: String)
        /// Somebody else's words that can't be taken for the app's, such as a plain address.
        case plain(text: String)
        case moment(moment: Moment)
        case number(number: UInt64)
        /// Shown exactly as it is, because a request can cost less than a cent.
        case money(text: String)
    }

    /// Whose name it is, for the picture beside it.
    public enum Whose: Decodable, Equatable, ApprovalPayload {
        case fonso(id: String?)
        case computer(id: String?)
        case plugin(id: String)
        case program
        case service(id: String)
        case project(id: String?)
        case workspace(id: String?)
        case thing
    }

    public enum Moment: Decodable, Equatable, ApprovalPayload {
        /// The end of a countdown on the clock that never stands still, in milliseconds.
        case left(until: Int64)
        /// A time of day by the computer's clock, in milliseconds since 1970.
        case at(at: Int64)
    }

    public struct Heading: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let line: Sentence?
        /// What VoiceOver says for the title where that is something else.
        public let spoken: Sentence?
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let head: Head
        public let state: Heading?
        public let settled: Settled?
        /// What has just happened.
        public let line: Sentence?
        /// The app's own question, where the request's own don't stand.
        public let question: Heading?
        public let end: Sentence?
        public let continueUntil: Sentence?
        public let silence: Sentence?
        public let details: Details
        public let media: Media?
        /// Whose spending limit an ordinary card is about, right below its question.
        public let spendsFor: [SpendsFor]
        public let lookalikes: Sentence?
        public let field: Field?
        /// Beside each of the page's sections, in the same order.
        public let sections: [Section]
        public let ticks: Ticks?
        public let toRead: ToRead?
        public let programs: Programs?
        /// Beside each of the page's options, in the same order.
        public let options: [Option]
        public let onlyDecline: Sentence?
        public let danger: Heading?
        public let signed: Signed?
        public let tryAgain: Sentence?
        public let sendAgain: Sentence?
        public let openPermissions: Sentence?
    }

    public struct Head: Decodable, Equatable, ApprovalPayload {
        /// Who asks.
        public let title: Sentence
        public let work: Sentence?
        /// Where the answer counts.
        public let place: Sentence
        /// Where it was asked, if that's another place.
        public let askedOn: Sentence?
        public let callsItself: Sentence?
        /// Which part of CortexKit has filed the request that the head names a Fonso for.
        public let filedBy: Sentence?
    }

    public struct Settled: Decodable, Equatable, ApprovalPayload {
        public let at: Sentence?
        public let alwaysAllowed: Sentence?
        public let replaced: Sentence?
        public let openNewer: Sentence?
    }

    public struct Details: Decodable, Equatable, ApprovalPayload {
        public let inTheirWords: Sentence?
        public let keepsRunning: Sentence?
        public let source: Sentence?
        public let trial: Sentence?
        public let signIn: Heading?
        public let comparison: Comparison?
        public let capabilities: Sentence?
    }

    public struct Comparison: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let rows: [Sentence?]
        public let rest: Sentence
    }

    public struct Field: Decodable, Equatable, ApprovalPayload {
        public let hint: Sentence
        /// Who alone can open what's typed.
        public let sealed: Sentence
        public let note: Sentence?
    }

    public struct Section: Decodable, Equatable, ApprovalPayload {
        public let limit: Sentence
        public let missing: Sentence?
        /// Why some rows can't be ticked now.
        public let full: Sentence?
        /// Beside each of the section's things, in the same order.
        public let rows: [Row]

        public struct Row: Decodable, Equatable, ApprovalPayload {
            public let staysOut: Sentence?
            public let more: Sentence?
            public let noLongerFollows: Sentence?
        }
    }

    public struct Ticks: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence?
        public let reason: Sentence?
        public let permissions: [Permission]
    }

    public struct Permission: Decodable, Equatable, ApprovalPayload {
        public let computers: Sentence?
        public let replaces: Sentence?

        public init(computers: Sentence?, replaces: Sentence?) { (self.computers, self.replaces) = (computers, replaces) }
    }

    public struct ToRead: Decodable, Equatable, ApprovalPayload {
        public let label: Sentence
        public let status: Sentence?
    }

    public struct Programs: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let project: Sentence
        public let programs: Sentence
        public let worktrees: Sentence?
        public let note: Sentence?
    }

    public struct Option: Decodable, Equatable, ApprovalPayload {
        /// The button's words, where they aren't the request's own.
        public let title: Sentence?
        public let hint: Sentence?
        /// Why it can't be tapped.
        public let pale: Sentence?
        public let thenATap: Sentence?
        public let waits: Sentence?
        public let permission: Permission?
    }

    /// What the system's prompt says.
    public struct Prompt: Decodable, Equatable, ApprovalPayload {
        public let title: PromptTitle
        public let line: Sentence
    }

    public enum PromptTitle: Decodable, Equatable, ApprovalPayload {
        /// The request's own question.
        case card(text: String)
        case app(text: Sentence)
    }
}

// MARK: Generated media

extension ApprovalWords {
    public struct Media: Decodable, Equatable, ApprovalPayload {
        public let kind: Sentence
        public let model: Labelled
        public let cost: Labelled
        public let project: Labelled?
        public let askedBy: Labelled
        public let crossedTitle: Sentence?
        public let crossed: [Crossed]
        public let mayCostMore: Sentence?
        public let onlyThisOne: Sentence?
    }

    public struct Labelled: Decodable, Equatable, ApprovalPayload {
        public let label: Sentence
        public let value: Sentence
    }

    public struct Crossed: Decodable, Equatable, ApprovalPayload {
        public let covers: Covers
        public let title: Sentence
        public let amounts: Sentence
    }

    public struct SpendsFor: Decodable, Equatable, ApprovalPayload {
        public let covers: Covers
        public let title: Sentence
    }

    public enum Covers: Decodable, Equatable, ApprovalPayload {
        case fonso(id: String?)
        case project(id: String?)
        case workspace(id: String?)
        case signIn
        case everyone
    }
}

// MARK: Requests that are answered with a signature

extension ApprovalWords {
    public struct Signed: Decodable, Equatable, ApprovalPayload {
        public let question: Heading
        public let askerNote: Sentence?
        public let requests: [Request]
        public let lengths: [Sentence?]
        public let lengthsTitle: Sentence?
        public let reach: Sentence?
        public let covers: [Sentence]
        public let lastsLong: Heading?
        public let yes: Sentence?
        /// Why there's no yes.
        public let noYes: [Sentence]
        public let openSettings: Sentence?
        public let permissions: [SignedPermission]
        public let settings: Settings?
        public let install: Install?
        public let vault: Vault?
    }

    public struct Request: Decodable, Equatable, ApprovalPayload {
        public let unreadable: Sentence?
        public let `switch`: Sentence?
        public let destination: Destination?
        public let undoable: Sentence?
        public let why: Sentence?
        public let expects: Sentence?
        public let askedFrom: Sentence?
        public let signsIn: Sentence?
    }

    public struct Destination: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let keyPlace: Sentence?
    }

    public struct SignedPermission: Decodable, Equatable, ApprovalPayload {
        public let rows: [PermissionRow]
        public let computers: Sentence?
        public let lasts: Sentence?
        public let replaces: Sentence?
    }

    public struct PermissionRow: Decodable, Equatable, ApprovalPayload {
        public let holder: Sentence
        public let subject: Sentence
        public let unnamed: Sentence?
        public let resource: Sentence?
        public let effects: [Sentence]
        public let methods: Sentence?
        public let destination: Destination?
        public let signsIn: Sentence?
    }

    public struct Install: Decodable, Equatable, ApprovalPayload {
        public let runsOn: Sentence
        public let version: Sentence
        public let allows: Sentence?
        public let requests: [InstallRequest]
        public let saysItself: Sentence?
        public let source: Sentence?
        public let trial: Sentence?
        public let comparison: Comparison?
        public let capabilities: Sentence?
    }

    public struct InstallRequest: Decodable, Equatable, ApprovalPayload {
        public let subject: Sentence
        public let destination: Destination
        public let methods: Sentence?
        public let lasts: Sentence
    }

    public struct Vault: Decodable, Equatable, ApprovalPayload {
        public let grants: [Sentence]
        public let askedName: Sentence?
        public let lasts: Sentence
    }

    public struct Settings: Decodable, Equatable, ApprovalPayload {
        public let changes: [Change]
        public let exact: Sentence?
        public let safety: Pair<Sentence, Sentence>?
        public let replaces: Sentence?
        public let policies: [Policy]
        public let programsTitle: Sentence?
        public let starts: [Start]
        public let filesTitle: Sentence?
        public let files: [Pair<Sentence, Sentence>]
        public let projectsTitle: Sentence?
        public let effectsTitle: Sentence?
        public let effects: [Sentence]
        public let modules: [Pair<Sentence, [Sentence]>]
        public let rollback: [Rollback]
        public let notShown: Sentence?
    }

    public struct Change: Decodable, Equatable, ApprovalPayload {
        public let module: Sentence?
        public let values: Pair<Value, Value>?
        public let sources: Pair<Sentence, Sentence>?
        public let applies: Sentence?
        public let loosens: Sentence?
    }

    public enum Value: Decodable, Equatable, ApprovalPayload {
        case app(text: Sentence)
        /// The setting's own value, exactly as it is.
        case own(text: String)
    }

    public struct Policy: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let note: Sentence?
        public let entries: [Entry]
        public let programs: Pair<Value, Value>?
    }

    public struct Entry: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence?
        public let before: Value?
        public let after: Value?
    }

    public struct Start: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let note: Sentence?
        public let programs: [Pair<[Value], [Value]>]
    }

    public struct Rollback: Decodable, Equatable, ApprovalPayload {
        public let title: Sentence
        public let approvedThen: Value
        public let onDiskNow: Value
    }

    /// Two things that belong together, such as a value before and after.
    public struct Pair<A: Decodable & Equatable & Sendable, B: Decodable & Equatable & Sendable>: Decodable, Equatable, ApprovalPayload {
        public let first: A
        public let second: B

        public init(from decoder: Decoder) throws {
            var both = try decoder.unkeyedContainer()
            first = try both.decode(A.self)
            second = try both.decode(B.self)
            guard both.isAtEnd else {
                throw DecodingError.dataCorruptedError(in: both, debugDescription: "More than two")
            }
        }
    }
}

extension ApprovalMachine {
    /// What the app knows that isn't a rule of a request: the device, how it checks the person, and the names of what the person has.
    public struct App: Encodable, Equatable, ApprovalPayload {
        public enum Device: String, Encodable, Sendable { case iphone, ipad }
        public enum Check: String, Encodable, Sendable {
            case faceID = "face_id"
            case touchID = "touch_id"
            case screenLock = "screen_lock"
        }

        public var device: Device
        public var check: Check
        /// Each by its id. Where one is missing, a neutral word stands there, and never the id.
        public var computers: [String: String]
        public var fonsos: [String: String]
        public var projects: [String: String]
        public var workspaces: [String: String]
        public var providers: [String: String]
        /// What the vault's list calls a saved key.
        public var saved: [String: String]

        public init(device: Device, check: Check, computers: [String: String] = [:], fonsos: [String: String] = [:],
                    projects: [String: String] = [:], workspaces: [String: String] = [:], providers: [String: String] = [:],
                    saved: [String: String] = [:]) {
            (self.device, self.check, self.computers) = (device, check, computers)
            (self.fonsos, self.projects, self.workspaces, self.providers) = (fonsos, projects, workspaces, providers)
            self.saved = saved
        }
    }
}
