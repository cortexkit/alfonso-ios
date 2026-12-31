import Foundation
import SignedKit

/// Why one automation needs the person, and when its last run was. The other words of the page come from the shared rules.
struct AutomationWords {
    let now: Date
    let zone: TimeZone

    init(now: Date, zoneID: String?) {
        self.now = now
        zone = zoneID.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
    }

    private var values: SentenceValues { SentenceValues(now: now, timeZone: zone) }
    var causes: CauseText { CauseText(now: now, calendar: values.calendar) }
    private static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1_000) }

    // MARK: Why one needs the person

    struct Reason: Equatable {
        let text: String
        /// The part of it that can be in another language than the app.
        var shared: SharedSentence?
    }

    func reason(_ row: LocatedFlow, _ need: AutomationFacts.Need) -> Reason {
        let flow = row.flow, short = flow.trouble(on: row.computerName)?.short
        func because(_ text: String?) -> Reason {
            Reason(text: [text, short.map(causes.string)].compactMap(\.self).joined(separator: " "), shared: short)
        }
        switch need {
        case .approval: return Reason(text: String(localized: .Flows.flowWaitsApproval))
        case .updateApproval, .key, .signIn:
            return Reason(text: FlowPresentation.updateNotice(flow, namesVersion: false)?.text ?? String(localized: .Flows.flowWaitsKey))
        case .runFailed: return because(failed(flow))
        case .decision: return short == nil ? Reason(text: String(localized: .Flows.flowReconcile)) : because(nil)
        case .stoppedByComputer, .stoppedByMove:
            if short != nil { return because(nil) }
            return Reason(text: flow.installDeclineReason == nil ? String(localized: .Flows.flowStateNotRunning) : FlowPresentation.stateLabel(flow))
        }
    }

    /// The time of day once it's more useful than a number of hours, and the days when it's another day.
    private func failed(_ flow: FlowSummary) -> String {
        guard let run = flow.lastRun else { return String(localized: .Flows.flowLastFailed) }
        let date = Self.date(run.atMs)
        if now.timeIntervalSince(date) >= 3_600, values.calendar.isDate(date, inSameDayAs: now) {
            return String(localized: .Flows.flowFailedAt(time: values.time(date)))
        }
        return String(localized: .Flows.flowFailedAgo(age: FlowPresentation.ago(run.atMs, now: now)))
    }

    // MARK: When

    /// In December, "4 Jan" can only be the next one.
    private func year(_ date: Date) -> SentenceValues.Year { abs(date.timeIntervalSince(now)) < 300 * 86_400 ? .never : .always }

    /// "Monday at 14:20", or with the date when it's longer ago than a week.
    func moment(_ milliseconds: Int64) -> String {
        let date = Self.date(milliseconds), time = values.time(date), calendar = values.calendar
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: .Flows.flowDueToday(time: time)) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 7
        let day = (1..<7).contains(days) ? date.formatted(Date.FormatStyle(locale: values.locale, calendar: calendar, timeZone: zone).weekday(.wide))
            : values.day(date, month: .abbreviated, year: year(date))
        return String(localized: .Flows.flowDueDay(day: day, time: time))
    }
}
