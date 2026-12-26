import Foundation

/// What an ask page says when one of its own reads or actions fails.
///
/// The computer's error text is written for whoever reads its logs: it can
/// name an internal check, a transport stage or an operation, none of which
/// tells the reader what happened to their answer or question. So the page
/// shows only a plain sentence for the kind of failure, never the computer's
/// text or a refusal code.
enum AskPageFailure {
    static let askClosed = "This question is already answered or closed."
    static let checkFailed = "Couldn't check this ask for changes, so it may be out of date."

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

        /// What didn't happen, as the end of a sentence.
        fileprivate var undone: String {
            switch self {
            case .check: "it couldn't be checked"
            case .answerNotRecorded: "your answer wasn't recorded"
            case .dismissal, .dismissalNotRecorded: "this wasn't dismissed"
            case .question: "your question wasn't sent"
            case .parking(.park): "this wasn't parked"
            case .parking(.unpark): "this wasn't unparked"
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
        FonsoMoveWords.mayHaveMoved(fonso, undone: action.undone)
    }

    /// The plain sentence. A call fails in one of three ways: the computer
    /// refused it, which comes with a code; it provably never left the phone;
    /// or the connection dropped after it may have arrived.
    ///
    /// A refusal because the Fonso is moving says so for every change: nothing
    /// was saved, and trying again in a moment works.
    static func sentence(for error: Error, while action: Action, fonso: String? = nil) -> String {
        if case .check = action { return checkFailed }
        if error.isFonsoMoving { return FonsoMoveWords.moving(fonso, undone: action.undone) }
        let refused = error.managementCode != nil && error.storeBusyRetryDelay == nil
        switch action {
        case .check:
            return checkFailed
        case .answerNotRecorded:
            return refused
                ? "The computer refused the answer, so it wasn't recorded."
                : "Your answer didn't reach the computer, so it wasn't recorded. Try again."
        case .dismissal:
            if refused { return "The computer refused the dismissal." }
            switch SendFailureDisposition(error) {
            case .notEnqueued: return "The dismissal wasn't sent: your phone couldn't reach the computer."
            case .unknown: return "The connection dropped, so it's not known whether the ask was dismissed."
            }
        case .dismissalNotRecorded:
            return refused
                ? "The computer refused the dismissal."
                : "The dismissal wasn't sent: your phone couldn't reach the computer."
        case .question:
            if refused { return "The computer refused the question." }
            switch SendFailureDisposition(error) {
            case .notEnqueued: return "Your question wasn't sent: your phone couldn't reach the computer."
            case .unknown: return "The connection dropped, so it's not known whether your question arrived."
            }
        case .parking:
            return error.managementCode == "ask_not_open" ? askClosed : "Couldn't park it"
        }
    }
}
