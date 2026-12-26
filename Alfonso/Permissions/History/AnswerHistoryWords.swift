import Foundation

/// The names an entry's ids are read with. They come from what the phone holds
/// for the Permissions page: the paired computers, the Fonsos, and itself.
struct AnswerHistoryNames: Hashable, Sendable {
    static let unnamedComputer = "the computer"

    /// The paired computers' names, by the key the list knows them by.
    var computers: [String: String] = [:]
    /// The Fonsos' names, by their ids.
    var agents: [String: String] = [:]
    /// The fingerprint this phone's computers know it by.
    var ownFingerprint: String?
    /// What this phone or tablet is called: the system's own word for it.
    var ownKind = ""

    func computer(_ id: String) -> String { computers[id] ?? Self.unnamedComputer }
}

/// How the history words an entry.
enum AnswerHistoryWords {
    static let anotherDevice = "Another device"

    /// The answer as its computer words it. The app makes none from a button's
    /// text, so without the computer's word it quotes the button.
    static func answer(_ entry: AnswerHistoryEntry) -> String? {
        entry.choice.map { $0.answer ?? "“\($0.label)”" }
    }

    static func isRefusal(_ entry: AnswerHistoryEntry) -> Bool {
        ElicitationEffect(wire: entry.choice?.effect).isDecline
    }

    /// How a row's answer word is coloured. Only an explicit grant gets the
    /// ordinary answer ink and only a decline gets brick; a removal, a deletion
    /// or an effect this build doesn't know stays neutral, like the other words.
    enum Tone: Hashable, Sendable { case grant, refusal, neutral }

    static func tone(_ entry: AnswerHistoryEntry) -> Tone {
        switch ElicitationEffect(wire: entry.choice?.effect) {
        case .grant: return .grant
        case .decline: return .refusal
        case .other: return .neutral
        }
    }

    static func fonso(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames) -> String? {
        guard let subject = entry.subject, !subject.quickSession, !subject.federated, let id = subject.fonsoID else { return nil }
        // For a tool's request the computer keeps the id where the name belongs.
        let label = subject.label.flatMap { [subject.agentID, subject.headAgentID].contains($0) ? nil : $0 }
        return names.agents[id] ?? label ?? "A Fonso"
    }

    /// Who asked, and for whom when that's somebody else: "Cedar",
    /// "Cedar’s worker “Repair the import”" or "Credential Vault, for Cedar and Marble".
    static func asker(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames) -> String? {
        if entry.kind == "history_deleted" { return nil }
        // Neither a quick session nor a Fonso on another computer is one of our Fonsos;
        // its own served label names it.
        if let subject = entry.subject, subject.quickSession || subject.federated { return subject.label }
        let asker = whoAsked(entry, names: names)
        guard !entry.about.isEmpty else { return asker }
        // A list for all Fonsos can have forty.
        let shown = entry.about.count > 3 ? 2 : entry.about.count
        var fonsos = entry.about.prefix(shown).map { names.agents[$0] ?? "a Fonso" }
        if shown < entry.about.count { fonsos.append("\(entry.about.count - shown) more") }
        let whom = fonsos.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return asker.map { "\($0), for \(whom)" } ?? "For \(whom)"
    }

    private static func whoAsked(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames) -> String? {
        guard let subject = entry.subject else { return nil }
        guard subject.viaWorker, let fonso = fonso(entry, names: names) else {
            return fonso(entry, names: names) ?? subject.label
        }
        return subject.workerTitle.map { "\(fonso)’s worker “\($0)”" } ?? "\(fonso)’s worker"
    }

    /// The Fonso that answered for its worker, nil for a person's answer.
    static func answeringFonso(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames) -> String? {
        guard entry.answeredBy.kind == .fonso else { return nil }
        return entry.answeredBy.agentID.flatMap { names.agents[$0] } ?? fonso(entry, names: names) ?? "a Fonso"
    }

    /// The device the person answered on. Nil for a Fonso's answer, and for one
    /// whose computer doesn't know the device, such as an answer in the Catalog:
    /// that can have been this phone, too.
    static func device(_ located: LocatedAnswer, names: AnswerHistoryNames) -> String? {
        let answerer = located.entry.answeredBy
        guard answerer.kind != .fonso else { return nil }
        if let device = answerer.device, device == names.ownFingerprint { return "This \(names.ownKind)" }
        if let name = answerer.deviceName { return answerer.deviceRemoved ? "\(name) (removed)" : name }
        if answerer.device == nil, answerer.surface == AnswerHistoryEntry.Answerer.desktop {
            return "Alfonso on \(names.computer(located.computerID))"
        }
        return answerer.device == nil ? nil : anotherDevice
    }

    /// What stands after the answer in a row: the device, or "by Cedar".
    static func place(_ located: LocatedAnswer, names: AnswerHistoryNames) -> String? {
        answeringFonso(located.entry, names: names).map { "by \($0)" } ?? device(located, names: names)
    }

    // MARK: Times

    static func time(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }

    /// "24 December 2026, 13:47:09"
    static func fullTime(_ date: Date) -> String {
        "\(date.formatted(.dateTime.day().month(.wide).year())), \(date.formatted(.dateTime.hour().minute().second()))"
    }

    /// "Today", "Yesterday", then "Monday, 21 December", with the year when it's another one.
    static func day(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        var day = style.day().month(.wide)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
        return "\(date.formatted(style.weekday(.wide))), \(date.formatted(day))"
    }

    // MARK: Computers that aren't in the list

    static func absence(_ computer: String, _ reason: AnswerHistoryTimeline.Absence, isPartlyShown: Bool) -> String {
        let name = computer == AnswerHistoryNames.unnamedComputer ? "The computer" : computer
        switch reason {
        case .noAnswer where isPartlyShown: return "\(name) doesn’t answer. Some of its history isn’t in this list."
        case .noAnswer: return "\(name) doesn’t answer. Its history isn’t in this list."
        case .notOffered: return "\(name) doesn’t keep a history yet."
        case .unreadable: return "Couldn’t read the history on \(computer). It isn’t in this list."
        }
    }

    static func unreachable(_ computer: String, _ reason: AnswerHistoryTimeline.Absence) -> String {
        switch reason {
        case .noAnswer: "Couldn’t reach \(computer). Pull to try again."
        case .notOffered: absence(computer, reason, isPartlyShown: false)
        case .unreadable: "Couldn’t read the history on \(computer). Pull to try again."
        }
    }
}
