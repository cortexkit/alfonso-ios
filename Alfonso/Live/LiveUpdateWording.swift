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
    static let draftKeptNote = String(localized: .Live.askNoteKept)
    /// The same, appended to the notice's sentence, which is what VoiceOver
    /// reads.
    static let draftPreservedSuffix = " " + draftKeptNote

    /// Why the ask the reader is looking at is being taken off screen.
    static func goneExplanation(for record: AskRequest?) -> String {
        guard let record else { return String(localized: .Live.cantNotOpen) }
        if record.answeredAt != nil { return String(localized: .Live.askGoneAnswered) }
        if record.canceledAt != nil { return String(localized: .Live.askGoneWithdrawn) }
        if record.autoProceededAt != nil { return String(localized: .Live.askGoneProceeded) }
        return String(localized: .Live.cantNotOpen)
    }

    /// Why the ask the reader was looking at left, in a word or two, for the
    /// notice's first line above the ask's question.
    static func goneHeadline(for record: AskRequest?) -> String {
        guard let record else { return String(localized: .Live.askNoticeNotOpen) }
        if record.answeredAt != nil { return String(localized: .Live.askAnsweredElsewhere) }
        if record.canceledAt != nil { return String(localized: .Live.askNoticeWithdrawn) }
        if record.autoProceededAt != nil { return String(localized: .Live.askNoticeWentAhead) }
        return String(localized: .Live.askNoticeNotOpen)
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
            case .askAppeared: return String(localized: .Live.askNewsWaiting)
            case .askThreadAppended: return String(localized: .Live.askNewsFollowUp)
            case .askResolved, nil: return nil
            }
        }
        if record.answeredAt != nil { return nil }
        if record.canceledAt != nil { return String(localized: .Live.askNewsWithdrawn) }
        if record.autoProceededAt != nil { return String(localized: .Live.askNewsProceeded) }
        return String(localized: .Live.askNewsNotOpen)
    }

    /// The same news in a word or two, for the notice's first line above the
    /// ask's question. Nil exactly where `elsewhereAnnouncement` is nil.
    static func headline(for record: AskRequest, trigger: LiveEvent?) -> String? {
        if record.isPending {
            switch trigger {
            case .askAppeared: return String(localized: .Live.askNoticeNew)
            case .askThreadAppended: return String(localized: .Live.askNoticeFollowUp)
            case .askResolved, nil: return nil
            }
        }
        if record.answeredAt != nil { return nil }
        if record.canceledAt != nil { return String(localized: .Live.askNoticeWithdrawn) }
        if record.autoProceededAt != nil { return String(localized: .Live.askNoticeWentAhead) }
        return String(localized: .Live.askNoticeNotOpen)
    }

    /// An open ask waits on the reader; a settled one is only news.
    static func tone(for record: AskRequest) -> ToastTone {
        record.isPending ? .needsYou : .info
    }
}
