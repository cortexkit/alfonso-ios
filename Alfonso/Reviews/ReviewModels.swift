import Foundation
import SubcChatAskSupport

/// Wire kinds remain distinct from the labels the note sheet presents.
enum ReviewNoteKind: String, Codable, Sendable {
    case comment, question, change, finding

    var title: String {
        switch self {
        case .comment: String(localized: .Reviews.noteComment)
        case .question: String(localized: .Reviews.noteAsk)
        case .change: String(localized: .Reviews.noteChange)
        case .finding: String(localized: .Reviews.noteFinding)
        }
    }
}

enum ReviewNoteState: String, Codable, Sendable {
    case open, done
    case wontFix = "wont_fix"
}

struct ReviewAuthor: Codable, Equatable, Sendable {
    let kind: String
    let id: String?
}

/// Production times are milliseconds; published vectors replace them with opaque markers.
enum ReviewTime: Codable, Equatable, Sendable {
    case milliseconds(Int64)
    case marker(String)

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int64.self) { self = .milliseconds(number) }
        else { self = .marker(try value.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case let .milliseconds(number): try value.encode(number)
        case let .marker(text): try value.encode(text)
        }
    }

    func isOlder(than other: Self) -> Bool {
        if case let .milliseconds(lhs) = self, case let .milliseconds(rhs) = other { return lhs < rhs }
        return false
    }
}

struct ReviewDiffAnchor: Codable, Equatable, Sendable {
    enum Side: String, Codable, Sendable { case old, new }
    let path: String
    let side: Side
    let startLine: Int
    let endLine: Int
    let exact: String
}

/// Prefrontal stores anchors opaquely. Keep unknown members, including snake_case,
/// while exposing the reader's two supported anchor shapes without changing bytes or lines.
struct ReviewAnchor: Codable, Equatable, Sendable {
    let value: JSONValue

    init(file: MarkdownAnchor) throws {
        value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(file))
    }

    init(diff: ReviewDiffAnchor) throws {
        value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(diff))
    }

    var file: MarkdownAnchor? { decode(MarkdownAnchor.self) }
    var diff: ReviewDiffAnchor? { decode(ReviewDiffAnchor.self) }

    private func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    init(from decoder: any Decoder) throws { value = try JSONValue(from: decoder) }
    func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
}

struct ReviewSubject: Codable, Equatable, Sendable {
    /// `artifact` is an attachment or other artifact under review.
    enum Kind: String, Codable, Sendable { case file, diff, artifact }
    let kind: Kind
    var computer: String? = nil
    var path: String? = nil
    var sha256: String? = nil
    var repository: String? = nil
    var base: String? = nil
    var head: String? = nil
    var files: [ReviewFileConfidence]? = nil
    /// An artifact subject's artifact id.
    var artifact: String? = nil
    /// The ask an attached artifact came with, when it came with one. This is
    /// not a review request: that is the review's own `askId`.
    var ask: String? = nil

    static func file(path: String, sha256: String) -> Self {
        Self(kind: .file, path: path, sha256: sha256)
    }

    static func diff(repository: String, base: String, head: String, files: [ReviewFileConfidence]) -> Self {
        Self(kind: .diff, repository: repository, base: base, head: head, files: files)
    }

    /// A stored attachment on a question, at the version with `sha256`.
    /// `ask` is the question the reader opened it from: one artifact can be
    /// attached to several questions, and each has its own review.
    static func artifact(_ artifact: String, sha256: String, ask: String) -> Self {
        Self(kind: .artifact, sha256: sha256, artifact: artifact, ask: ask)
    }
}

enum ReviewConfidence: String, Codable, Sendable { case low, medium, high }

struct ReviewFileConfidence: Codable, Equatable, Sendable {
    let path: String
    let confidence: ReviewConfidence
    let reason: String
}

struct ReviewReply: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let author: ReviewAuthor
    let text: String
    let createdAtMs: ReviewTime
    var sendId: String? = nil
}

struct ReviewNote: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let clientNoteId: String?
    let round: Int
    let author: ReviewAuthor
    let kind: ReviewNoteKind
    let anchor: ReviewAnchor?
    let text: String
    let replacement: String?
    let severity: String?
    let attachments: [String]
    var state: ReviewNoteState
    var reason: String?
    var stateBy: ReviewAuthor?
    var stateAtMs: ReviewTime?
    let createdAtMs: ReviewTime
    var replies: [ReviewReply]
}

struct ReviewDelivery: Codable, Equatable, Sendable {
    let state: String
    var reason: String? = nil
    var harness: String? = nil
}

struct ReviewRound: Codable, Equatable, Sendable {
    let number: Int
    let version: String
    let sender: ReviewAuthor
    let createdAtMs: ReviewTime
    let sendId: String
    let hasSnapshot: Bool
    let delivery: ReviewDelivery?
    /// The copy prefrontal kept of the reviewed bytes, or why it kept none. Prefrontal instances
    /// from before review history send none.
    var snapshot: ReviewSnapshot? = nil
}

/// Prefrontal's record of the copy it kept of a round's document. `state` and
/// `reason` stay open strings, so a state or reason this app doesn't know
/// decodes rather than failing the whole review; `copy` reads them.
struct ReviewSnapshot: Codable, Equatable, Sendable {
    let state: String
    var artifactId: String? = nil
    var sha256: String? = nil
    /// The document's size in bytes. Nil when it's absent, null or not a whole
    /// number, as in prefrontal's published samples for a diff's copy, whose size
    /// they replace with a marker.
    var sizeBytes: Int? = nil
    var reason: String? = nil

    init(state: String, artifactId: String? = nil, sha256: String? = nil, sizeBytes: Int? = nil, reason: String? = nil) {
        self.state = state
        self.artifactId = artifactId
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case state, artifactId, sha256, sizeBytes, reason }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(String.self, forKey: .state)
        artifactId = try? container.decodeIfPresent(String.self, forKey: .artifactId)
        sha256 = try? container.decodeIfPresent(String.self, forKey: .sha256)
        sizeBytes = try? container.decodeIfPresent(Int.self, forKey: .sizeBytes)
        reason = try? container.decodeIfPresent(String.self, forKey: .reason)
    }

    /// What the record says, with anything unknown read cautiously: a state
    /// this app doesn't know means no copy, a reason it doesn't know means the
    /// copy is unavailable for that unnamed reason, and a stored copy missing
    /// its id, checksum or size is no copy the phone could read.
    var copy: ReviewSnapshotCopy {
        switch state {
        case "stored":
            guard let artifactId, !artifactId.isEmpty, let sha256, let sizeBytes, sizeBytes >= 0 else { return .none }
            return .stored(artifactId: artifactId, sha256: sha256, sizeBytes: sizeBytes)
        case "too_large": return .tooLarge(sizeBytes: sizeBytes)
        case "unavailable": return .unavailable(ReviewSnapshotCopy.Reason(wire: reason))
        default: return .none
        }
    }
}

/// What prefrontal recorded about a copy of a version of a reviewed document. A
/// stored copy can still fail its checks when it's read.
enum ReviewSnapshotCopy: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        /// The computer couldn't read the file when the round came in.
        case fileUnreadable
        /// The document is on another computer than the one keeping the review.
        case remoteComputer
        /// The file on disk no longer matched the version the round named.
        case versionMismatch
        /// The round is older than prefrontal's copies.
        case notCaptured
        /// A reason this app doesn't know, or none.
        case other(String?)

        init(wire: String?) {
            switch wire {
            case "file_unreadable": self = .fileUnreadable
            case "remote_computer": self = .remoteComputer
            case "version_mismatch": self = .versionMismatch
            case "not_captured": self = .notCaptured
            default: self = .other(wire)
            }
        }
    }

    /// Prefrontal kept the bytes as the artifact `artifactId`.
    case stored(artifactId: String, sha256: String, sizeBytes: Int)
    /// The document was over prefrontal's size cap, so nothing was kept.
    case tooLarge(sizeBytes: Int?)
    case unavailable(Reason)
    /// No record, or one this app can't read.
    case none
}

struct DocumentReview: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let agentId: String
    let askId: String?
    var subject: ReviewSubject
    let openedBy: ReviewAuthor
    let createdAtMs: ReviewTime
    var updatedAtMs: ReviewTime
    var rounds: [ReviewRound]
    var notes: [ReviewNote]
}

struct ReviewSummary: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let agentId: String
    let askId: String?
    let subject: ReviewSubject
    let createdAtMs: ReviewTime
    let updatedAtMs: ReviewTime
    let rounds: Int
    let notes: Int
    let openNotes: Int
    /// Prefrontal's short name for the subject, such as a file's last path
    /// component. Older prefrontal instances don't send it.
    var title: String? = nil
    /// How many replies the agent wrote, across every round.
    var agentReplies: Int? = nil
    /// When the agent last replied, across every round; nil before its first
    /// reply and from prefrontal instances that don't send it.
    var lastAgentReplyAtMs: ReviewTime? = nil
}

struct ReviewRoundReceipt: Codable, Equatable, Sendable {
    struct Reply: Codable, Equatable, Sendable {
        let note: String
        let reply: String
    }

    let review: DocumentReview
    let round: Int?
    let clientNoteIds: [String: String]
    let replayed: Bool
    var noteIds: [String]? = nil
    var replies: [Reply]? = nil
    var states: [ReviewRoundRequest.State]? = nil
}

struct ReviewDiffPage: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        let path: String
        let oldPath: String?
        let status: String
        let confidence: ReviewConfidence?
        let reason: String?
        let hunks: String
    }

    let review: String
    let round: Int
    let repository: String
    let base: String
    let head: String
    let fileCount: Int
    /// Prefrontal's snapshot order is least confident first; never re-sort a page locally.
    let files: [File]
    let nextFileCursor: String?
}

struct ReviewWatchPage: Codable, Equatable, Sendable {
    struct Event: Codable, Equatable, Sendable {
        let kind: String
        let atMs: ReviewTime
        let body: JSONValue
    }
    let review: String
    let cursor: String
    let events: [Event]
    let more: Bool
}

/// Optional text distinguishes an omitted change body from an intentionally empty one.
struct ReviewNoteDraft: Codable, Equatable, Sendable, Identifiable {
    var clientNoteId: String = UUID().uuidString
    var kind: ReviewNoteKind
    var anchor: ReviewAnchor? = nil
    var text: String? = nil
    var replacement: String? = nil
    var attachments: [String]? = nil
    var id: String { clientNoteId }

    /// Whether the note says nothing. One is kept when its words are deleted,
    /// or only its kind was chosen, and the sheet is then swiped away rather
    /// than closed with Done. A suggested change always says something: with
    /// no new wording it suggests deleting the passage.
    var isEmpty: Bool {
        kind != .change && (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
