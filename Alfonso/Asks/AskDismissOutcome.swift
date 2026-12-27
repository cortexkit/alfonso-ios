import Foundation
import SubcChatAskSupport

/// What the daemon did with a request to dismiss an ask.
///
/// Dismissal is a mutation on a record the agent that asked may also be
/// changing, so the reply distinguishes outcomes that must be presented
/// differently. Parsed rather than assumed: a refusal arrives as a successful
/// call carrying `ok: false`, so treating any non-throwing reply as a dismissal
/// would report a still-pending ask as cleared.
enum AskDismissOutcome: Equatable {
    /// The ask was pending and is now dismissed.
    case dismissed
    /// Someone answered it first. The answer stands; nothing was dismissed.
    case alreadyAnswered
    /// Already resolved — dismissed, auto-proceeded, or consumed. The end state
    /// the caller wanted is already true.
    case alreadyResolved
    /// The daemon has no such ask under this asker.
    case notFound
    /// A refusal this build does not recognise. Kept verbatim rather than
    /// mapped to a neighbour, so a new code reads as unknown instead of as a
    /// confident wrong answer.
    case refused(code: String)

    /// Whether the ask is settled on the server, however it got there.
    ///
    /// True for every outcome that leaves nothing pending, so a caller can
    /// prune the row without re-deriving that from the specific case.
    var isSettled: Bool {
        switch self {
        case .dismissed, .alreadyAnswered, .alreadyResolved, .notFound: return true
        case .refused: return false
        }
    }

    /// One line for the surface that asked, in the user's terms.
    var presentation: String {
        switch self {
        case .dismissed: return String(localized: .Asks.dismissConfirmed)
        case .alreadyAnswered: return String(localized: .Asks.dismissAlreadyAnswered)
        case .alreadyResolved: return String(localized: .Asks.dismissAlreadyResolved)
        case .notFound: return String(localized: .Asks.dismissGone)
        case let .refused(code): return String(localized: .Asks.dismissFailedCode(code: code))
        }
    }
}

enum AskDismissReplyParser {
    /// Reads the daemon's resolve reply.
    ///
    /// The success arm carries `ok: true`; every refusal carries `ok: false`
    /// with a `code`. A reply with neither is treated as a refusal with an
    /// unknown code rather than as success, because the failure that matters is
    /// telling someone an ask is gone when it is still waiting.
    static func parse(_ raw: Any) -> AskDismissOutcome {
        guard let object = raw as? [String: Any] else { return .refused(code: "unreadable_reply") }
        if let ok = object["ok"] as? Bool, ok { return .dismissed }
        guard let code = object["code"] as? String else { return .refused(code: "unspecified") }
        switch code {
        case "already_answered": return .alreadyAnswered
        case "already_resolved": return .alreadyResolved
        case "not_found": return .notFound
        default: return .refused(code: code)
        }
    }
}
