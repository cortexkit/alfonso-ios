import Foundation

/// What an ask page says when one of its own reads or actions fails.
///
/// The computer's error text is written for whoever reads its logs: it can
/// name an internal check, a transport stage or an operation, none of which
/// tells the reader what happened to their answer or question. So the page
/// shows only a plain sentence for the kind of failure, never the computer's
/// text or a refusal code.
enum AskPageFailure {
    static let askClosed = String(localized: .Asks.checkAskClosed)
    static let checkFailed = String(localized: .Asks.checkAskFailed)

    /// What the reader was doing when the call failed.
    enum Action {
        /// Checking an opened ask for a newer version.
        case check
        /// Answering, when the answer is known not to be recorded: the
        /// transport proved it never reached the computer, the computer
        /// refused it, or the computer still lists the ask as unanswered once
        /// nothing more can land.
        case answerNotRecorded
        /// Dismissing the ask.
        case dismissal
        /// Dismissing, when the dismissal is known not to be recorded: the
        /// computer refused it, the transport proved it never reached the
        /// computer, or the transport settled it for good while the computer
        /// still lists the ask.
        case dismissalNotRecorded
        /// Asking the agent a clarifying question.
        case question
        /// Parking the ask for later, or taking it back.
        case parking(AskParkingChange)
        /// Opening a closed question again, as it was or parked.
        case openingAgain(AskOpenAgainChange)

        /// A separate sentence after the explanation that the Fonso may have moved.
        fileprivate var notDone: LocalizedStringResource {
            switch self {
            case .check: .Asks.askMoveNotChecked
            case .answerNotRecorded: .Asks.askMoveNotAnswered
            case .dismissal, .dismissalNotRecorded: .Asks.askMoveNotDismissed
            case .question: .Asks.askMoveNotAsked
            case .parking(.park): .Asks.askMoveNotParked
            case .parking(.unpark): .Asks.askMoveNotUnparked
            case .openingAgain(.open): .Asks.againMoveNotOpened
            case .openingAgain(.park): .Asks.askMoveNotParked
            }
        }

        fileprivate func moving(fonso: String?) -> LocalizedStringResource {
            switch self {
            case .check: .Asks.askMovingNotChecked(name: fonso)
            case .answerNotRecorded: .Asks.askMovingNotAnswered(name: fonso)
            case .dismissal, .dismissalNotRecorded: .Asks.askMovingNotDismissed(name: fonso)
            case .question: .Asks.askMovingNotAsked(name: fonso)
            case .parking(.park): .Asks.askMovingNotParked(name: fonso)
            case .parking(.unpark): .Asks.askMovingNotUnparked(name: fonso)
            case .openingAgain(.open): .Asks.againMoving(name: fonso)
            case .openingAgain(.park): .Asks.askMovingNotParked(name: fonso)
            }
        }
    }

    /// Cancelled work and busy reads keep the page's current status. A lost
    /// decision later proved unrecorded still says the person can submit again.
    /// `fonso` is the name of the Fonso that asked, when the phone knows it.
    static func status(for error: Error, while action: Action, fonso: String? = nil) -> AskListViewModel.Status? {
        if case .check = action, error.storeBusyRetryDelay != nil { return nil }
        guard !error.isCancellation else { return nil }
        return .failed(sentence(for: error, while: action, fonso: fonso))
    }

    /// The question isn't where the phone knew it, and a computer that may
    /// have it now couldn't be read. That says neither that the question is
    /// gone nor that it's closed.
    static func mayHaveMoved(while action: Action, fonso: String?) -> String {
        let name = fonso.flatMap { $0.isEmpty ? nil : $0 }
        return String(localized: .Asks.askMayHaveMoved(name: name)) + " " + String(localized: action.notDone)
    }

    /// The plain sentence. A call fails in one of three ways: the computer
    /// refused it, which comes with a code; it provably never left the phone;
    /// or the connection dropped after it may have arrived.
    ///
    /// A refusal because the Fonso is moving says so for every change: nothing
    /// was saved, and trying again in a moment works.
    static func sentence(for error: Error, while action: Action, fonso: String? = nil) -> String {
        if case .check = action { return checkFailed }
        if error.isFonsoMoving { return String(localized: action.moving(fonso: fonso.flatMap { $0.isEmpty ? nil : $0 })) }
        let refused = error.managementCode != nil && error.storeBusyRetryDelay == nil
        switch action {
        case .check:
            return checkFailed
        case .answerNotRecorded:
            return refused
                ? String(localized: .Asks.notDoneAnswerRefused)
                : String(localized: .Asks.notDoneAnswerUnreachable)
        case .dismissal:
            if refused { return String(localized: .Asks.notDoneDismissRefused) }
            switch SendFailureDisposition(error) {
            case .notEnqueued: return String(localized: .Asks.notDoneDismissUnreachable)
            case .unknown: return String(localized: .Asks.settlingDismiss)
            }
        case .dismissalNotRecorded:
            return refused
                ? String(localized: .Asks.notDoneDismissRefused)
                : String(localized: .Asks.notDoneDismissUnreachable)
        case .question:
            if refused { return String(localized: .Asks.notDoneQuestionRefused) }
            switch SendFailureDisposition(error) {
            case .notEnqueued: return String(localized: .Asks.notDoneQuestionUnreachable)
            case .unknown: return String(localized: .Asks.settlingQuestion)
            }
        case let .parking(change):
            if error.managementCode == "ask_not_open" { return askClosed }
            return if case .unpark = change { String(localized: .Asks.notDoneUnpark) } else { String(localized: .Asks.notDonePark) }
        case .openingAgain(.open): return String(localized: .Asks.againNotDone)
        case .openingAgain(.park): return String(localized: .Asks.notDonePark)
        }
    }
}
