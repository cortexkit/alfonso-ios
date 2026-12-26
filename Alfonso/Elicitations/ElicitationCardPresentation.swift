import Foundation

/// The words and styles a consent card shows, derived from the record alone so
/// every rule on the card can be tested without rendering it.
enum ElicitationCardPresentation {
    /// How an option button is drawn. Only a known grant is drawn as one.
    enum OptionStyle: Equatable {
        case grant
        case decline
        case neutral
    }

    /// The folded code section's title: "Source (TypeScript)", or "Source"
    /// when the card names no language. Common language ids get their usual
    /// spelling; any other id is shown as served.
    static func sourceTitle(_ code: ElicitationRecord.SourceCode) -> String {
        guard let language = code.language else { return "Source" }
        let names = ["typescript": "TypeScript", "javascript": "JavaScript",
                     "python": "Python", "rust": "Rust", "swift": "Swift", "shell": "Shell"]
        return "Source (\(names[language.lowercased()] ?? language))"
    }

    /// Which module raised the card, as "From Cerebellum", for the card's own
    /// page. The page's top bar already names the agent the card is for, and
    /// whether one of its workers asked, so this line carries only the module.
    /// Nil for a card no agent owns, whose top bar names the module itself, and
    /// nil when the module isn't known: the page then says nothing rather than
    /// guessing a name from the module's raw identifier.
    static func moduleLine(_ record: ElicitationRecord) -> String? {
        guard record.subject.headAgentID != nil || record.askingSession != nil, let name = record.requesterName else { return nil }
        return "From \(name)"
    }

    /// Only a subject stamped as a worker for a named agent provides this byline.
    static func workerLine(_ subject: ElicitationRecord.Subject) -> String? {
        guard subject.viaWorker, subject.agentID?.isEmpty == false else { return nil }
        guard let title = subject.workerTitle, !title.isEmpty, SecretLocalUse.isSingleLineText(title) else {
            return "A worker asked."
        }
        return "A worker asked: ‹\(title)›."
    }

    /// An older computer can restrict an answer to its own console. The phone
    /// cannot satisfy that condition or promise where the card will work.
    static let answerUnavailable = "This request doesn’t accept an answer from this device."

    static func consoleNotice(_ record: ElicitationRecord) -> String? {
        record.isPending && record.atConsole != nil ? answerUnavailable : nil
    }

    /// The prompt may name the computer asking, not the one that would act.
    /// Name the latter separately unless the module byline already names it.
    static func targetComputer(_ record: ElicitationRecord, names: [String], includesModuleByline: Bool) -> String? {
        guard !record.changesEveryComputer else { return nil }
        if includesModuleByline, names.count > 1, AskAsker.moduleTitle(for: record, computerNames: names) != nil { return nil }
        return RecordOpenProblem.name(record.computer, in: names)
    }

    /// Where to find the button that opens a service's sign-in, which only the
    /// computer holding the card can do.
    static func signInPlace(computer: String?) -> String { "Sign in on \(computer ?? "the computer")" }
    static let signInButtonNote = "This card has the button there, in Alfonso."

    /// A card's options as the card shows them: the ordinary choices, then
    /// the danger options, which are drawn apart in a folded danger zone. An
    /// option with an unknown or unreadable group is shown in neither:
    /// Cingulate guarantees every card keeps an ordinary grant and a decline.
    static func optionGroups(
        _ record: ElicitationRecord
    ) -> (regular: [ElicitationRecord.Option], danger: [ElicitationRecord.Option]) {
        (record.options.filter(\.isOrdinary), record.options.filter(\.isDanger))
    }

    static let dangerZoneTitle = "Danger zone"
    static let dangerZoneFooter = "These allow much more than this request asks for."

    static func optionStyle(_ effect: ElicitationEffect) -> OptionStyle {
        switch effect {
        case .grant: return .grant
        case .decline: return .decline
        case .other: return .neutral
        }
    }

    /// The line under an armed option, saying what the next tap does. Worded as
    /// a grant only for a known grant; an unfamiliar effect is not described as
    /// permission being given. A danger grant says once more how broad it is.
    static func armedHint(_ option: ElicitationRecord.Option) -> String {
        guard option.effect.isGrant else { return "Tap again to choose this" }
        return option.isDanger ? "Tap again to allow this much broader access" : "Tap again to allow"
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
            return "Sending your answer…"
        case .gone:
            return "This request is unavailable."
        case .none, .answeredHere, .alreadySettled:
            break
        }
        switch record.state {
        case K.statePending:
            return nil
        case K.stateAnswered:
            let label = (record.isSandboxEscape
                ? record.answeredChoiceID.flatMap { SandboxEscapeCard.Choice(rawValue: $0)?.label }
                : record.answeredOption.map(record.shownLabel)) ?? "a choice this app cannot name"
            switch local {
            case .answeredHere:
                if let allowed = alwaysAllowedLine(record) { return allowed }
                return "You chose: \(label)"
            case .alreadySettled: return "Already answered: \(label)"
            default: return "Answered on another device: \(label)"
            }
        case K.stateExpired:
            return "Expired without an answer"
        case K.stateWithdrawn:
            return record.withdrawnReason == K.withdrawnReasonAccessAdded
                ? "Access added" : "Withdrawn before you answered"
        default:
            return "Closed"
        }
    }

    /// "Always allowed: emails to anna@example.com", after a signed yes to
    /// "Always allow emails to anna@example.com". It names no computer: each
    /// of them says for itself whether the permission counts there.
    private static func alwaysAllowedLine(_ record: ElicitationRecord) -> String? {
        let start = "Always allow "
        guard let option = record.answeredOption, option.carriesPermission, option.label.hasPrefix(start) else { return nil }
        return "Always allowed: \(option.label.dropFirst(start.count))"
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
        ElicitationWireKeys.executionExecuted: "Done",
        ElicitationWireKeys.executionApprovedNotExecuted: "Approved, but it didn't run.",
        ElicitationWireKeys.executionOutcomeUnknown: "Approved; the result is unknown",
    ]

    /// Shown for an outcome a newer daemon reports that this build cannot name,
    /// such as an approval that was refused later and never ran. It must not
    /// read as success, and must not read as still waiting either: the agent
    /// has reported something, and claiming it has not would be the one wrong
    /// answer a reader could act on.
    static let unrecognizedExecutionLine = "Approved. Update the app to see what happened next."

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
            return "Approved, but it didn't run: the Fonso's session ended first."
        case ElicitationWireKeys.executionReasonTargetGone:
            return "Approved, but it didn't run: what it was for is no longer there."
        case ElicitationWireKeys.executionReasonGrantStoreUnavailable:
            return "Approved, but it didn't run: the computer couldn't record the permission."
        case ElicitationWireKeys.executionReasonRefusedAtDispatch:
            return "Approved, but it didn't run: it was refused when it was about to run."
        default:
            return "Approved, but it didn't run."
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
        guard !record.isSecretUse, !record.isManifestBinding, !record.isVaultAccess, !record.isGrantCard,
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
        guard remaining > 0 else { return "Expired" }
        return "Expires in \(countdown(remainingMs: showsSeconds ? remaining : max(60_000, remaining)))"
    }

    /// "Answer within 40 s to continue now", shown only while the asking call is
    /// still blocking and its window has not passed.
    static func blockLine(blockUntilMs: Int64?, nowMs: Int64) -> String? {
        guard let blockUntilMs else { return nil }
        let remaining = blockUntilMs - nowMs
        guard remaining > 0 else { return nil }
        return "Answer within \(countdown(remainingMs: remaining)) to continue now"
    }

    /// A short remaining-time phrase: seconds under a minute, whole minutes
    /// under an hour, hours and minutes beyond. Rounded up, so a window never
    /// reads as shorter than it is.
    static func countdown(remainingMs: Int64) -> String {
        let seconds = max(1, (remainingMs + 999) / 1_000)
        if seconds < 60 { return "\(seconds) s" }
        let minutes = (seconds + 59) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// Characters of a preview shown before the reader expands it.
    static let previewExcerptLimit = 280

    /// The preview as the card first shows it, and whether anything was cut.
    static func previewExcerpt(_ text: String) -> (text: String, truncated: Bool) {
        guard text.count > previewExcerptLimit else { return (text, false) }
        return (String(text.prefix(previewExcerptLimit)) + "…", true)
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
