import Foundation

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
    /// Whether the person's approval card for this pause is open; approving
    /// it lets the work go on before the reset.
    var cardOpen = false

    /// "Paused: the project reached its $5.00 daily spending limit. $4.82
    /// spent today." Where the screen already says the work is paused,
    /// `saysPaused` false starts at the limit: "The project reached its …".
    func sentence(locale: Locale, saysPaused: Bool) -> String {
        let clause = clause(locale: locale)
        var text = saysPaused ? "Paused: \(clause)." : clause.prefix(1).uppercased() + clause.dropFirst() + "."
        if let spent = spent(locale: locale) { text += " \(spent)" }
        return text
    }

    /// The countdown to the reset after `sentence`, when the limit names one.
    func reset(after sentence: String) -> TranscriptLastRun.LimitReset? {
        resetsAtMs.map { reset in
            TranscriptLastRun.LimitReset(date: Date(timeIntervalSince1970: Double(reset) / 1_000), sentence: sentence,
                                         wording: .goesOn(afterCard: cardOpen))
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
        return switch scope {
        case "alfonso": "the Fonso reached its \(amount) \(period.adjective) spending limit"
        case "project": "the project reached its \(amount) \(period.adjective) spending limit"
        case "sign_in": "the Fonso's sign-in reached its \(amount) \(period.adjective) spending limit"
        case "overall": "your \(amount) \(period.adjective) spending limit is reached"
        default: "a \(amount) \(period.adjective) spending limit was reached"
        }
    }

    /// "$4.82 spent today.", left out when it rounds to the limit's own amount.
    private func spent(locale: Locale) -> String? {
        guard let limitNanos, let spentNanos, let period = periodWords else { return nil }
        let spent = Self.dollars(spentNanos, locale: locale)
        return spent == Self.dollars(limitNanos, locale: locale) ? nil : "\(spent) spent \(period.span)."
    }

    /// "$5.00" from billionths of a dollar, in the reader's locale.
    private static func dollars(_ nanos: Int64, locale: Locale) -> String {
        (Double(nanos) / 1_000_000_000).formatted(.currency(code: "USD").locale(locale))
    }
}
