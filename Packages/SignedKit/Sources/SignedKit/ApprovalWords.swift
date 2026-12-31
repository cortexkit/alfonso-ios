import Foundation
import SignedCore

/// The shared words on an approval page. The request's filed texts stay in `ApprovalMachine.Page` even when their translations are available.
public enum ApprovalWords {
    public struct Heading: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let line: SharedSentence?
        /// What VoiceOver says for the title where that is something else.
        public let spoken: SharedSentence?
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let head: Head
        public let state: Heading?
        public let settled: Settled?
        /// What has just happened.
        public let line: SharedSentence?
        /// The app's own question, where the request's own don't stand.
        public let question: Heading?
        /// What a yes would allow and no sentence of the page names. It stands right below the question.
        public let leftOut: LeftOut
        public let end: SharedSentence?
        public let continueUntil: SharedSentence?
        public let silence: SharedSentence?
        public let details: Details
        public let media: Media?
        /// Whose spending limit an ordinary card is about, right below its question.
        public let spendsFor: [SpendsFor]
        public let lookalikes: SharedSentence?
        public let field: Field?
        /// Beside each of the page's sections, in the same order.
        public let sections: [Section]
        public let ticks: Ticks?
        public let toRead: ToRead?
        public let programs: Programs?
        /// It takes the place of the options that are marked with `inFolderChoice`.
        public let folderChoice: FolderChoice?
        /// Beside each of the page's options, in the same order.
        public let options: [Option]
        public let onlyDecline: SharedSentence?
        public let danger: Heading?
        public let signed: Signed?
        public let tryAgain: SharedSentence?
        public let sendAgain: SharedSentence?
        public let openPermissions: SharedSentence?
        public let keyNote: KeyNote?
        /// Translated card text by path, in paragraphs of sentence lines. Nil when the card's words cannot be used as a whole.
        public let card: [String: [[SharedSentence]]]?
    }

    public struct KeyNote: Decodable, Equatable, ApprovalPayload {
        public let note: Heading
        public let openComputer: SharedSentence?
    }

    public struct Head: Decodable, Equatable, ApprovalPayload {
        /// Who asks.
        public let title: SharedSentence
        public let work: SharedSentence?
        /// Where the answer counts.
        public let place: SharedSentence
        /// Where it was asked, if that's another place.
        public let askedOn: SharedSentence?
        /// Which part of CortexKit has filed the request that the head names a Fonso for.
        public let filedBy: SharedSentence?
    }

    public struct Settled: Decodable, Equatable, ApprovalPayload {
        public let at: SharedSentence?
        public let alwaysAllowed: SharedSentence?
        public let replaced: SharedSentence?
        public let openNewer: SharedSentence?
    }

    public struct Details: Decodable, Equatable, ApprovalPayload {
        public let inTheirWords: SharedSentence?
        public let keepsRunning: SharedSentence?
        public let source: SharedSentence?
        public let trial: SharedSentence?
        public let signIn: Heading?
        public let comparison: Comparison?
        public let capabilities: SharedSentence?
    }

    public struct Comparison: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let rows: [SharedSentence?]
        public let rest: SharedSentence
    }

    public struct Field: Decodable, Equatable, ApprovalPayload {
        public let hint: SharedSentence
        /// Who alone can open what's typed.
        public let sealed: SharedSentence
        public let note: SharedSentence?
    }

    public struct Section: Decodable, Equatable, ApprovalPayload {
        public let limit: SharedSentence
        public let missing: SharedSentence?
        /// Why some rows can't be ticked now.
        public let full: SharedSentence?
        /// Beside each of the section's things, in the same order.
        public let rows: [Row]

        public struct Row: Decodable, Equatable, ApprovalPayload {
            public let staysOut: SharedSentence?
            public let more: SharedSentence?
            public let noLongerFollows: SharedSentence?
        }
    }

    public struct Ticks: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence?
        public let reason: SharedSentence?
        public let permissions: [Permission]
    }

    public struct Permission: Decodable, Equatable, ApprovalPayload {
        public let computers: SharedSentence?
        public let replaces: SharedSentence?

        public init(computers: SharedSentence?, replaces: SharedSentence?) { (self.computers, self.replaces) = (computers, replaces) }
    }

    public struct ToRead: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let status: SharedSentence?
        /// Sentences of the service that asks about the text, in the person's language. All of them have to stand above it, each as a
        /// paragraph of its own. The text itself has them in English.
        public let notes: [SharedSentence]
    }

    public struct Programs: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let project: SharedSentence
        public let programs: SharedSentence
        public let worktrees: SharedSentence?
        public let note: SharedSentence?
    }

    public struct Option: Decodable, Equatable, ApprovalPayload {
        /// The button's words, where they aren't the request's own.
        public let title: SharedSentence?
        public let hint: SharedSentence?
        /// Why it can't be tapped.
        public let pale: SharedSentence?
        public let thenATap: SharedSentence?
        public let waits: SharedSentence?
        public let permission: Permission?
        /// The group of folders stands for this option, so it has no button of its own.
        public let inFolderChoice: Bool
    }

    /// Raw text of the request, as it was filed.
    public struct LeftOut: Decodable, Equatable, ApprovalPayload {
        /// Stands above the others whenever one of them is there.
        public let heading: SharedSentence?
        public let command: String?
        public let paths: [String]
        /// The pattern of a lasting yes.
        public let pattern: String?
    }

    /// The path to the file. Which of its folders a lasting yes counts for is the person's choice.
    public struct FolderChoice: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        /// From the start of the path down to the narrowest folder.
        public let parts: [Part]
        public let covers: SharedSentence
        /// The words of the button that answers.
        public let button: SharedSentence
        /// The option that this button answers with.
        public let option: String

        public struct Part: Decodable, Equatable, ApprovalPayload {
            /// The folder's name, whole, with all its spaces.
            public let name: String
            /// The whole path, as it was filed.
            public let folder: String
            /// Missing for a folder that can't be chosen.
            public let option: String?
            public let isChosen: Bool
            /// The chosen folder itself, or one on the way to it.
            public let isOnPath: Bool
        }
    }

    /// What the system's prompt says.
    public struct Prompt: Decodable, Equatable, ApprovalPayload {
        public let title: PromptTitle
        public let line: SharedSentence
    }

    public enum PromptTitle: Decodable, Equatable, ApprovalPayload {
        /// The request's own question as it came, in English.
        case card(text: ApprovalMachine.CardText)
        /// The app's explanation, or the request's question in the person's language.
        case app(text: SharedSentence)
    }
}

// MARK: Generated media

extension ApprovalWords {
    public struct Media: Decodable, Equatable, ApprovalPayload {
        public let kind: SharedSentence
        public let model: Labelled
        public let cost: Labelled
        public let project: Labelled?
        public let askedBy: Labelled
        public let crossedTitle: SharedSentence?
        public let crossed: [Crossed]
        public let mayCostMore: SharedSentence?
        public let onlyThisOne: SharedSentence?
    }

    public struct Labelled: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let value: SharedSentence
    }

    public struct Crossed: Decodable, Equatable, ApprovalPayload {
        public let covers: Covers
        public let title: SharedSentence
        public let amounts: SharedSentence
    }

    public struct SpendsFor: Decodable, Equatable, ApprovalPayload {
        public let covers: Covers
        public let title: SharedSentence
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
        public let askerNote: SharedSentence?
        public let requests: [Request]
        public let lengths: [SharedSentence?]
        public let lengthsTitle: SharedSentence?
        public let reach: SharedSentence?
        public let covers: [SharedSentence]
        public let lastsLong: Heading?
        public let yes: SharedSentence?
        /// Why there's no yes.
        public let noYes: [SharedSentence]
        public let openSettings: SharedSentence?
        public let permissions: [SignedPermission]
        public let settings: Settings?
        public let install: Install?
        public let vault: Vault?
        public let transfer: RecoveryTransfer?
    }

    /// A computer's recovery key for another one. It's there only when all of it can be said.
    public struct RecoveryTransfer: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        /// Who gives it, who gets it, what it opens, and what can't be undone.
        public let rows: [Heading]
    }

    public struct Request: Decodable, Equatable, ApprovalPayload {
        public let unreadable: SharedSentence?
        public let `switch`: SharedSentence?
        public let destination: Destination?
        public let undoable: SharedSentence?
        public let why: SharedSentence?
        public let expects: SharedSentence?
        public let askedFrom: SharedSentence?
        public let signsIn: SharedSentence?
        /// The labels of a program that gets a saved password. They're there only when all of it can be said.
        public let program: RequestProgram?
    }

    public struct RequestProgram: Decodable, Equatable, ApprovalPayload {
        public let path: SharedSentence
        /// The label of the resolved file, when that's another one than the path.
        public let file: SharedSentence
        /// Above the arguments, or the whole line when there are none.
        public let arguments: SharedSentence
        public let folder: SharedSentence
        public let computer: SharedSentence
        public let computerName: SharedSentence
    }

    public struct Destination: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let keyPlace: SharedSentence?
    }

    public struct SignedPermission: Decodable, Equatable, ApprovalPayload {
        public let rows: [PermissionRow]
        public let computers: SharedSentence?
        public let lasts: SharedSentence?
        public let replaces: SharedSentence?
    }

    public struct PermissionRow: Decodable, Equatable, ApprovalPayload {
        public let holder: SharedSentence
        public let subject: SharedSentence
        public let unnamed: SharedSentence?
        public let resource: SharedSentence?
        public let effects: [SharedSentence]
        /// What each ability is, in the order of the effects, in place of its signed English label where the rules are sure to say the same.
        public let abilities: [SharedSentence?]
        public let methods: SharedSentence?
        public let destination: Destination?
        public let signsIn: SharedSentence?
    }

    public struct Install: Decodable, Equatable, ApprovalPayload {
        public let runsOn: SharedSentence
        public let version: SharedSentence
        public let allows: SharedSentence?
        public let requests: [InstallRequest]
        public let saysItself: SharedSentence?
        public let source: SharedSentence?
        public let trial: SharedSentence?
        public let comparison: Comparison?
        public let capabilities: SharedSentence?
    }

    public struct InstallRequest: Decodable, Equatable, ApprovalPayload {
        public let subject: SharedSentence
        public let destination: Destination
        public let methods: SharedSentence?
        public let lasts: SharedSentence
    }

    public struct Vault: Decodable, Equatable, ApprovalPayload {
        public let grants: [SharedSentence]
        public let askedName: SharedSentence?
        public let lasts: SharedSentence
    }

    public struct Settings: Decodable, Equatable, ApprovalPayload {
        public let changes: [Change]
        public let exact: SharedSentence?
        public let safety: Pair<SharedSentence, SharedSentence>?
        public let replaces: SharedSentence?
        public let policies: [Policy]
        public let programsTitle: SharedSentence?
        public let starts: [Start]
        public let filesTitle: SharedSentence?
        public let files: [Pair<SharedSentence, SharedSentence>]
        public let projectsTitle: SharedSentence?
        public let effectsTitle: SharedSentence?
        public let effects: [SharedSentence]
        public let modules: [Pair<SharedSentence, [SharedSentence]>]
        public let rollback: [Rollback]
        public let notShown: SharedSentence?
        /// What the no means where it doesn't put the approved settings back. It stands right above the buttons.
        public let noNote: SharedSentence?
    }

    public struct Change: Decodable, Equatable, ApprovalPayload {
        public let module: SharedSentence?
        /// The setting's name and its values in the person's language, each in place of the computer's own words where the rules know it.
        public let title: SharedSentence?
        public let from: SharedSentence?
        public let to: SharedSentence?
        public let values: Pair<Value, Value>?
        public let sources: Pair<SharedSentence, SharedSentence>?
        public let applies: SharedSentence?
        public let loosens: SharedSentence?
        public let changedBy: ChangedBy?
    }

    public struct ChangedBy: Decodable, Equatable, ApprovalPayload {
        /// One for each of the page's authors, in the same order.
        public let authors: [Author]
        /// That somebody else had a part in it. It has to stand there: the names alone say too much.
        public let others: SharedSentence?
    }

    public struct Author: Decodable, Equatable, ApprovalPayload {
        public let line: SharedSentence
        public let wrote: SharedSentence?
    }

    public enum Value: Decodable, Equatable, ApprovalPayload {
        case app(text: SharedSentence)
        /// The setting's own value, exactly as it is.
        case own(text: String)
    }

    public struct Policy: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let note: SharedSentence?
        public let entries: [Entry]
        public let programs: Pair<Value, Value>?
    }

    public struct Entry: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence?
        public let before: Value?
        public let after: Value?
    }

    public struct Start: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let note: SharedSentence?
        public let programs: [Pair<[Value], [Value]>]
    }

    public struct Rollback: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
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
            /// The button wears the sign of the check, so its words don't name it.
            case sign
        }

        /// The app's languages, the wanted one first.
        public var languages: [String]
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

        public init(languages: [String], device: Device, check: Check, computers: [String: String] = [:], fonsos: [String: String] = [:],
                    projects: [String: String] = [:], workspaces: [String: String] = [:], providers: [String: String] = [:],
                    saved: [String: String] = [:]) {
            (self.languages, self.device, self.check, self.computers) = (languages, device, check, computers)
            (self.fonsos, self.projects, self.workspaces, self.providers) = (fonsos, projects, workspaces, providers)
            self.saved = saved
        }
    }
}
