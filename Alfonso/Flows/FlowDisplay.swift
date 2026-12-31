import Foundation
import SubcChatAskSupport

extension UserProfileStore {
    var flowsTimeZone: String? {
        guard case let .text(zone) = value(for: ProfileEdit(field: .timeZone)) else { return nil }
        return zone
    }
}

/// A name's date parts use the same zone as Personalization, independently of
/// the computer and the UTC fallback text in the reply.
final class FlowDateText {
    private let now: Date
    private let locale: Locale
    private let phoneZone: TimeZone
    private var calendar: Calendar
    private var formatters: [String: DateFormatter] = [:]

    init(now: Date, zoneID: String?, locale: Locale = .autoupdatingCurrent,
         phoneZone: TimeZone = .autoupdatingCurrent) {
        self.now = now
        self.locale = locale
        self.phoneZone = phoneZone
        calendar = locale.calendar
        calendar.timeZone = zoneID.flatMap(TimeZone.init(identifier:)) ?? phoneZone
    }

    func namePart(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let time = text(date, template: "jmm")
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return String(localized: .Flows.flowAtTomorrow(time: time)) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: .Flows.flowAtYesterday(time: time)) }
        return String(localized: .Flows.flowAtDay(time: time, day: day(milliseconds)))
    }

    func day(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return text(date, template: sameYear ? "dMMM" : "dMMMyyyy")
    }

    /// The moment that a schedule names, as the computer writes it.
    static func date(_ spelling: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = iso.date(from: spelling)
        iso.formatOptions = [.withInternetDateTime]
        return fractional ?? iso.date(from: spelling)
    }

    func scheduledTime(_ spelling: String) -> String? {
        guard let date = Self.date(spelling) else { return nil }
        // Away from home the phone's clock shows another hour, so the time names its zone.
        let time = text(date, template: "jmm") + zoneName(calendar.timeZone, as: calendar.timeZone.identifier)
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: .Flows.flowDueToday(time: time)) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return String(localized: .Flows.flowDueTomorrow(time: time))
        }
        return String(localized: .Flows.flowDueDay(day: day(Int64(date.timeIntervalSince1970 * 1_000)), time: time))
    }

    /// A cron schedule in the desktop's words (`cron_words`): "Every 10 minutes",
    /// "Daily at 08:00", "Every Monday at 09:30". Nil for any other schedule.
    ///
    /// A recurring wall-clock time stays in the schedule's zone. Converting it once
    /// to the phone's zone would be wrong across changes in daylight saving time.
    func recurringTime(_ expression: String, zone: String?) -> String? {
        let fields = expression.split(separator: " ")
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return nil }
        func number(_ field: Substring, below end: Int) -> Int? {
            field.utf8.allSatisfy { (48...57).contains($0) } ? Int(field).flatMap { $0 < end ? $0 : nil } : nil
        }
        func step(_ field: Substring, below end: Int) -> Int? {
            field.hasPrefix("*/") ? number(field.dropFirst(2), below: end).flatMap { $0 > 0 ? $0 : nil } : nil
        }
        if fields[4] == "*" {
            if fields[1] == "*" {
                if fields[0] == "*" { return FlowInterval.minute.every(1) }
                if let count = step(fields[0], below: 60) { return FlowInterval.minute.every(count) }
                return number(fields[0], below: 60).map { _ in FlowInterval.hour.every(1) }
            }
            if let count = step(fields[1], below: 24) { return number(fields[0], below: 60).map { _ in FlowInterval.hour.every(count) } }
        }
        guard let minute = number(fields[0], below: 60), let hour = number(fields[1], below: 24) else { return nil }
        let id = zone ?? "UTC"
        guard let scheduleZone = TimeZone(identifier: id) else { return nil }
        let time = "\(SentenceValues(now: now, locale: locale, calendar: calendar).time(hour: hour, minute: minute))\(zoneName(scheduleZone, as: id))"
        switch fields[4] {
        case "*": return String(localized: .Flows.flowDaily(time: time))
        case "1-5": return String(localized: .Flows.flowWeekdays(time: time))
        default: break
        }
        // Sunday is both 0 and 7.
        return number(fields[4], below: 8).map { day in
            switch day {
            case 1: String(localized: .Flows.flowWeeklyMonday(time: time))
            case 2: String(localized: .Flows.flowWeeklyTuesday(time: time))
            case 3: String(localized: .Flows.flowWeeklyWednesday(time: time))
            case 4: String(localized: .Flows.flowWeeklyThursday(time: time))
            case 5: String(localized: .Flows.flowWeeklyFriday(time: time))
            case 6: String(localized: .Flows.flowWeeklySaturday(time: time))
            default: String(localized: .Flows.flowWeeklySunday(time: time))
            }
        }
    }

    /// " (Europe/Madrid)" behind a time that the phone's own clock doesn't show.
    /// `id` is the zone as the schedule names it: iOS calls UTC "GMT".
    private func zoneName(_ zone: TimeZone, as id: String) -> String {
        let halfAYearOn = now.addingTimeInterval(182 * 86_400)
        let same = [now, halfAYearOn].allSatisfy { zone.secondsFromGMT(for: $0) == phoneZone.secondsFromGMT(for: $0) }
        return same ? "" : " (\(id))"
    }

    private func text(_ date: Date, template: String) -> String {
        if let formatter = formatters[template] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[template] = formatter
        return formatter.string(from: date)
    }
}

/// The unit in which a flow's schedule counts.
enum FlowInterval {
    case second, minute, hour, day

    /// "Every hour", or "Every 6 hours". One names no number, so it has a sentence of its own.
    func every(_ count: Int) -> String {
        let isOne = count == 1, number = String(count)
        return switch self {
        case .second: isOne ? String(localized: .Flows.flowEverySecond) : String(localized: .Flows.flowEverySeconds(count: number))
        case .minute: isOne ? String(localized: .Flows.flowEveryMinute) : String(localized: .Flows.flowEveryMinutes(count: number))
        case .hour: isOne ? String(localized: .Flows.flowEveryHour) : String(localized: .Flows.flowEveryHours(count: number))
        case .day: isOne ? String(localized: .Flows.flowEveryDay) : String(localized: .Flows.flowEveryDays(count: number))
        }
    }
}

extension FlowSummary {
    /// A persona may supply the only key for a title lookup. That doesn't
    /// make the flow a template copy for counting or changing settings.
    var displayTemplateKey: String? { template ?? persona?.package }
}

extension FlowPresentation {
    static func displayText(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func purposeAsTitle(_ flow: FlowSummary) -> String? {
        guard flow.projected == true, flow.state == FlowState.pendingApproval else { return nil }
        // A projected row can carry its ID in place of a title.
        if let title = displayText(flow.title), title != flow.flowId { return nil }
        return displayText(flow.purpose)
    }

    static func purposeBelowTitle(_ flow: FlowSummary) -> String? {
        purposeAsTitle(flow) == nil ? flow.purpose : nil
    }

    static func name(_ flow: FlowSummary, template: FlowTemplate?, dates: FlowDateText) -> String {
        if let purpose = purposeAsTitle(flow) { return purpose }
        if let name = flow.name {
            if let parts = name.parts, !parts.isEmpty, parts.allSatisfy({ $0.text != nil || $0.timeMs != nil }) {
                let display = parts.compactMap { $0.timeMs.map(dates.namePart) ?? $0.text }.joined()
                if let display = displayText(display) { return display }
            }
            if let text = displayText(name.text) { return text }
        }
        return displayText(template?.title) ?? displayText(flow.title) ?? flow.flowId
    }

    static func agentReached(_ flow: FlowSummary) -> String? {
        guard let audience = flow.audience else { return flow.owner }
        return audience.kind == FlowAudience.agent ? audience.id : nil
    }

    static func personaLabel(_ title: String) -> String { String(localized: .Flows.flowPersona(title: title)) }

    static func personaTitle(_ persona: FlowPersona, fallback: (String) -> String) -> String {
        displayText(persona.title) ?? fallback(persona.id)
    }

    static func cameFrom(_ flow: FlowSummary, template: FlowTemplate?, personaName: (String) -> String,
                         agentName: (String) -> String?, installs: [FlowInstall] = [],
                         dates: FlowDateText) -> String? {
        if let persona = flow.persona {
            return String(localized: .Flows.flowFromPersona(title: personaTitle(persona, fallback: personaName)))
        }
        if let id = flow.template {
            let title = displayText(template?.title) ?? id
            if flow.madeBy?.kind == "operator" { return String(localized: .Flows.flowFromTemplateYou(title: title)) }
            // A template's owner is whose copy it is, not necessarily who made it.
            guard flow.madeBy?.kind == "agent", let id = flow.madeBy?.agentID,
                  let name = agentName(id) else { return String(localized: .Flows.flowFromTemplate(title: title)) }
            return String(localized: .Flows.flowFromTemplateBy(title: title, name: name))
        }
        guard let owner = flow.owner else { return nil }
        let installer = agentName(owner) ?? owner
        guard let date = installs.first(where: {
            $0.version == flow.version && $0.state == "approved" && $0.approval?.kind == "card"
        })?.decidedAtMs else { return String(localized: .Flows.flowInstalledBy(name: installer)) }
        return String(localized: .Flows.flowInstalledApproved(name: installer, day: dates.day(date)))
    }

    static func makers(_ makers: FlowTemplate.Makers, personaName: (String) -> String) -> String {
        if makers.agents == true { return String(localized: .Flows.templateEveryFonso) }
        let names = (makers.personas ?? []).map { id in displayText(makers.personaTitles?[id]) ?? personaName(id) }
        guard let last = names.last else { return String(localized: .Flows.templateNoFonso) }
        let joined = names.count == 1 ? last : String(localized: .Flows.flowOr(first: names.dropLast().joined(separator: ", "), second: last))
        return String(localized: .Flows.templatePersona(persona: joined))
    }

    static func isWaiting(_ flow: FlowSummary) -> Bool {
        flow.state == FlowState.enabled && flow.lastRun == nil && flow.when?.singleTime != nil
    }

    static func isReminder(_ flow: FlowSummary) -> Bool {
        flow.when?.singleTime != nil && (flow.template == "remind-at" || flow.template == "cortexkit--flow-remind-at")
    }

    /// Describe only triggers we can describe in full. In particular, a scheduled
    /// check and an event can coexist, so showing just one would conceal the other.
    static func scheduleText(_ flow: FlowSummary, dates: FlowDateText) -> String? {
        let fallback = displayText(flow.trigger)
        guard let trigger = flow.when else { return fallback }
        if let time = trigger.singleTime { return dates.scheduledTime(time) ?? fallback }
        guard trigger.repeats else { return fallback }
        if let schedule = trigger.schedule {
            guard trigger.events?.isEmpty != false, schedule.at == nil else { return fallback }
            if let cron = schedule.cron, schedule.interval == nil {
                return dates.recurringTime(cron, zone: schedule.tz) ?? fallback
            }
            guard schedule.cron == nil, schedule.tz == nil, let interval = schedule.interval,
                  let unit = interval.last, let count = Int(interval.dropLast()), count > 0 else { return fallback }
            let each: FlowInterval
            switch unit {
            case "s": each = .second
            case "m": each = .minute
            case "h": each = .hour
            case "d": each = .day
            default: return fallback
            }
            return each.every(count)
        }
        guard let events = trigger.events, events.count == 1, let event = events.first else { return fallback }
        switch (event.module, event.name) {
        case ("plexus", "pull_request_review"): return String(localized: .Flows.flowOnFeedback)
        case ("magic-context", "docs_proposal"): return String(localized: .Flows.flowOnProposal)
        case ("magic-context", "memory_keeper_list"): return String(localized: .Flows.flowOnReview)
        default: return fallback
        }
    }

    static func stopText(_ flow: FlowSummary) -> String? {
        flow.ends == "first_match" ? String(localized: .Flows.flowStopsMatch) : nil
    }

    static func cardStatus(_ flow: FlowSummary, audience: String, agentName: (String) -> String?) -> String {
        if flow.state == FlowState.removed { return String(localized: .Flows.flowRemoved) }
        if flow.persona?.off == true {
            let name = flow.owner.map { agentName($0) ?? $0 } ?? audience
            return String(localized: .Flows.flowTurnedOffFor(name: name))
        }
        // Somebody may have paused it because it fails, so that comes first.
        if flow.state == FlowState.disabled { return pausedStatus(flow, agentName: agentName) }
        if flow.lastRun?.outcome == "failed" { return String(localized: .Flows.flowLastFailed) }
        switch flow.state {
        case FlowState.enabled: return isWaiting(flow) ? String(localized: .Flows.flowWaiting) : String(localized: .Flows.flowRunning)
        default: return stateLabel(flow)
        }
    }

    /// Who paused a flow: names the owner when the owner paused it; otherwise says "Paused".
    static func pausedStatus(_ flow: FlowSummary, agentName: (String) -> String?) -> String {
        if flow.disabled?.by == "owner", let owner = flow.owner {
            return String(localized: .Flows.flowPausedBy(name: agentName(owner) ?? owner))
        }
        return String(localized: .Flows.flowPaused)
    }

    /// How long ago something was: "just now", "2 min ago", "3 h ago", "2 days ago".
    static func ago(_ epochMs: Int64, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(epochMs) / 1_000)
        if seconds < 60 { return String(localized: .Flows.ageJustNow) }
        if seconds < 3_600 { return String(localized: .Flows.ageMinAgo(minutes: Int(seconds / 60))) }
        if seconds < 86_400 { return String(localized: .Flows.ageHAgo(hours: Int(seconds / 3_600))) }
        return String(localized: .Flows.ageDaysAgo(n: Int(seconds / 86_400)))
    }

    /// The state at the top of an automation's page, with how long ago it ran last: "Running · last run 2 min ago".
    static func stateAndRun(_ flow: FlowSummary, audience: String, agentName: (String) -> String?, now: Date) -> String {
        let state = cardStatus(flow, audience: audience, agentName: agentName)
        guard let run = flow.lastRun else { return state }
        let age = ago(run.atMs, now: now)
        // "Last run failed" says already what the age belongs to.
        let saysRun = flow.state != FlowState.removed && flow.state != FlowState.disabled && flow.persona?.off != true && run.outcome == "failed"
        return "\(state) · \(saysRun ? age : String(localized: .Flows.flowLastRan(age: age)))"
    }

    /// Who made it. Nil when the computer doesn't say so of a copy of a template: its owner is whose copy it is, not who made it.
    static func setUpBy(_ flow: FlowSummary, personaName: (String) -> String, agentName: (String) -> String?) -> String? {
        if let persona = flow.persona, isKeptByPersona(flow) { return personaLabel(personaTitle(persona, fallback: personaName)) }
        switch flow.madeBy?.kind {
        case "agent": return flow.madeBy?.agentID.flatMap(agentName) ?? String(localized: .Flows.aFonsoFirst)
        case "operator": return String(localized: .Flows.flowYou)
        case "module": return flow.madeBy?.module.map { ModuleNames.name(for: $0) }
        default: return flow.template == nil ? flow.owner.flatMap(agentName) : nil
        }
    }

    static func parameterWords(_ flow: FlowSummary) -> [String] {
        func strings(_ value: JSONValue) -> [String] {
            switch value {
            case .string(let text): return [text]
            case .array(let array): return array.flatMap(strings)
            case .object(let object): return object.keys.sorted().compactMap { object[$0] }.flatMap(strings)
            default: return []
            }
        }
        guard let params = flow.params else { return [] }
        return params.keys.sorted().compactMap { params[$0] }.flatMap(strings)
    }
}
