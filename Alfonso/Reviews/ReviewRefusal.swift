import Foundation
import SubcFed

/// Identifiers decide behaviour without relying on the computer's wording.
enum ReviewRefusal: Codable, Equatable, Sendable {
    case reviewNotFound, noteNotFound, reasonRequired, invalidState
    case invalidSubject, fileUnreadable, diffRangeUnknown, invalidDefault, notParty
    case operatorRouteRequired, invalidCursor
    /// An attachment review named no question and the attachment is on
    /// several. The phone always names the question it opened the attachment
    /// from, so this means a request went out without it.
    case ambiguousAttachmentAsk
    /// The attachment's bytes don't have the checksum the notes were written
    /// on, so nothing was saved.
    case attachmentDigestMismatch
    /// The Fonso is moving to another computer, so nothing of it can be changed
    /// for a few seconds.
    case agentMoving
    /// The Fonso lives on another computer now. This one kept part of the
    /// review but takes no more changes to it.
    case agentMovedAway
    case tooLarge(field: String?, limit: UInt64?)
    case sendIdConflict(operation: String?)
    case other(code: String)

    init(code: String, detail: FedJSONValue? = nil) {
        let members: [String: FedJSONValue]
        if case let .object(object)? = detail { members = object.dictionary } else { members = [:] }
        func text(_ key: String) -> String? {
            if case let .string(value)? = members[key] { return value }
            return nil
        }
        switch code {
        case "review_not_found": self = .reviewNotFound
        case "note_not_found": self = .noteNotFound
        case "reason_required": self = .reasonRequired
        case "invalid_state": self = .invalidState
        case "invalid_subject": self = .invalidSubject
        case "file_unreadable": self = .fileUnreadable
        case "diff_range_unknown": self = .diffRangeUnknown
        case "invalid_default": self = .invalidDefault
        case "not_party": self = .notParty
        case "operator_route_required": self = .operatorRouteRequired
        case "invalid_cursor": self = .invalidCursor
        case "ambiguous_attachment_ask": self = .ambiguousAttachmentAsk
        case "attachment_digest_mismatch": self = .attachmentDigestMismatch
        case "agent_move_frozen": self = .agentMoving
        case "agent_move_released": self = .agentMovedAway
        case "too_large":
            let limit: UInt64?
            if case let .integer(value)? = members["limit"] { limit = value } else { limit = nil }
            self = .tooLarge(field: text("field"), limit: limit)
        case "send_id_conflict": self = .sendIdConflict(operation: text("operation"))
        default: self = .other(code: code)
        }
    }

    /// Whether the review may be on another computer, because its Fonso moved
    /// there. A computer that handed over the whole review answers
    /// `review_not_found`, the same as for a review that never existed.
    var mayHaveMoved: Bool { self == .reviewNotFound || self == .agentMovedAway }
}

struct ReviewCallRefused: LocalizedError {
    let refusal: ReviewRefusal
    let message: String
    var index: ReviewRoundRefusalIndex? = nil
    var errorDescription: String? { message }
}

struct ReviewRoundRefusalIndex: Sendable {
    enum Part: String, Sendable { case notes, replies, states }
    let part: Part
    let index: Int

    init?(_ detail: FedJSONValue?) {
        guard case let .object(fields)? = detail,
              case let .string(part)? = fields.dictionary["part"], let part = Part(rawValue: part),
              case let .integer(value)? = fields.dictionary["index"], let index = Int(exactly: value)
        else { return nil }
        self.part = part
        self.index = index
    }
}

/// Resolve the computer's offset against what was sent, not against the row
/// order in the reader, which may change as the file or the drafts change.
struct ReviewDraftIssue: Codable, Equatable, Sendable {
    enum Item: Codable, Equatable, Sendable {
        case note(String), reply(String), state(String)
    }

    let item: Item
    let refusal: ReviewRefusal

    init?(refusal: ReviewRefusal, at address: ReviewRoundRefusalIndex, in submission: ReviewSubmission) {
        let index = address.index
        switch address.part {
        case .notes:
            guard submission.notes.indices.contains(index) else { return nil }
            item = .note(submission.notes[index].clientNoteId)
        case .replies:
            guard let replies = submission.edits?.replies, replies.indices.contains(index) else { return nil }
            item = .reply(replies[index].id)
        case .states:
            guard let states = submission.edits?.states, states.indices.contains(index) else { return nil }
            item = .state(states[index].note)
        }
        self.refusal = refusal
    }
}
