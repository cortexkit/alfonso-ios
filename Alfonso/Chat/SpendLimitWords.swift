import Foundation

/// A paid request that was stopped because the approval given for it was for another key or another cost. Nothing goes out again by itself: only
/// the person can ask for today's cost, with a new message.
enum SpendingChanged {
    static let runnerCode = "account_selection_final"
    static let cause = "spending_placement_changed"

    private static let why = "The spending check was for a different key or cost."
    static let stoppedReply = "No answer: the spending check was for a different key or cost. Send a new message to check the current cost."
    static let unsent = "\(why) Send it again to check the current cost."

    static func isTheReason(runnerCode: String?, cause: String?) -> Bool { runnerCode == Self.runnerCode && cause == Self.cause }
}

/// The words for work paused at a spending limit the person set. The line
/// under a reply and a worker's card both use them, so they read the same.
struct SpendLimitWords: Equatable, Sendable {
    /// `alfonso`, `project`, `sign_in` or `overall`; a later scope still names
    /// the amount.
    var scope: String? = nil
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
        guard periodWords != nil, ["alfonso", "project", "sign_in", "overall"].contains(scope),
              let limitNanos, let spentNanos else { return false }
        return Self.cents(spentNanos) < Self.cents(limitNanos)
    }

    /// The words for a pause at a limit that may not be reached at all. Nil when the limit is the reason.
    private var otherReason: String? {
        let words = switch reason {
        case nil, "limit_reached": nil as String?
        case "totals_unsynced":
            "CortexKit can't see what your other computers have spent. You chose to stop paid work until they're connected again. "
                + "It goes on by itself then"
        default: "a spending limit holds this work for now. It goes on by itself"
        }
        return words.map { $0 + (cardOpen ? ", or when you approve the card" : "") }
    }

    /// "Paused: the project reached its $5.00 daily spending limit." Where
    /// the screen already says the work is paused, `saysPaused` false starts
    /// at the limit: "The project reached its …". With money left it reads
    /// "The next step could cost more than …", and what is spent.
    func sentence(locale: Locale, saysPaused: Bool) -> String {
        let clause = otherReason ?? clause(locale: locale)
        var text = saysPaused ? "Paused: \(clause)." : clause.prefix(1).uppercased() + clause.dropFirst() + "."
        if otherReason == nil, let spent = spent(locale: locale) { text += " \(spent)" }
        return text
    }

    /// The countdown to the reset after `sentence`, when the limit names one.
    func reset(after sentence: String) -> TranscriptLastRun.LimitReset? {
        // Any other reason passes on its own, at a time nobody can name.
        guard otherReason == nil else { return nil }
        return resetsAtMs.map { reset in
            TranscriptLastRun.LimitReset(date: Date(timeIntervalSince1970: Double(reset) / 1_000), sentence: sentence,
                                         wording: .goesOn(afterCard: cardOpen, withRoom: hasRoom))
        }
    }

    private var periodWords: (adjective: String, span: String)? {
        switch period {
        case "day": ("daily", "today")
        case "month": ("monthly", "this month")
        default: nil
        }
    }

    /// "the project reached its $5.00 daily spending limit"; a limit this
    /// build can't read is still "a spending limit was reached".
    private func clause(locale: Locale) -> String {
        guard let limitNanos, let period = periodWords else { return "a spending limit was reached" }
        let amount = Self.dollars(limitNanos, locale: locale)
        if hasRoom {
            let limit = "\(amount) \(period.adjective) spending limit"
            let (step, whose) = switch scope {
            case "alfonso": ("the Fonso's next step", "its \(limit)")
            case "project": ("the next step", "the project's \(limit)")
            case "sign_in": ("the next step", "the \(limit) of the Fonso's sign-in")
            default: ("the next step", "your \(limit)")
            }
            return "\(step) could cost more than \(whose) has left"
        }
        return switch scope {
        case "alfonso": "the Fonso reached its \(amount) \(period.adjective) spending limit"
        case "project": "the project reached its \(amount) \(period.adjective) spending limit"
        case "sign_in": "the Fonso's sign-in reached its \(amount) \(period.adjective) spending limit"
        case "overall": "your \(amount) \(period.adjective) spending limit is reached"
        default: "a \(amount) \(period.adjective) spending limit was reached"
        }
    }

    /// "$4.82 spent today.", left out when it rounds to the limit's own amount.
    /// With money left, the amount also holds what is held back for running work.
    private func spent(locale: Locale) -> String? {
        guard let limitNanos, let spentNanos, let period = periodWords else { return nil }
        let spent = Self.dollars(spentNanos, locale: locale)
        if hasRoom { return "\(spent) is spent or held back \(period.span)." }
        return spent == Self.dollars(limitNanos, locale: locale) ? nil : "\(spent) spent \(period.span)."
    }

    /// A part of a cent is dropped, as the Spending Tracker drops it.
    private static func cents(_ nanos: Int64) -> Int64 { nanos / 10_000_000 }

    /// "$5.00" from billionths of a dollar, in the reader's locale.
    private static func dollars(_ nanos: Int64, locale: Locale) -> String {
        (Double(cents(nanos)) / 100).formatted(.currency(code: "USD").locale(locale))
    }
}
