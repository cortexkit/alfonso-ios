import Foundation
import SignedCore

/// A Fonso's Mail page. The shared rules decide what it says and what happens next.
/// Carry out each turn's orders once and in sequence. Keep the handle while ``Turn/isChanging`` is true, even if its page is closed.
/// Calls on a handle must not overlap.
public final class MailPage: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let core: OpaquePointer
    private let zone: TimeZone
    public let first: Turn

    public var description: String { "MailPage" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(_ fonso: Fonso, languages: [String], tablet: Bool, now: Date, zone: TimeZone = .current) throws(Refusal) {
        struct Start: Encodable, ApprovalPayload { let fonso: Fonso, languages: [String], tablet: Bool, clock: Clock }
        let request = try Bridge.encode(Start(fonso: fonso, languages: languages, tablet: tablet, clock: Clock(now, zone)))
        let (made, first): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_mail_page_new($0, $1, reply) }
        }
        do { self.first = try first.get() } catch { rules_mail_page_free(made); throw error }
        guard let made else { throw .unreadableReply }
        core = made
        self.zone = zone
    }

    deinit { rules_mail_page_free(core) }

    /// `at` is the clock that nobody can set and that goes on while the phone sleeps, in milliseconds.
    public func handle(_ event: Event, at: UInt64, now: Date) throws(Refusal) -> Turn {
        struct Request: Encodable, ApprovalPayload { let at: UInt64, clock: Clock, event: Event }
        let request = try Bridge.encode(Request(at: at, clock: Clock(now, zone), event: event))
        let turn: Result<Turn, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_mail_page_handle(core, $0, $1, reply) }
        }.1
        return try turn.get()
    }

    /// The paragraphs of “What counts?”, even when Mail is closed.
    public static func help(_ fonso: Fonso, languages: [String]) throws(Refusal) -> [SharedSentence] {
        struct Question: Encodable, ApprovalPayload { let fonso: Fonso, languages: [String] }
        let request = try Bridge.encode(Question(fonso: fonso, languages: languages))
        let says: Result<[SharedSentence], Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_mail_page_help($0, $1, reply) }
        }.1
        return try says.get()
    }

    private struct Clock: Encodable, Sendable {
        struct Turn: Encodable, Sendable { let from: Int64, seconds: Int32 }
        let now: Int64, turns: [Turn]

        init(_ now: Date, _ zone: TimeZone) {
            func turn(_ at: Date) -> Turn {
                Turn(from: Int64((at.timeIntervalSince1970 * 1_000).rounded(.down)), seconds: Int32(zone.secondsFromGMT(for: at)))
            }
            // The rules compare local dates for today and tomorrow, including across a change of offset.
            let first = now - 3 * 86_400
            self.now = turn(now).from
            turns = [turn(first)] + (zone.nextDaylightSavingTimeTransition(after: first).map { [turn($0)] } ?? [])
        }
    }

    public struct Fonso: Encodable, Equatable, ApprovalPayload {
        public let id: String, name: String
        public init(id: String, name: String) { (self.id, self.name) = (id, name) }
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let key: String, name: String, answers: Bool, parts: [Part], signsIn: Bool
        public init(key: String, name: String, answers: Bool, parts: [Part], signsIn: Bool) {
            (self.key, self.name, self.answers, self.parts, self.signsIn) = (key, name, answers, parts, signsIn)
        }
    }

    public struct Part: Encodable, Equatable, ApprovalPayload {
        public let id: String, operations: [String], features: [String]
        public init(id: String, operations: [String], features: [String]) {
            (self.id, self.operations, self.features) = (id, operations, features)
        }
    }

    public enum Answer: Encodable, Equatable, ApprovalPayload {
        case body(text: String)
        case notSent
        case mayHaveArrived
    }

    public enum Changed: Encodable, Equatable, ApprovalPayload {
        case new(number: UInt64)
        case ended(number: UInt64)
    }

    public enum Event: Encodable, ApprovalPayload {
        case computers(computers: [Computer])
        case home(computer: String?)
        case named(agents: [Fonso])
        case standing(computer: String, standing: ApprovalStanding.Standing)
        case kept(text: String?)
        case opened
        case back
        case closed
        case woke
        case online
        case answer(number: UInt64, answer: Answer)
        case changed(watch: Changed)
        case pressed(button: UInt64)
        case picked(address: UInt64)
        case searched(text: String)
        case touching(touches: Bool)
        case addRule(field: Field)
        case removeRule(field: Field)
        case typedFrom(text: String)
        case endedFrom
        case removeFrom(address: String)
        case typedSubject(text: String)
        case sawEnd(boxes: UInt64)
    }

    public enum Field: Codable, Equatable, ApprovalPayload {
        case from, subject, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "from": self = .from
            case "subject": self = .subject
            case let word: self = .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .from: try value.encode("from")
            case .subject: try value.encode("subject")
            case .other(let word): try value.encode(word)
            }
        }
    }
}

extension MailPage {
    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let `do`: [Order]
        public let row: Row
        public let page: Page?
        /// The computer that has to say whether a yes of this phone counts there. Ask it whenever this changes, and when Mail opens.
        public let asks: String?
        public let isChanging: Bool
        public let wakesAt: UInt64?
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public let isShown: Bool
        public let label: SharedSentence
        public let value: SharedSentence?
    }

    public enum Page: Decodable, Equatable, ApprovalPayload {
        case list(List), pick(Pick), rule(Rule), unassign(Unassign), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "list": self = .list(try tag.read())
            case "pick": self = .pick(try tag.read())
            case "rule": self = .rule(try tag.read())
            case "unassign": self = .unassign(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct List: Decodable, Equatable, ApprovalPayload {
        public struct Assigned: Decodable, Equatable, ApprovalPayload {
            public let assignmentID: String
            public let address: SharedSentence
            public let source: Source
            public let lines: [Line]
            public let open: Button
            public let actions: [Button]
        }

        public let title: SharedSentence
        public let told: SharedSentence?
        public let limit: SharedSentence?
        public let reading: SharedSentence?
        public let note: SharedSentence?
        public let full: SharedSentence?
        public let rows: [Assigned]
        public let empty: SharedSentence?
        public let checkAgain: Button?
        public let tryAgain: Button?
        public let assign: Button
    }

    public struct Pick: Decodable, Equatable, ApprovalPayload {
        public struct Address: Decodable, Equatable, ApprovalPayload {
            /// Hand this back as ``Event/picked(address:)``.
            public let number: UInt64
            public let address: SharedSentence
            public let source: Source
            public let line: SharedSentence?
            public let canPick: Bool
        }

        public let title: SharedSentence
        public let query: String
        public let search: SharedSentence
        public let rows: [Address]
        public let noMatch: SharedSentence?
        public let below: [SharedSentence]
        public let connect: Button
        public let addThere: SharedSentence?
    }

    public struct Rule: Decodable, Equatable, ApprovalPayload {
        public struct Limit: Decodable, Equatable, ApprovalPayload {
            public let bold: SharedSentence
            public let text: SharedSentence
        }

        public struct From: Decodable, Equatable, ApprovalPayload {
            public struct Address: Decodable, Equatable, ApprovalPayload {
                /// Hand this back unchanged when taking the sender away. Draw `label` rather than the raw text.
                public let address: String
                public let label: SharedSentence
                public let remove: SharedSentence
            }

            public let addresses: [Address]
            public let typed: String
            public let label: SharedSentence
            public let placeholder: SharedSentence
            public let issue: SharedSentence?
            public let remove: SharedSentence
        }

        public struct Subject: Decodable, Equatable, ApprovalPayload {
            public let typed: String
            public let label: SharedSentence
            public let issue: SharedSentence?
            public let remove: SharedSentence
        }

        public struct Choice: Decodable, Equatable, ApprovalPayload {
            public let field: Field
            public let label: SharedSentence
        }

        public let title: SharedSentence
        public let address: SharedSentence
        public let source: Source
        public let isNew: Bool
        public let notCounted: ApprovalWords.Heading?
        public let status: [Line]
        public let actions: [Button]
        public let movesFrom: SharedSentence?
        public let limit: Limit?
        /// Hand this back as ``Event/sawEnd(boxes:)`` when the end of these boxes comes into view.
        public let boxes: UInt64?
        public let receiving: SharedSentence
        public let whatCounts: Button
        public let edits: Bool
        public let from: From?
        public let subject: Subject?
        public let addRule: SharedSentence?
        public let missing: [Choice]
        public let means: SharedSentence
        public let below: [SharedSentence]
        public let note: SharedSentence?
        public let checkAgain: Button?
        public let main: Button?
        /// What `main` says while the end of the boxes lies below the edge of the screen. Such a press only scrolls on. Nil once the end was seen.
        public let scroll: SharedSentence?
        public let unassign: Button?
    }

    public struct Unassign: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let source: Source
        public let texts: [SharedSentence]
        public let notCounted: ApprovalWords.Heading?
        public let note: SharedSentence?
        public let checkAgain: Button?
        public let unassign: Button?
        public let cancel: Button
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let press: Press
        /// The button that opens an assigned address is the whole row and has no separate label.
        public let label: SharedSentence?
        public let works: Bool
        public let waits: Bool
        public let checks: Bool
        public let spoken: SharedSentence?
    }

    public enum Press: Decodable, Equatable, ApprovalPayload {
        case assignAddress, open, assign, limitAndAssign, move, save, askUnassign, unassign, cancel
        case signIn, connectGmail, openGmail, checked, connectAccount, whatCounts, checkAgain, tryAgain
        /// Draw as a plain button using its label.
        case other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "assign_address": self = .assignAddress
            case "open": self = .open
            case "assign": self = .assign
            case "limit_and_assign": self = .limitAndAssign
            case "move": self = .move
            case "save": self = .save
            case "ask_unassign": self = .askUnassign
            case "unassign": self = .unassign
            case "cancel": self = .cancel
            case "sign_in": self = .signIn
            case "connect_gmail": self = .connectGmail
            case "open_gmail": self = .openGmail
            case "checked": self = .checked
            case "connect_account": self = .connectAccount
            case "what_counts": self = .whatCounts
            case "check_again": self = .checkAgain
            case "try_again": self = .tryAgain
            case let word: self = .other(word)
            }
        }
    }

    public struct Line: Decodable, Equatable, ApprovalPayload {
        public let text: SharedSentence
        public let tone: Tone
    }

    public enum Tone: Decodable, Equatable, ApprovalPayload {
        case quiet, warning, stopped, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "quiet": self = .quiet
            case "warning": self = .warning
            case "stopped": self = .stopped
            case let word: self = .other(word)
            }
        }
    }

    public enum Source: Decodable, Equatable, ApprovalPayload {
        case gmail, appleMail, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "gmail": self = .gmail
            case "apple_mail": self = .appleMail
            case let word: self = .other(word)
            }
        }
    }

    public enum Order: Decodable, Equatable, ApprovalPayload {
        case ask(Ask)
        case watch(Watch)
        case unwatch(number: UInt64)
        case keep(text: String)
        case forget
        case openGmail(address: String)
        case openSignIns(computer: String, credential: String?)
        case openHelp
        case close
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "ask": self = .ask(try tag.read())
            case "watch": self = .watch(try tag.read())
            case "unwatch": self = .unwatch(number: try tag.contents().field("number"))
            case "keep": self = .keep(text: try tag.contents().field("text"))
            case "forget": self = .forget
            case "openGmail": self = .openGmail(address: try tag.contents().field("address"))
            case "openSignIns":
                let fields = try tag.contents()
                self = .openSignIns(computer: try fields.field("computer"), credential: try fields.optional("credential"))
            case "openHelp": self = .openHelp
            case "close": self = .close
            default: self = .other(tag.word)
            }
        }
    }

    public struct Ask: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let computer: String
        public let part: String
        public let operation: String
        public let body: String
        public let checks: Bool
    }

    public struct Watch: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let computer: String
        public let part: String
        public let operation: String
        public let body: String
    }
}
