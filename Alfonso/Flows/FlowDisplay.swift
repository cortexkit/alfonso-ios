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
           calendar.isDate(date, inSameDayAs: tomorrow) { return "\(time) tomorrow" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "\(time) yesterday" }
        return "\(time) on \(day(milliseconds))"
    }

    func day(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return text(date, template: sameYear ? "dMMM" : "dMMMyyyy")
    }

    func scheduledTime(_ spelling: String) -> String? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = iso.date(from: spelling)
        iso.formatOptions = [.withInternetDateTime]
        guard let date = fractional ?? iso.date(from: spelling) else { return nil }
        // Away from home the phone's clock shows another hour, so the time names its zone.
        let time = text(date, template: "jmm") + zoneName(calendar.timeZone, as: calendar.timeZone.identifier)
        if calendar.isDate(date, inSameDayAs: now) { return "Today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow at \(time)"
        }
        return "\(day(Int64(date.timeIntervalSince1970 * 1_000))) at \(time)"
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
        func every(_ count: Int, _ unit: String) -> String { count == 1 ? "Every \(unit)" : "Every \(count) \(unit)s" }
        if fields[4] == "*" {
            if fields[1] == "*" {
                if fields[0] == "*" { return every(1, "minute") }
                if let count = step(fields[0], below: 60) { return every(count, "minute") }
                return number(fields[0], below: 60).map { _ in every(1, "hour") }
            }
            if let count = step(fields[1], below: 24) { return number(fields[0], below: 60).map { _ in every(count, "hour") } }
        }
        guard let minute = number(fields[0], below: 60), let hour = number(fields[1], below: 24) else { return nil }
        let days: String
        switch fields[4] {
        case "*": days = "Daily"
        case "1-5": days = "Weekdays"
        default:
            // Sunday is both 0 and 7.
            guard let day = number(fields[4], below: 8) else { return nil }
            days = "Every " + ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][day % 7]
        }
        let id = zone ?? "UTC"
        guard let scheduleZone = TimeZone(identifier: id) else { return nil }
        return "\(days) at \(String(format: "%02d:%02d", hour, minute))\(zoneName(scheduleZone, as: id))"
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

    static func personaLabel(_ title: String) -> String { "\(title) persona" }

    static func personaTitle(_ persona: FlowPersona, fallback: (String) -> String) -> String {
        displayText(persona.title) ?? fallback(persona.id)
    }

    static func cameFrom(_ flow: FlowSummary, template: FlowTemplate?, personaName: (String) -> String,
                         agentName: (String) -> String?, installs: [FlowInstall] = [],
                         dates: FlowDateText) -> String? {
        if let persona = flow.persona {
            return "Comes with the \(personaLabel(personaTitle(persona, fallback: personaName)))"
        }
        if let id = flow.template {
            let title = displayText(template?.title) ?? id
            let origin = "Made from \(title)"
            if flow.madeBy?.kind == "operator" { return "\(origin) by you" }
            // A template's owner is whose copy it is, not necessarily who made it.
            guard flow.madeBy?.kind == "agent", let id = flow.madeBy?.agentID,
                  let name = agentName(id) else { return origin }
            return "\(origin) by \(name)"
        }
        guard let owner = flow.owner else { return nil }
        let installed = "Installed by \(agentName(owner) ?? owner)"
        guard let date = installs.first(where: {
            $0.version == flow.version && $0.state == "approved" && $0.approval?.kind == "card"
        })?.decidedAtMs else { return installed }
        return "\(installed), approved by you on \(dates.day(date))"
    }

    static func makers(_ makers: FlowTemplate.Makers, personaName: (String) -> String) -> String {
        if makers.agents == true { return "Every Fonso may make one" }
        let names = (makers.personas ?? []).map { id in displayText(makers.personaTitles?[id]) ?? personaName(id) }
        guard let last = names.last else { return "No Fonso may make one" }
        let joined = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " or " + last
        return "Every Fonso with the \(personaLabel(joined)) may make one"
    }

    static func isFailed(_ flow: FlowSummary) -> Bool {
        flow.state == FlowState.needsReconcile || (flow.lastRun?.outcome == "failed" && flow.state != FlowState.disabled)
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
            let word: String
            switch unit {
            case "s": word = "second"
            case "m": word = "minute"
            case "h": word = "hour"
            case "d": word = "day"
            default: return fallback
            }
            return count == 1 ? "Every \(word)" : "Every \(count) \(word)s"
        }
        guard let events = trigger.events, events.count == 1, let event = events.first else { return fallback }
        switch (event.module, event.name) {
        case ("plexus", "pull_request_review"): return "A pull request gets feedback"
        case ("magic-context", "docs_proposal"): return "New proposal from Magic Context"
        case ("magic-context", "memory_keeper_list"): return "When Magic Context’s memory review has items"
        default: return fallback
        }
    }

    static func stopText(_ flow: FlowSummary) -> String? {
        flow.ends == "first_match" ? "After the first match" : nil
    }

    static func cardStatus(_ flow: FlowSummary, audience: String, agentName: (String) -> String?) -> String {
        if flow.state == FlowState.removed { return "Removed" }
        if flow.persona?.off == true {
            let name = flow.owner.map { agentName($0) ?? $0 } ?? audience
            return "Turned off for \(name)"
        }
        // Somebody may have paused it because it fails, so that comes first.
        if flow.state == FlowState.disabled { return pausedStatus(flow, agentName: agentName) }
        if flow.lastRun?.outcome == "failed" { return "Last run failed" }
        switch flow.state {
        case FlowState.enabled: return isWaiting(flow) ? "Waiting" : "Running"
        default: return stateLabel(flow)
        }
    }

    /// Who paused a flow: names the owner when the owner paused it; otherwise says "Paused".
    static func pausedStatus(_ flow: FlowSummary, agentName: (String) -> String?) -> String {
        if flow.disabled?.by == "owner", let owner = flow.owner {
            return "Paused by \(agentName(owner) ?? owner)"
        }
        return "Paused"
    }

    static func cardRun(_ run: FlowLastRun, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(run.atMs) / 1_000)
        let age: String
        if seconds < 60 { age = "just now" }
        else if seconds < 3_600 { age = "\(Int(seconds / 60)) min ago" }
        else if seconds < 86_400 { age = "\(Int(seconds / 3_600)) h ago" }
        else {
            let days = Int(seconds / 86_400)
            age = days == 1 ? "1 day ago" : "\(days) days ago"
        }
        return "last run \(runOutcomeLabel(run.outcome).lowercased()) \(age)"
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
