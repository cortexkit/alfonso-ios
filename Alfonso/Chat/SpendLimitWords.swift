import Foundation

/// A paid request that was stopped because the approval given for it was for another key or another cost. Nothing goes out again by itself: only
/// the person can ask for today's cost, with a new message.
enum SpendingChanged {
    static let runnerCode = "account_selection_final"
    static let cause = "spending_placement_changed"

    static let stoppedReply = String(localized: .Chat.replySpendingChanged)
}

/// A part of CortexKit sees each message before the Fonso does, and it wasn't there, took too long or gave no usable answer. Nothing goes out
/// again by itself.
enum MessageNotChecked {
    static let runnerCode = "pre_user_unavailable"

    static let stoppedReply = String(localized: .Chat.replyNotChecked)
}

/// CortexKit asks before each request to a model whether the person's spending limits still allow it. This is what is said while there's no
/// answer yet, and when none came in time. Neither means that a limit was reached.
enum SpendingCheck: String {
    /// The part that keeps the limits doesn't answer.
    case unanswered = "spend_check"
    /// It answers, but what was spent before isn't added up yet.
    case unsettled = "spending_unsettled"

    /// `code` is the reason of a wait, or the code of the error that ends one.
    init?(code: String?) {
        guard let code, let check = code == "spend_check_unavailable" ? .unanswered : Self(rawValue: code) else { return nil }
        self = check
    }

    /// It's over within a minute, so no time is named.
    var waiting: String {
        switch self {
        case .unanswered: String(localized: .Chat.waitSpendCheck)
        case .unsettled: String(localized: .Chat.waitSpendUnsettled)
        }
    }

    var stoppedReply: String {
        switch self {
        case .unanswered: String(localized: .Chat.replySpendCheck)
        case .unsettled: String(localized: .Chat.replySpendUnsettled)
        }
    }
}

/// The words for work paused at a spending limit the person set. The line
/// under a reply and a worker's card both use them, so they read the same.
struct SpendLimitWords: Equatable, Sendable {
    /// `alfonso`, `project`, `sign_in` or `overall`; a later scope still names
    /// the amount.
    var scope: String? = nil
    /// What the person calls the sign-in that a limit of the scope `sign_in` is for (`signInName`).
    var signIn: String? = nil
    /// `day` or `month`; a later period leaves the amount out.
    var period: String? = nil
    /// The limit and this period's spend, in billionths of a US dollar.
    var limitNanos: Int64? = nil
    var spentNanos: Int64? = nil
    /// When the period ends and the work can go on by itself.
    var resetsAtMs: Int64? = nil
    /// Why the work may not go on, when it isn't that the limit is reached or
    /// can't hold the next step (`otherReason`).
    var reason: String? = nil
    /// Whether the person's approval card for this pause is open; approving
    /// it lets the work go on before the reset.
    var cardOpen = false

    /// Whether the limit still has money left, in whole cents. The most that
    /// a step can cost is held back before it starts, so work also pauses
    /// when that doesn't fit into what is left. It then asks again every
    /// minute and goes on once there is room.
    private var hasRoom: Bool {
        guard limitPeriod != nil, ["alfonso", "project", "sign_in", "overall"].contains(scope),
              let limitNanos, let spentNanos else { return false }
        return Self.cents(spentNanos) < Self.cents(limitNanos)
    }

    /// Whether the work pauses at a limit that may not be reached at all.
    private var hasOtherReason: Bool { reason != nil && reason != "limit_reached" }

    /// The words for `hasOtherReason`.
    private func otherReason(saysPaused: Bool) -> LocalizedStringResource {
        switch (reason == "totals_unsynced", cardOpen, saysPaused) {
        case (true, false, true): .Chat.pausedUnsynced
        case (true, true, true): .Chat.pausedUnsyncedCard
        case (true, false, false): .Chat.limitUnsynced
        case (true, true, false): .Chat.limitUnsyncedCard
        case (false, false, true): .Chat.pausedHeld
        case (false, true, true): .Chat.pausedHeldCard
        case (false, false, false): .Chat.limitHeld
        case (false, true, false): .Chat.limitHeldCard
        }
    }

    /// "Paused: the project reached its $5.00 daily spending limit." Where
    /// the screen already says the work is paused, `saysPaused` false starts
    /// at the limit: "The project reached its …". With money left it reads
    /// "The next step could cost more than …", and what is spent.
    func sentence(locale: Locale, saysPaused: Bool) -> String {
        if hasOtherReason { return String(localized: otherReason(saysPaused: saysPaused)) }
        let limit = String(localized: limit(locale: locale, saysPaused: saysPaused))
        return spent(locale: locale).map { "\(limit) \($0)" } ?? limit
    }

    /// The countdown to the reset after `sentence`, when the limit names one.
    func reset(after sentence: String) -> TranscriptLastRun.LimitReset? {
        // Any other reason passes on its own, at a time nobody can name.
        guard !hasOtherReason else { return nil }
        return resetsAtMs.map { reset in
            TranscriptLastRun.LimitReset(date: Date(timeIntervalSince1970: Double(reset) / 1_000), sentence: sentence,
                                         wording: .goesOn(afterCard: cardOpen, withRoom: hasRoom))
        }
    }

    private enum Period: String { case day, month }
    private var limitPeriod: Period? { period.flatMap(Period.init) }

    /// "The project reached its $5.00 daily spending limit."; a limit this
    /// build can't read is still "A spending limit was reached."
    private func limit(locale: Locale, saysPaused: Bool) -> LocalizedStringResource {
        guard let limitNanos, let period = limitPeriod else { return saysPaused ? .Chat.pausedReached : .Chat.limitReached }
        let amount = Self.dollars(limitNanos, locale: locale)
        if scope == "sign_in", let signIn { return named(signIn, amount: amount, period: period, saysPaused: saysPaused) }
        return hasRoom ? tooSmall(amount, period: period, saysPaused: saysPaused)
            : reached(amount, period: period, saysPaused: saysPaused)
    }

    /// A person can have two keys of the same provider, and only the name says which limit it is.
    private func named(_ name: String, amount: String, period: Period, saysPaused: Bool) -> LocalizedStringResource {
        switch (hasRoom, period, saysPaused) {
        case (false, .day, true): .Chat.pausedNamedSignInDay(name: name, amount: amount)
        case (false, .day, false): .Chat.limitNamedSignInDay(name: name, amount: amount)
        case (false, .month, true): .Chat.pausedNamedSignInMonth(name: name, amount: amount)
        case (false, .month, false): .Chat.limitNamedSignInMonth(name: name, amount: amount)
        case (true, .day, true): .Chat.pausedRoomNamedSignInDay(amount: amount, name: name)
        case (true, .day, false): .Chat.limitRoomNamedSignInDay(amount: amount, name: name)
        case (true, .month, true): .Chat.pausedRoomNamedSignInMonth(amount: amount, name: name)
        case (true, .month, false): .Chat.limitRoomNamedSignInMonth(amount: amount, name: name)
        }
    }

    /// What the person calls a saved key, which is the last part of its id, as the vault's list has it. Nil for every other sign-in.
    static func signInName(_ id: String?) -> String? {
        guard let id else { return nil }
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "apikey" else { return nil }
        let name = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// A limit that is reached, by whose it is.
    private func reached(_ amount: String, period: Period, saysPaused: Bool) -> LocalizedStringResource {
        switch (scope, period, saysPaused) {
        case ("alfonso", .day, true): .Chat.pausedAlfonsoDay(amount: amount)
        case ("alfonso", .day, false): .Chat.limitAlfonsoDay(amount: amount)
        case ("alfonso", .month, true): .Chat.pausedAlfonsoMonth(amount: amount)
        case ("alfonso", .month, false): .Chat.limitAlfonsoMonth(amount: amount)
        case ("project", .day, true): .Chat.pausedProjectDay(amount: amount)
        case ("project", .day, false): .Chat.limitProjectDay(amount: amount)
        case ("project", .month, true): .Chat.pausedProjectMonth(amount: amount)
        case ("project", .month, false): .Chat.limitProjectMonth(amount: amount)
        case ("sign_in", .day, true): .Chat.pausedSignInDay(amount: amount)
        case ("sign_in", .day, false): .Chat.limitSignInDay(amount: amount)
        case ("sign_in", .month, true): .Chat.pausedSignInMonth(amount: amount)
        case ("sign_in", .month, false): .Chat.limitSignInMonth(amount: amount)
        case ("overall", .day, true): .Chat.pausedOverallDay(amount: amount)
        case ("overall", .day, false): .Chat.limitOverallDay(amount: amount)
        case ("overall", .month, true): .Chat.pausedOverallMonth(amount: amount)
        case ("overall", .month, false): .Chat.limitOverallMonth(amount: amount)
        case (_, .day, true): .Chat.pausedOtherDay(amount: amount)
        case (_, .day, false): .Chat.limitOtherDay(amount: amount)
        case (_, .month, true): .Chat.pausedOtherMonth(amount: amount)
        case (_, .month, false): .Chat.limitOtherMonth(amount: amount)
        }
    }

    /// What is left under the limit may not be enough for the next step.
    private func tooSmall(_ amount: String, period: Period, saysPaused: Bool) -> LocalizedStringResource {
        switch (scope, period, saysPaused) {
        case ("alfonso", .day, true): .Chat.pausedRoomAlfonsoDay(amount: amount)
        case ("alfonso", .day, false): .Chat.limitRoomAlfonsoDay(amount: amount)
        case ("alfonso", .month, true): .Chat.pausedRoomAlfonsoMonth(amount: amount)
        case ("alfonso", .month, false): .Chat.limitRoomAlfonsoMonth(amount: amount)
        case ("project", .day, true): .Chat.pausedRoomProjectDay(amount: amount)
        case ("project", .day, false): .Chat.limitRoomProjectDay(amount: amount)
        case ("project", .month, true): .Chat.pausedRoomProjectMonth(amount: amount)
        case ("project", .month, false): .Chat.limitRoomProjectMonth(amount: amount)
        case ("sign_in", .day, true): .Chat.pausedRoomSignInDay(amount: amount)
        case ("sign_in", .day, false): .Chat.limitRoomSignInDay(amount: amount)
        case ("sign_in", .month, true): .Chat.pausedRoomSignInMonth(amount: amount)
        case ("sign_in", .month, false): .Chat.limitRoomSignInMonth(amount: amount)
        case (_, .day, true): .Chat.pausedRoomOverallDay(amount: amount)
        case (_, .day, false): .Chat.limitRoomOverallDay(amount: amount)
        case (_, .month, true): .Chat.pausedRoomOverallMonth(amount: amount)
        case (_, .month, false): .Chat.limitRoomOverallMonth(amount: amount)
        }
    }

    /// "$4.82 spent today.", left out when it rounds to the limit's own amount.
    /// With money left, the amount also holds what is held back for running work.
    private func spent(locale: Locale) -> String? {
        guard let limitNanos, let spentNanos, let period = limitPeriod else { return nil }
        let spent = Self.dollars(spentNanos, locale: locale)
        if hasRoom { return String(localized: period == .day ? .Chat.spentHeldDay(amount: spent) : .Chat.spentHeldMonth(amount: spent)) }
        guard spent != Self.dollars(limitNanos, locale: locale) else { return nil }
        return String(localized: period == .day ? .Chat.spentDay(amount: spent) : .Chat.spentMonth(amount: spent))
    }

    /// A part of a cent is dropped, as the Spending Tracker drops it.
    private static func cents(_ nanos: Int64) -> Int64 { nanos / 10_000_000 }

    /// "$5.00" from billionths of a dollar.
    private static func dollars(_ nanos: Int64, locale: Locale) -> String {
        SentenceValues(locale: locale).dollars(Decimal(cents(nanos)) / 100)
    }
}
