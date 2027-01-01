import Foundation
import SignedKit

extension TranscriptLastRun.RunError {
    /// The line of a message or reply that ended at a spending limit instead of waiting for room, or because the person didn't allow its cost.
    /// Nil for another error, and for a reason that this app doesn't know: then nothing is claimed about a limit.
    fileprivate var endedAtSpendingLimit: String? {
        guard providerCode == "spend_limit_reached", let limit = detail?.limit else { return nil }
        let wasSent = nothingRan != true
        return switch limit.reason {
        case nil, "limit_reached": String(localized: wasSent ? .Chat.replyLimit : .Chat.replyNotSentLimit)
        // The person chose that paid work stops while another computer's spending can't be read.
        case "totals_unsynced": String(localized: wasSent ? .Chat.replyLimitUnseen : .Chat.replyNotSentUnseen)
        case "declined": String(localized: wasSent ? .Chat.replyCostDeclined : .Chat.replyNotSentDeclined)
        default: nil
        }
    }
}

/// What the line under a reply says about how the reply ended or what it waits for.
extension TranscriptLastRun {
    // "permanent" says only that retrying won't help, not who stopped the run: the
    // runner or the host can end a run that way too. So the chat says "The model's
    // provider refused the request." only for these codes, which name a refusal or
    // cut-off by the provider. A permanent error that names no code gets the plain
    // line, because nothing says the provider stopped it.
    private static let providerStoppedRequestCodes: Set<String> = [
        "provider_error", "cyber_policy", "bio_policy", "misalignment_policy_violation", "content_filter",
        "access_terminated_error", "output_ceiling", "response_deadline", "context_overflow",
    ]

    /// Today only the time, on another day its day, too.
    static func accountTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let values = SentenceValues(now: now, locale: locale, calendar: calendar)
        return calendar.isDate(date, inSameDayAs: now) ? values.time(date) : values.dayAndTime(date, year: .always)
    }

    private static let scopeEndedText = String(localized: .Chat.replyConnectionEnded)

    /// The line drawn under the last message when this outcome is worth showing.
    ///
    /// Only claim what the state and reason establish; a waiting reply has not
    /// necessarily stopped. Provider error messages are never displayed here.
    var reportingText: String? { reportingText() }

    func reportingText(
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
        retryNow: Date? = nil, computerName: String? = nil
    ) -> String? {
        guard isWorthReporting else { return nil }
        if let retryWait { return retryWait.text(elapsedMs: retryWaitElapsed(at: retryNow ?? now)) }
        if (state == "active" || state == "paused"), let awaits {
            return waitingText(awaits, now: now, calendar: calendar, locale: locale, computerName: computerName)
                .map { $0 + givingUp(awaits, now: now, calendar: calendar, locale: locale) }
        }
        switch state {
        case "cancelled":
            return self == .stoppedPart ? String(localized: .Chat.replyYouStopped) : String(localized: .Chat.replyStoppedEarly)
        case "interrupted":
            switch reason {
            case "runner_crash": return String(localized: .Chat.replyRunnerRestarted)
            // Older computers ended a turn this way for the same cause that the error `scope_ended` names.
            case "scope_ended", "scope_not_live", "scope_parent_ended": return Self.scopeEndedText
            default: return String(localized: .Chat.replyInterrupted)
            }
        case "max_steps": return String(localized: .Chat.replyStepLimit)
        case "context_ceiling": return String(localized: .Chat.replyContextFull)
        case "paused":
            if let check = SpendingCheck(code: reason) { return check.waiting }
            if reason == "spend_limit" { return spendLimitText(now: now, calendar: calendar, locale: locale) }
            if reason == "account_limit" {
                guard let resumeNotBeforeMs else { return String(localized: .Chat.pausedAccount) }
                let time = Self.accountTime(Date(timeIntervalSince1970: Double(resumeNotBeforeMs) / 1000),
                                                   now: now, calendar: calendar, locale: locale)
                // The time is when the runner asks again, which can be well
                // before the account's own reset, so it is never worded as one.
                return String(localized: .Chat.pausedAccountAgain(time: time))
            }
            return reason == "auth_required"
                ? String(localized: .Chat.waitSignInTheProvider)
                : String(localized: .Chat.waitRunnerRestart)
        case "active":
            return reason == "compaction_wait"
                ? String(localized: .Chat.waitMakingRoom)
                : String(localized: .Chat.waitForRoom)
        case "error", "failed":
            if let refused = error?.refusedEffort() { return refused }
            if let check = SpendingCheck(code: error?.providerCode) { return check.stoppedReply }
            if let ended = error?.endedAtSpendingLimit { return ended }
            switch error?.providerCode {
            case "output_limit": return String(localized: .Chat.replyOutputLimits)
            case "tool_loop": return String(localized: .Chat.replyLoop)
            // The model's working-time limit ran out mid-reply. The limit belongs to
            // the model and isn't in the reply, so the line names no duration.
            case "reasoning_deadline": return String(localized: .Chat.replyModelTime)
            // CortexKit's own permission to use tools ended and didn't come back within a minute. A new message starts a new
            // turn.
            case "scope_ended": return Self.scopeEndedText
            case "media_limit_exceeded": return String(localized: .Chat.replyAttachmentLimit)
            case "billing_exhausted", "insufficient_quota": return String(localized: .Chat.replyNoCredit)
            case "account_limit_exhausted":
                return accountLimitReset?.text(now: now, calendar: calendar, locale: locale) ?? accountLimitSentence
            case "concurrency_full":
                let sentence = String(localized: .Chat.replyAccountBusy)
                guard let reset = error?.resetsAtMs else { return sentence }
                let time = Self.accountTime(Date(timeIntervalSince1970: Double(reset) / 1000),
                                                   now: now, calendar: calendar, locale: locale)
                return "\(sentence) \(String(localized: .Chat.replyCheckedAgain(time: time)))"
            case "account_selection_refused": return String(localized: .Chat.replyNoAccountYet)
            case ModelListProblem.code:
                // An unknown cause goes on to the general sentence below.
                if let problem = ModelListProblem(cause: error?.cause) {
                    return problem.stoppedReply(computerName: computerName)
                }
            case SpendingChanged.runnerCode where error?.cause == SpendingChanged.cause: return SpendingChanged.stoppedReply
            // The turn had begun, so this says nothing about the message itself.
            case MessageNotChecked.runnerCode: return MessageNotChecked.stoppedReply
            case "account_selection_final": return String(localized: .Chat.replyNoAccount)
            // Something was reached whose certificate didn't hold, so nothing was sent.
            case "tls_untrusted":
                return String(localized: .Chat.replyNotTrusted)
            case "tls_expired":
                return String(localized: .Chat.replyCertificateExpired)
            case "tls_wrong_host":
                return String(localized: .Chat.replyWrongHost)
            // The keys for the model's provider are in the vault, so nothing was asked.
            case "credential_vault_unavailable":
                return String(localized: .Chat.replyVaultLate(computer: computerName))
            // The computer's own proxy stopped it, so the provider never heard of it.
            case "proxy_unreachable":
                return String(localized: .Chat.replyProxySilent)
            case "proxy_refused":
                return String(localized: .Chat.replyProxyRefused)
            case "proxy_wants_sign_in":
                return String(localized: .Chat.replyProxySignIn)
            default: break
            }
            switch error?.class {
            case "transient": return String(localized: .Chat.replyTemporary)
            case "auth_required" where error?.cause == "key_refused":
                return String(localized: .Chat.replyKeyRefused(computer: computerName))
            case "auth_required": return String(localized: .Chat.replySignIn)
            case "provider_unavailable":
                guard let reset = error?.resetsAtMs.map({ Date(timeIntervalSince1970: Double($0) / 1000) }),
                      reset > now else {
                    return String(localized: .Chat.replyProviderAway)
                }
                let values = SentenceValues(now: now, locale: locale, calendar: calendar)
                let time = values.time(reset)
                let words: LocalizedStringResource
                if calendar.isDate(reset, inSameDayAs: now) {
                    words = .Chat.replyProviderUntil(time: time)
                } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                          calendar.isDate(reset, inSameDayAs: tomorrow) {
                    words = .Chat.replyProviderTomorrow(time: time)
                } else {
                    words = .Chat.replyProviderDay(day: values.day(reset, month: .abbreviated, year: .always), time: time)
                }
                return String(localized: words)
            case "context_overflow": return String(localized: .Chat.replyTooBig)
            case "compaction": return String(localized: .Chat.replyNoRoom)
            case "permanent" where error?.providerCode.map(Self.providerStoppedRequestCodes.contains) ?? false:
                return String(localized: .Chat.replyRefused)
            default: return String(localized: .Chat.replyError)
            }
        default: return String(localized: .Chat.replyEndedEarly)
        }
    }

    /// " It gives up at 14:20." for a runner's wait that ends at a deadline
    /// still ahead. A search for an account, a person's wait and the retry
    /// countdown name no such end.
    private func givingUp(_ awaits: Awaits, now: Date, calendar: Calendar, locale: Locale) -> String {
        let searches = ["account_free", "quota_reading", "routing_hold", "account_selection_unavailable"]
        guard awaits.party == "runner", !searches.contains(awaits.reason ?? ""), SpendingCheck(code: awaits.reason) == nil,
              let deadline = awaits.deadlineMs.map({ Date(timeIntervalSince1970: Double($0) / 1000) }), deadline > now
        else { return "" }
        let time = Self.accountTime(deadline, now: now, calendar: calendar, locale: locale)
        return " \(String(localized: .Chat.waitGivesUp(time: time)))"
    }

    /// Whether the line under the chat's last message says that this open run waits: for a limit, the person, a restart, the network, or
    /// somebody whom this app doesn't know. "Working" right below such a line would be untrue, for hours or days.
    ///
    /// Two lines say what is being done, and there the work goes on: a short retry and a chat that is being summarized. A pause without a line
    /// doesn't count either, because then nothing would tell why the chat is busy. The rule is the shared one (`LastRun::waits` in
    /// alfonso-rules).
    var waits: Bool {
        guard state == "active" || state == "paused", retryWait == nil else { return false }
        if [reason, awaits?.reason].contains(where: { $0 == "spend_limit" || SpendingCheck(code: $0) != nil }) { return true }
        let isPausedWithLine = state == "paused" && ["account_limit", "auth_required", "restart"].contains(reason ?? "")
        guard let awaits else { return isPausedWithLine }
        return switch awaits.party {
        case "nobody": isPausedWithLine
        case "runner": !["tool_held", "compaction_wait", "context_ceiling_wait"].contains(awaits.reason ?? "")
        default: true
        }
    }

    private func tryingAgain(_ sentence: String, at time: String?) -> String {
        time.map { "\(sentence) \(String(localized: .Chat.waitTryingAgain(time: $0)))" } ?? sentence
    }

    func waitingText(
        _ awaits: Awaits, now: Date, calendar: Calendar = .current, locale: Locale = .current, computerName: String?
    ) -> String? {
        let time = awaits.nextMs.flatMap { milliseconds -> String? in
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            guard date > now else { return nil }
            return Self.accountTime(date, now: now, calendar: calendar, locale: locale)
        }
        if awaits.party == "person" {
            switch awaits.person?.action {
            case "sign_in" where awaits.person?.cause == "key_refused":
                return String(localized: .Chat.waitNewKey(computer: computerName))
            case "sign_in":
                let on = awaits.person?.on?.trimmingCharacters(in: .whitespacesAndNewlines)
                return String(localized: .Chat.waitSignIn(account: on.flatMap { $0.isEmpty ? nil : $0 }))
            case "approve": return String(localized: .Chat.waitApproval)
            case "answer": return String(localized: .Chat.waitAnswer)
            default: return String(localized: .Chat.waitYou)
            }
        }
        if let check = SpendingCheck(code: awaits.reason) { return check.waiting }
        switch awaits.reason {
        case "account_limit":
            return String(localized: time.map { .Chat.pausedAccountAgain(time: $0) } ?? .Chat.pausedAccount)
        case "concurrency_full":
            return tryingAgain(String(localized: .Chat.waitAccountBusy), at: time)
        case "provider_retry", "server_busy", "rate_limited":
            return time.map { String(localized: .Chat.waitAgainAt(time: $0)) } ?? String(localized: .Chat.waitAgain)
        // `account_selection_unavailable` is the runner asking for an account again on a
        // 1–30 s backoff. Its next time moves every few seconds, so like the
        // other account waits it shows no time.
        case "account_free", "quota_reading", "routing_hold", "account_selection_unavailable":
            return String(localized: .Chat.waitAnyAccount)
        // It names the computer, so that nobody looks for the fault in the
        // phone's own network.
        case "no_network": return String(localized: .Chat.waitNoNetwork)
        case "spend_limit": return spendLimitText(now: now, calendar: calendar, locale: locale)
        case "compaction_wait": return String(localized: .Chat.waitMakingRoom)
        case "context_ceiling_wait": return String(localized: .Chat.waitForRoom)
        case "restart": return String(localized: .Chat.waitRunnerRestart)
        case "credential_vault_unavailable": return String(localized: .Chat.waitVault(computer: computerName))
        // The runner waits for the person here: it doesn't go on by itself.
        case "auth_required": return String(localized: .Chat.waitSignInTheProvider)
        case "tool_held": return nil
        default:
            if awaits.party == "runner" {
                return time.map { String(localized: .Chat.waitContinuesAt(time: $0)) } ?? String(localized: .Chat.waitContinues)
            }
            return time.map { String(localized: .Chat.waitUntil(time: $0)) } ?? String(localized: .Chat.waitOnly)
        }
    }
}

extension TranscriptLastRun {
    private var accountLimitSentence: String {
        switch error?.limitWindow {
        case "five_hour": String(localized: .Chat.replyLimitHours)
        case "seven_day": String(localized: .Chat.replyLimitWeek)
        case "monthly": String(localized: .Chat.replyLimitMonth)
        case "credit": String(localized: .Chat.replyLimitCredits)
        default: String(localized: .Chat.replyLimitUsage)
        }
    }

    var accountLimitReset: LimitReset? {
        guard state == "error" || state == "failed",
              error?.providerCode == "account_limit_exhausted", let reset = error?.resetsAtMs else { return nil }
        return LimitReset(date: Date(timeIntervalSince1970: Double(reset) / 1_000), sentence: accountLimitSentence)
    }

    /// The countdown under a run paused at a spending limit that names when it resets.
    func spendLimitReset(locale: Locale) -> LimitReset? {
        guard state == "paused", reason == "spend_limit" || awaits?.reason == "spend_limit" else { return nil }
        return spendLimitWords.reset(after: spendLimitWords.sentence(locale: locale, saysPaused: true))
    }

    /// Whichever countdown this outcome draws, redrawn once a minute.
    func limitReset(locale: Locale) -> LimitReset? {
        accountLimitReset ?? spendLimitReset(locale: locale)
    }

    private func spendLimitText(now: Date, calendar: Calendar, locale: Locale) -> String {
        spendLimitReset(locale: locale)?.text(now: now, calendar: calendar, locale: locale)
            ?? spendLimitWords.sentence(locale: locale, saysPaused: true)
    }

    private var spendLimitWords: SpendLimitWords {
        SpendLimitWords(scope: spendLimit?.scope, signIn: SpendLimitWords.signInName(spendLimit?.id), period: spendLimit?.period, limitNanos: spendLimit?.limitNanos,
                        spentNanos: spendLimit?.spentNanos, resetsAtMs: spendLimit?.resetsAtMs, reason: spendLimit?.reason,
                        cardOpen: spendLimit?.cardId != nil)
    }

    struct LimitReset {
        let date: Date
        let sentence: String
        /// An account's own limit "resets"; a run paused at a spending limit
        /// "goes on" when the limit resets, or sooner if the person approves
        /// its card.
        var wording: Wording = .resets

        enum Wording: Equatable {
            case resets
            /// `withRoom`: the limit still has money left, so other work that ends can make room for the next step.
            case goesOn(afterCard: Bool, withRoom: Bool)
        }

        func text(now: Date, calendar: Calendar, locale: Locale) -> String {
            let remaining = date.timeIntervalSince(now)
            let minutes = remaining > 0 ? Int(remaining / 60) : nil
            return lines(for: [minutes], calendar: calendar, locale: locale)[0]
        }

        // The label draws every digit at the same width, so each reachable count of
        // digits needs measuring only once.
        func sizingTexts(now: Date, calendar: Calendar, locale: Locale) -> [String] {
            let remaining = date.timeIntervalSince(now)
            guard remaining > 0 else { return [text(now: now, calendar: calendar, locale: locale)] }
            let minutes = Int(remaining / 60)
            var shapes: [Int?] = [nil, 0]
            // Minutes only; one- and two-digit hours, with zero, one or two minute digits; then day(s).
            shapes.append(contentsOf: [1, 10, 60, 61, 70, 600, 601, 610, 1_440, 2_880]
                .filter { $0 <= minutes }.map(Optional.some))
            var days = 10
            while days <= minutes / 1_440 {
                shapes.append(days * 1_440)
                days *= 10
            }
            return lines(for: shapes, calendar: calendar, locale: locale)
        }

        private func lines(for minutes: [Int?], calendar: Calendar, locale: Locale) -> [String] {
            let values = SentenceValues(locale: locale, calendar: calendar)
            let time = values.time(date), weekday = values.weekday(date)
            return minutes.map { "\(sentence) \(String(localized: whenItResets(in: $0, weekday: weekday, time: time)))" }
        }

        /// `minutes` is nil once the limit has reset.
        private func whenItResets(in minutes: Int?, weekday: String, time: String) -> LocalizedStringResource {
            guard let minutes else { return wording == .resets ? .Chat.limitDidReset(time: time) : .Chat.spendDidReset(time: time) }
            if minutes == 0 {
                return switch wording {
                case .resets: .Chat.limitResetsNow
                case .goesOn(afterCard: false, withRoom: false): .Chat.spendResetsNow
                case .goesOn(afterCard: true, withRoom: false): .Chat.spendCardNow
                case .goesOn(afterCard: false, withRoom: true): .Chat.spendRoomNow
                case .goesOn(afterCard: true, withRoom: true): .Chat.spendCardRoomNow
                }
            }
            if minutes < 60 {
                return switch wording {
                case .resets: .Chat.limitResetsMinutes(minutes: minutes)
                case .goesOn(afterCard: false, withRoom: false): .Chat.spendResetsMinutes(minutes: minutes)
                case .goesOn(afterCard: true, withRoom: false): .Chat.spendCardMinutes(minutes: minutes)
                case .goesOn(afterCard: false, withRoom: true): .Chat.spendRoomMinutes(minutes: minutes)
                case .goesOn(afterCard: true, withRoom: true): .Chat.spendCardRoomMinutes(minutes: minutes)
                }
            }
            if minutes < 1_440 {
                let hours = String(minutes / 60), rest = minutes % 60
                let duration = rest == 0 ? String(localized: .Chat.countdownHours(hours: hours))
                    : String(localized: .Chat.countdownHoursMinutes(hours: hours, minutes: String(rest)))
                return switch wording {
                case .resets: .Chat.limitResetsHours(duration: duration, time: time)
                case .goesOn(afterCard: false, withRoom: false): .Chat.spendResetsHours(duration: duration, time: time)
                case .goesOn(afterCard: true, withRoom: false): .Chat.spendCardHours(duration: duration, time: time)
                case .goesOn(afterCard: false, withRoom: true): .Chat.spendRoomHours(duration: duration, time: time)
                case .goesOn(afterCard: true, withRoom: true): .Chat.spendCardRoomHours(duration: duration, time: time)
                }
            }
            let days = minutes / 1_440
            return switch wording {
            case .resets: .Chat.limitResetsDays(count: days, weekday: weekday, time: time)
            case .goesOn(afterCard: false, withRoom: false): .Chat.spendResetsDays(count: days, weekday: weekday, time: time)
            case .goesOn(afterCard: true, withRoom: false): .Chat.spendCardDays(count: days, weekday: weekday, time: time)
            case .goesOn(afterCard: false, withRoom: true): .Chat.spendRoomDays(count: days, weekday: weekday, time: time)
            case .goesOn(afterCard: true, withRoom: true): .Chat.spendCardRoomDays(count: days, weekday: weekday, time: time)
            }
        }
    }

    struct RetryWaitKey: Hashable {
        let runID: String?
        let sinceMs: Int64?
        let attempt: Int?
    }

    var retryWaitKey: RetryWaitKey? {
        guard state == "active" || state == "paused", let awaits, awaits.party == "runner",
              let reason = awaits.reason,
              ["rate_limited", "server_busy", "provider_retry"].contains(reason) else { return nil }
        return RetryWaitKey(runID: runID, sinceMs: awaits.sinceMs, attempt: awaits.attempt)
    }

    var retryWait: RetryWait? {
        guard let key = retryWaitKey, let awaits else { return nil }
        guard let next = awaits.nextMs else { return .now }
        guard let since = key.sinceMs else { return nil }
        guard next >= since else { return .hidden }
        let (length, overflow) = next.subtractingReportingOverflow(since)
        return !overflow && length < 2_000 ? .hidden
            : .counting(lengthMs: overflow ? .max : length, attempt: key.attempt)
    }

    func retryWaitElapsed(at now: Date) -> Int64 {
        guard let retryWaitReceivedAt else { return 0 }
        let elapsed = max(0, now.timeIntervalSince(retryWaitReceivedAt) * 1_000)
        return Int64(exactly: elapsed.rounded()) ?? .max
    }

    enum RetryWait: Equatable {
        case hidden
        case now
        case counting(lengthMs: Int64, attempt: Int?)

        func text(elapsedMs: Int64 = 0) -> String? {
            switch self {
            case .hidden: return nil
            case .now: return String(localized: .Chat.replyRetrying)
            case let .counting(lengthMs, attempt):
                guard elapsedMs < lengthMs else { return Self.now.text() }
                let remaining = lengthMs - elapsedMs
                return Self.sentence(seconds: Self.roundedSeconds(remaining), attempt: attempt)
            }
        }

        private static func roundedSeconds(_ ms: Int64) -> Int64 {
            ms / 1_000 + (ms % 1_000 == 0 ? 0 : 1)
        }

        private static func sentence(seconds: Int64, attempt: Int?) -> String {
            let minutes = seconds / 60, remainder = seconds % 60
            let duration: LocalizedStringResource = minutes == 0 ? .Chat.countdownSeconds(count: String(seconds))
                : remainder == 0 ? .Chat.countdownMinutes(count: String(minutes))
                : .Chat.countdownMinutesSeconds(minutes: String(minutes), seconds: String(remainder))
            let next = String(localized: .Chat.replyRetryingIn(duration: String(localized: duration)))
            guard let attempt, attempt >= 2 else { return next }
            return "\(next) \(String(localized: .Chat.replyAttempt(number: String(attempt))))"
        }

        /// With digits of equal width, only the number of digits in each word affects wrapping.
        /// Measure one reachable phrase of each shape, even for an implausibly long wait.
        var sizingTexts: [String] {
            guard case let .counting(lengthMs, attempt) = self else { return text().map { [$0] } ?? [] }
            let seconds = Self.roundedSeconds(lengthMs)
            var shapes: [Int64] = [1]
            if seconds >= 10 { shapes.append(10) }
            var minute: Int64 = 1
            while minute <= seconds / 60 {
                let start = minute * 60
                shapes.append(start)
                if seconds > start { shapes.append(start + 1) }
                if seconds >= start + 10 { shapes.append(start + 10) }
                minute *= 10
            }
            return shapes.map { Self.sentence(seconds: $0, attempt: attempt) } + [String(localized: .Chat.replyRetrying)]
        }
    }
}

extension TranscriptLastRun.RunError {
    /// That the chat's program couldn't use the chosen effort with its model. Nil unless the computer has named all four: the chat may be
    /// set to another model by now, so nothing is taken from there.
    func refusedEffort(languages: [String] = Bundle.main.preferredLocalizations) -> String? {
        let code = "effort_unavailable"
        guard cause == code, let program = detail?.program, let effort = detail?.effort, let model = detail?.model,
              let provider = detail?.provider else { return nil }
        let name = HeadModelPresentation.modelName(provider: provider, model: model, answer: nil)
        let reason: [String: Any] = ["code": code, "group": "settings", "started": "unknown", "values": [
            "program": ["id": program], "effort": effort, "model": ["id": model, "name": name], "provider": ["id": provider],
        ]]
        guard let object = try? JSONSerialization.data(withJSONObject: ["causes": [reason]]),
              let line = CauseWords.tell(object, .init(module: ChatRouting.Runner.thalamus, changes: true, computer: nil, languages: languages)).first,
              line.isKnown else { return nil }
        let words = CauseText()
        // Chinese sentences follow each other without a space.
        let space = line.says.language.hasPrefix("zh") ? "" : " "
        return ([line.says] + [line.help].compactMap(\.self)).map(words.string).joined(separator: space)
    }
}
