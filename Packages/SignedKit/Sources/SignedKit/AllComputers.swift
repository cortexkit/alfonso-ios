import Foundation
import SignedCore

/// The shared rules for the phone's computer and updates pages. Keeps readable answers, open rows' release notes and the update round.
/// Calls on a handle must not overlap. The app supplies reachability and decides when to read the pages again.
public final class AllComputers: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let core: OpaquePointer

    public var description: String { "AllComputers" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init() throws(Refusal) {
        let request = try Bridge.encode(Empty())
        let (made, first): (OpaquePointer?, Result<Empty, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_all_computers_new($0, $1, reply) }
        }
        do { _ = try first.get() } catch { rules_all_computers_free(made); throw error }
        guard let made else { throw .unreadableReply }
        core = made
    }

    deinit { rules_all_computers_free(core) }

    /// An unreadable answer leaves the computer's last readable answer in place.
    public func answer(id: String, body: String) throws(Refusal) -> AnswerReading {
        struct Answer: Encodable { let id: String, body: String }
        return try handle(.answer, Answer(id: id, body: body))
    }

    public func forget(_ selection: Forget) throws(Refusal) {
        let _: Empty = try handle(.forget, selection)
    }

    public func notes(body: String) throws(Refusal) -> NotesReading {
        struct Notes: Encodable { let body: String }
        return try handle(.notes, Notes(body: body))
    }

    /// Drops the open rows' notes, not the computers' last answers.
    public func forgetNotes() throws(Refusal) {
        let _: Empty = try handle(.forgetNotes, Empty())
    }

    /// Reads the pages in the app's computer order. For each part, exclude computers that refused to give its notes.
    public func pages(
        languages: [String], computers: [Computer], notesRefused: [String: [String]], roundGoesOn: Bool = false
    ) throws(Refusal) -> Pages {
        struct Question: Encodable {
            let languages: [String], computers: [Computer], notesRefused: [String: [String]], roundGoesOn: Bool
        }
        return try handle(.pages, Question(languages: languages, computers: computers, notesRefused: notesRefused, roundGoesOn: roundGoesOn))
    }

    /// `nil` ticks every computer that can be updated from here at the moment (`planDigest` isn't nil). The others are never ticked.
    public func window(languages: [String], computers: [Computer], ticked: [String]?) throws(Refusal) -> UpdateWindow {
        struct Question: Encodable {
            let languages: [String], computers: [Computer], ticked: [String]?
        }
        return try handle(.window, Question(languages: languages, computers: computers, ticked: ticked))
    }

    /// The base64url-encoded statement to sign. This method neither signs it nor sends it anywhere.
    public func consent(deviceFingerprint: String, issuedAtMs: UInt64, computers: [ConsentRow]) throws(Refusal) -> String {
        struct Question: Encodable {
            let deviceFingerprint: String, issuedAtMs: UInt64, computers: [ConsentRow]
        }
        let reply: ConsentReply = try handle(.consent, Question(
            deviceFingerprint: deviceFingerprint, issuedAtMs: issuedAtMs, computers: computers
        ))
        return reply.statement
    }

    /// What the round remembers after this step, as one text without a name. It can be stored and given to `roundTake`.
    public func roundStep(_ step: RoundStep) throws(Refusal) -> String { try round(step, isTried: false) }

    /// What the round would remember after this step. Nothing changes.
    public func roundWould(_ step: RoundStep) throws(Refusal) -> String { try round(step, isTried: true) }

    private func round(_ step: RoundStep, isTried: Bool) throws(Refusal) -> String {
        struct Question: Encodable { let step: RoundStep, isTried: Bool }
        let reply: RoundStepReply = try handle(.roundStep, Question(step: step, isTried: isTried))
        return reply.memory
    }

    /// Goes on with what a round remembered. False if this version can't read it. Then there's no round.
    public func roundTake(_ memory: String) throws(Refusal) -> Bool {
        struct Question: Encodable { let memory: String }
        let reply: RoundTakeReply = try handle(.roundTake, Question(memory: memory))
        return reply.isTaken
    }

    /// `known` are all computers that are paired, also those that are off. Without one of them, its round is over.
    public func roundStands(languages: [String], known: [Computer], nowMs: Int64) throws(Refusal) -> RoundStand? {
        struct Question: Encodable {
            let languages: [String], known: [Computer], nowMs: Int64
        }
        let reply: RoundStandsReply = try handle(.roundStands, Question(languages: languages, known: known, nowMs: nowMs))
        return reply.round
    }

    public func roundEnd() throws(Refusal) {
        let _: Empty = try handle(.roundEnd, Empty())
    }

    private struct Empty: Codable {}

    private enum RequestKey: String, CodingKey {
        case answer, forget, notes, forgetNotes, pages
        case window, consent, roundStep, roundTake, roundStands, roundEnd
    }

    private struct Request<Payload: Encodable>: Encodable {
        let key: RequestKey, payload: Payload

        func encode(to encoder: any Encoder) throws {
            var value = encoder.container(keyedBy: RequestKey.self)
            try value.encode(payload, forKey: key)
        }
    }

    private func handle<Says: Decodable>(_ key: RequestKey, _ payload: some Encodable) throws(Refusal) -> Says {
        let request = try Bridge.encode(Request(key: key, payload: payload))
        let says: Result<Says, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_all_computers_handle(core, $0, $1, reply) }
        }.1
        return try says.get()
    }

    public enum Forget: Encodable, Equatable, ApprovalPayload {
        case ids([String]), all

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .ids(let ids):
                struct IDs: Encodable { let ids: [String] }
                try IDs(ids: ids).encode(to: encoder)
            case .all:
                var value = encoder.singleValueContainer()
                try value.encode("all")
            }
        }
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let id: String, name: String, main: Bool, reach: Reach
        public let updatesFromHere: FromHere
        public let countsThere: CountsThere
        /// By how much its clock is ahead of the phone's, from its last answer. Nil for an answer that was only kept.
        public let clockAheadMs: Int64?
        /// Whether its last answer was asked for and came since the app was last opened, and since its present connection began. A round waits
        /// for that.
        public let isCurrent: Bool

        public init(
            id: String, name: String, main: Bool, reach: Reach,
            updatesFromHere: FromHere = .notKnown, countsThere: CountsThere = .notKnown, clockAheadMs: Int64? = nil,
            isCurrent: Bool = false
        ) {
            (self.id, self.name, self.main, self.reach) = (id, name, main, reach)
            (self.updatesFromHere, self.countsThere, self.clockAheadMs) = (updatesFromHere, countsThere, clockAheadMs)
            self.isCurrent = isCurrent
        }
    }

    /// Whether what the person confirms on this phone counts on a computer.
    public enum CountsThere: String, Encodable, Equatable, ApprovalPayload {
        case yes, no
        /// Somebody has to allow this phone on the computer itself. It asks that once the confirmation arrives.
        case asksFirst = "asks_first"
        case notKnown = "not_known"
    }

    public enum FromHere: String, Encodable, Equatable, ApprovalPayload {
        case offered
        case switchedOff = "switched_off"
        case tooOld = "too_old"
        case notKnown = "not_known"
    }

    public enum Reach: Encodable, Equatable, ApprovalPayload {
        case connected, off(sinceMs: Int64?), tooOld, refused

        private enum OffKey: String, CodingKey { case off, sinceMs }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .off(let sinceMs):
                var value = encoder.container(keyedBy: OffKey.self)
                var off = value.nestedContainer(keyedBy: OffKey.self, forKey: .off)
                try off.encode(sinceMs, forKey: .sinceMs)
            case .connected: try "connected".encode(to: encoder)
            case .tooOld: try "too_old".encode(to: encoder)
            case .refused: try "refused".encode(to: encoder)
            }
        }
    }

    public struct AnswerReading: Decodable, Equatable, ApprovalPayload {
        public let isReadable: Bool
        public let readAtMs: Int64?
        public let why: String?
    }

    public struct NotesReading: Decodable, Equatable, ApprovalPayload {
        public let isReadable: Bool
        public let part: String?
        public let why: String?
    }
}

extension AllComputers {
    public struct Pages: Decodable, Equatable, ApprovalPayload {
        public let row: UpdatesRow?
        public let computers: [String: ComputerPage]
        public let updates: Updates
    }

    public struct UpdatesRow: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let below: SharedSentence
    }

    public struct ComputerPage: Decodable, Equatable, ApprovalPayload {
        public let brief: Line?
        public let cortexkit: CortexKitRow?
        public let parts: Parts
    }

    public struct CortexKitRow: Decodable, Equatable, ApprovalPayload {
        public let title: String
        public let version: String
        public let below: Line?
    }

    public struct Line: Decodable, Equatable, ApprovalPayload {
        public let tone: Tone
        public let says: SharedSentence
    }

    public enum Tone: Decodable, Equatable, ApprovalPayload {
        case attention, updates, older, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "attention": self = .attention
            case "updates": self = .updates
            case "older": self = .older
            case let word: self = .other(word)
            }
        }
    }

    public struct Parts: Decodable, Equatable, ApprovalPayload {
        public let title: String
        public let on: SharedSentence
        public let line: SharedSentence?
        public let groups: [Group]
    }

    public struct Group: Decodable, Equatable, ApprovalPayload {
        public let heading: SharedSentence?
        public let rows: [PartRow]
    }

    public struct PartRow: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String
        public let version: SharedSentence
        public let isStrong: Bool
        public let needsAttention: Bool
        public let lines: [SharedSentence]
        /// The computer's own English words. Draw separately from the rules' sentences.
        public let quotes: [String]
    }

    public struct Updates: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let computersHeading: SharedSentence
        public let newsHeading: SharedSentence
        public let computers: [ComputerUpdate]
        public let parts: [PartUpdate]
        public let updateButton: UpdateButton?
    }

    public struct UpdateButton: Decodable, Equatable, ApprovalPayload {
        public let says: SharedSentence
        /// `nil` means the button offers to update several computers.
        public let computer: String?
    }

    public struct ComputerUpdate: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: SharedSentence
        public let says: SharedSentence
        public let quote: String?
    }

    public struct PartUpdate: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String
        public let versions: SharedSentence
        public let others: SharedSentence?
        public let comesWith: ComesWith?
        /// The computer to ask for notes, by id.
        public let askNotes: String?
        public let notes: ReleaseNotes?
    }

    public struct ComesWith: Decodable, Equatable, ApprovalPayload {
        public let part: String
        public let says: SharedSentence
    }

    public struct ReleaseNotes: Decodable, Equatable, ApprovalPayload {
        public let versions: [VersionNotes]
        public let older: SharedSentence?
    }

    public struct VersionNotes: Decodable, Equatable, ApprovalPayload {
        public let version: String
        public let publishedAtMs: Int64?
        /// The computer's Markdown, in English. Display the text without links that open or images.
        public let text: String
        public let isCut: Bool
    }
}
