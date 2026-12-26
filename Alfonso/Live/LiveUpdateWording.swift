import Foundation
import SubcChatAskSupport

/// The words the pipeline uses when a change reaches the reader.
///
/// Kept in one pure place so the reactions are testable without a view, and so
/// every surface that reports a change says the same thing about it. All of it
/// is derived from FETCHED records — never from anything a payload carried.
enum LiveUpdateWording {
    /// The line a gone notice adds when the reader was mid-input and their
    /// typed text was kept rather than discarded.
    static let draftKeptNote = "Your unsent note was kept."
    /// The same, appended to the notice's sentence, which is what VoiceOver
    /// reads.
    static let draftPreservedSuffix = " " + draftKeptNote

    /// Why the ask the reader is looking at is being taken off screen.
    static func goneExplanation(for record: AskRequest?) -> String {
        guard let record else { return "This ask is no longer open." }
        if record.answeredAt != nil { return "This ask was answered elsewhere." }
        if record.canceledAt != nil { return "This ask was withdrawn." }
        if record.autoProceededAt != nil { return "This ask proceeded without an answer." }
        return "This ask is no longer open."
    }

    /// Why the ask the reader was looking at left, in a word or two, for the
    /// notice's first line above the ask's question.
    static func goneHeadline(for record: AskRequest?) -> String {
        guard let record else { return "No longer open" }
        if record.answeredAt != nil { return "Answered elsewhere" }
        if record.canceledAt != nil { return "Withdrawn" }
        if record.autoProceededAt != nil { return "Went ahead without an answer" }
        return "No longer open"
    }

    /// What to say about a change the reader is NOT looking at, or nil when
    /// there is nothing to say.
    ///
    /// An answer needs no notice unless the reader was looking at the ask.
    /// A settle event is also silent when the fetched record is still pending:
    /// the fetched record, not the event, decides what happened.
    static func elsewhereAnnouncement(for record: AskRequest, trigger: LiveEvent?) -> String? {
        if record.isPending {
            switch trigger {
            case .askAppeared: return "New ask waiting."
            case .askThreadAppended: return "New follow-up on an ask."
            case .askResolved, nil: return nil
            }
        }
        if record.answeredAt != nil { return nil }
        if record.canceledAt != nil { return "An ask was withdrawn." }
        if record.autoProceededAt != nil { return "An ask proceeded without an answer." }
        return "An ask is no longer open."
    }

    /// The same news in a word or two, for the notice's first line above the
    /// ask's question. Nil exactly where `elsewhereAnnouncement` is nil.
    static func headline(for record: AskRequest, trigger: LiveEvent?) -> String? {
        if record.isPending {
            switch trigger {
            case .askAppeared: return "New ask"
            case .askThreadAppended: return "New follow-up"
            case .askResolved, nil: return nil
            }
        }
        if record.answeredAt != nil { return nil }
        if record.canceledAt != nil { return "Withdrawn" }
        if record.autoProceededAt != nil { return "Went ahead without an answer" }
        return "No longer open"
    }

    /// An open ask waits on the reader; a settled one is only news.
    static func tone(for record: AskRequest) -> ToastTone {
        record.isPending ? .needsYou : .info
    }
}
