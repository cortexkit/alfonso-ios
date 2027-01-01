import Foundation
import SignedCore

/// The shared rules for the phone's computer and updates pages. Keeps the last readable answers and open rows' release notes.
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
        languages: [String], computers: [Computer], notesRefused: [String: [String]]
    ) throws(Refusal) -> Pages {
        struct Question: Encodable {
            let languages: [String], computers: [Computer], notesRefused: [String: [String]]
        }
        return try handle(.pages, Question(languages: languages, computers: computers, notesRefused: notesRefused))
    }

    private struct Empty: Codable {}

    private enum RequestKey: String, CodingKey {
        case answer, forget, notes, forgetNotes, pages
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

        public init(id: String, name: String, main: Bool, reach: Reach) {
            (self.id, self.name, self.main, self.reach) = (id, name, main, reach)
        }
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
