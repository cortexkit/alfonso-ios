import Foundation

/// The words still used by the approval lists and dedicated card pages.
enum ElicitationCardPresentation {
    /// Only a subject stamped as a worker for a named agent provides this byline.
    static func workerLine(_ subject: ElicitationRecord.Subject) -> String? {
        guard subject.viaWorker, subject.agentID?.isEmpty == false else { return nil }
        guard let title = subject.workerTitle, !title.isEmpty, SecretLocalUse.isSingleLineText(title) else {
            return String(localized: .Elicitations.workerAsked)
        }
        return String(localized: .Elicitations.approvalWorkerTitle(title: title))
    }

    /// An older computer can restrict an answer to its own console. The phone
    /// cannot satisfy that condition or promise where the card will work.
    /// The prompt may name the computer asking, not the one that would act.
    /// Name the latter separately unless the module byline already names it.
    static func targetComputer(_ record: ElicitationRecord, names: [String], includesModuleByline: Bool) -> String? {
        guard !record.changesEveryComputer else { return nil }
        if includesModuleByline, names.count > 1, AskAsker.moduleTitle(for: record, computerNames: names) != nil { return nil }
        return RecordOpenProblem.name(record.computer, in: names)
    }

    /// "If you don't answer: Don't allow" — the default option's label, never
    /// the option id the asking module uses for it. A default naming no offered
    /// option shows nothing rather than a raw id.
    ///
    /// A card that carries the asking module's own sentence (`noAnswer`, such
    /// as "If you don't answer, Basal keeps checking in the background and
    /// changes nothing.") shows that sentence as the whole line, as served:
    /// it replaces the line, so the app adds no words of its own. A module
    /// sends one where an unanswered card does something other than choose
    /// the default option, so the default's label would say the wrong thing.
    static func defaultLine(_ record: ElicitationRecord) -> String? {
        if let noAnswer = record.noAnswer { return noAnswer }
        guard let option = record.defaultOption else { return nil }
        return "If you don't answer: \(record.shownLabel(option))"
    }

    /// How the request ended, or nil while it is still open and untouched.
    static func outcomeLine(_ record: ElicitationRecord, local: ElicitationLocalState) -> String? {
        typealias K = ElicitationWireKeys
        switch local {
        case .settling:
            // The provider may already show the record answered while the reply
            // is on its way; that is this device's own answer, not news.
            return String(localized: .Elicitations.approvalSending)
        case .gone:
            return String(localized: .Elicitations.requestUnavailable)
        case .none, .answeredHere, .alreadySettled:
            break
        }
        switch record.state {
        case K.statePending:
            return nil
        case K.stateAnswered:
            let label = record.answeredOption.map(record.shownLabel) ?? String(localized: .Elicitations.choiceUnnamed)
            switch local {
            case .answeredHere:
                return String(localized: .Elicitations.choiceHere(choice: label))
            case .alreadySettled: return String(localized: .Elicitations.choiceAlready(choice: label))
            default: return String(localized: .Elicitations.choiceElsewhere(choice: label))
            }
        case K.stateExpired:
            return String(localized: .Elicitations.approvalExpiredUnanswered)
        case K.stateWithdrawn:
            return record.withdrawnReason == K.withdrawnReasonAccessAdded
                ? String(localized: .Elicitations.accessAdded) : String(localized: .Elicitations.approvalWithdrawn)
        default:
            return String(localized: .Elicitations.requestClosed)
        }
    }

    /// The outcomes this build can name. Anything else the agent reports is
    /// shown with `unrecognizedExecutionLine`.
    ///
    /// `approved_not_executed` means the approved action didn't run, and
    /// won't. The requester, the program that asked for the approval (such as
    /// Cerebellum), reports what became of an answered card once, when nothing
    /// more will happen. Cingulate, the service on the computer that holds
    /// approval cards, reports it itself, with the reason `session_ended`,
    /// when the session that asked ended without a report; a late report from
    /// the requester then replaces it. So this line claims no retry, the card
    /// stops re-reading (`awaitsExecution`), and `notRunLine` adds the reason
    /// when there is one.
    private static let knownExecutionLines: [String: String] = [
        ElicitationWireKeys.executionExecuted: String(localized: .Elicitations.outcomeDone),
        ElicitationWireKeys.executionApprovedNotExecuted: String(localized: .Elicitations.outcomeNotDone),
        ElicitationWireKeys.executionOutcomeUnknown: String(localized: .Elicitations.outcomeUnknown),
    ]

    /// Shown for an outcome a newer daemon reports that this build cannot name,
    /// such as an approval that was refused later and never ran. It must not
    /// read as success, and must not read as still waiting either: the agent
    /// has reported something, and claiming it has not would be the one wrong
    /// answer a reader could act on.
    static let unrecognizedExecutionLine = String(localized: .Elicitations.outcomeNewer)

    /// What became of an approved request, once the agent reports it. Nil until
    /// it reports anything.
    static func executionLine(_ record: ElicitationRecord) -> String? {
        guard record.state == ElicitationWireKeys.stateAnswered,
              let execution = record.execution, !execution.isEmpty
        else { return nil }
        if execution == ElicitationWireKeys.executionApprovedNotExecuted,
           let reason = record.executionReason {
            return notRunLine(reason: reason)
        }
        return knownExecutionLines[execution] ?? unrecognizedExecutionLine
    }

    /// The line for an approved action that didn't run, when the requester
    /// said why: the card's `executionReason`, a short code such as
    /// `session_ended`. The set of codes is open, so a code this build doesn't
    /// know reads as not run, without a cause.
    static func notRunLine(reason: String) -> String {
        switch reason {
        case ElicitationWireKeys.executionReasonSessionEnded:
            return String(localized: .Elicitations.outcomeSessionEnded)
        case ElicitationWireKeys.executionReasonTargetGone:
            return String(localized: .Elicitations.outcomeTargetGone)
        case ElicitationWireKeys.executionReasonGrantStoreUnavailable:
            return String(localized: .Elicitations.outcomeNotRecorded)
        case ElicitationWireKeys.executionReasonRefusedAtDispatch:
            return String(localized: .Elicitations.outcomeRefused)
        default:
            return String(localized: .Elicitations.outcomeNotDone)
        }
    }

    /// The symbol beside the execution line. A checkmark only for an outcome
    /// known to be done: on anything else it would claim a success nobody
    /// reported.
    static func executionSymbol(_ record: ElicitationRecord) -> String {
        switch record.execution {
        case ElicitationWireKeys.executionExecuted: return "checkmark.seal"
        // An approved action that didn't run won't run later, whether or not
        // a reason was given, so it gets a cross, not a circular retry arrow.
        case ElicitationWireKeys.executionApprovedNotExecuted: return "xmark.circle"
        case ElicitationWireKeys.executionOutcomeUnknown: return "questionmark.circle"
        default: return "info.circle"
        }
    }

    /// Whether the card should keep re-reading after it was answered: until the
    /// agent reports a terminal outcome this build can name. An unrecognized
    /// outcome keeps it re-reading, since it may move on to a known outcome.
    static func awaitsExecution(_ record: ElicitationRecord) -> Bool {
        // Cingulate's secret_use contract defines no execution report to wait
        // for: the outcome is the vault's grant, which the card shows from the
        // vault's own reply.
        // A permission decision is final here. Each computer applies it
        // separately; only Permissions can say where it took effect.
        guard !record.isSecretUse, !record.isVaultAccess, !record.isGrantCard,
              record.state == ElicitationWireKeys.stateAnswered,
              record.answeredOption?.effect.isDecline != true
        else { return false }
        guard let execution = record.execution else { return true }
        return knownExecutionLines[execution] == nil
    }

    /// "Expires in 3 min", or "Expired" once the deadline has passed.
    static func expiryLine(expiresAtMs: Int64?, nowMs: Int64, showsSeconds: Bool = true) -> String? {
        guard let expiresAtMs else { return nil }
        let remaining = expiresAtMs - nowMs
        guard remaining > 0 else { return String(localized: .Elicitations.approvalExpired) }
        let time = countdown(remainingMs: showsSeconds ? remaining : max(60_000, remaining))
        return String(localized: .Elicitations.approvalExpiresIn(time: time))
    }

    /// A short remaining-time phrase: seconds under a minute, whole minutes
    /// under an hour, hours and minutes beyond. Rounded up, so a window never
    /// reads as shorter than it is.
    static func countdown(remainingMs: Int64) -> String {
        let seconds = max(1, (remainingMs + 999) / 1_000)
        if seconds < 60 { return String(localized: .Elicitations.countdownSeconds(count: Int(seconds))) }
        let minutes = (seconds + 59) / 60
        if minutes < 60 { return String(localized: .Elicitations.countdownMinutes(count: Int(minutes))) }
        let hours = minutes / 60
        let rest = minutes % 60
        return String(localized: rest == 0 ? .Elicitations.countdownHours(hours: String(hours))
            : .Elicitations.countdownHoursMinutes(hours: String(hours), minutes: Int(rest)))
    }

    /// The icon for a target, by its kind. An unknown kind gets a generic mark;
    /// the label is always what names it.
    static func targetIcon(kind: String) -> String {
        switch kind {
        case "site": return "globe"
        case "app": return "app.badge"
        case "machine": return "desktopcomputer"
        case "service": return "server.rack"
        default: return "scope"
        }
    }
}
