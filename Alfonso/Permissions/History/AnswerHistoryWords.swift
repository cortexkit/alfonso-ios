import Foundation

/// The names an entry's ids are read with. They come from what the phone holds
/// for the Permissions page: the paired computers, the Fonsos, and itself.
struct AnswerHistoryNames: Hashable, Sendable {
    /// The paired computers' names, by the key the list knows them by.
    var computers: [String: String] = [:]
    /// The Fonsos' names, by their ids.
    var agents: [String: String] = [:]
    /// The fingerprint this phone's computers know it by.
    var ownFingerprint: String?
    /// What this phone or tablet is called: the system's own word for it.
    var ownKind = ""
    /// Labels for computers named by machine ID inside the stored words.
    var computersByMachineID: [String: String] = [:]

    /// Nil for a computer without a name, which the sentences call "the computer".
    func computer(_ id: String) -> String? { computers[id] }
}

/// How the history words an entry.
enum AnswerHistoryWords {
    static let anotherDevice = String(localized: .Permissions.answersAnotherDevice)

    /// The answer as its computer words it. The app makes none from a button's
    /// text, so without the computer's word it quotes the button.
    static func answer(_ entry: AnswerHistoryEntry) -> String? {
        entry.choice.map { $0.answer ?? String(localized: .Permissions.answersAnswerQuoted(label: $0.label)) }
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

    /// A Fonso that an entry is about. A sentence with an unnamed one has a form of its own.
    enum Fonso: Equatable {
        case named(String), unnamed

        var name: String? {
            if case let .named(name) = self { name } else { nil }
        }
        /// What stands where the Fonso is named alone.
        var title: String { name ?? String(localized: .Permissions.aFonsoFirst) }
    }

    static func fonso(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames, subjectLabel: String? = nil) -> Fonso? {
        guard let subject = entry.subject, !subject.quickSession, !subject.federated, let id = subject.fonsoID else { return nil }
        // For a tool's request the computer keeps the id where the name belongs.
        let label = subject.label.flatMap { [subject.agentID, subject.headAgentID].contains($0) ? nil : $0 }
        return (names.agents[id] ?? subjectLabel ?? label).map(Fonso.named) ?? .unnamed
    }

    /// Who asked, and for whom when that's somebody else: "Cedar",
    /// "Cedar’s worker “Repair the import”" or "Credential Vault, for Cedar and Marble".
    static func asker(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames, locale: Locale = .current, subjectLabel: String? = nil) -> String? {
        if entry.kind == "history_deleted" { return nil }
        // Neither a quick session nor a Fonso on another computer is one of our Fonsos;
        // its own served label names it.
        if let subject = entry.subject, subject.quickSession || subject.federated { return subjectLabel ?? subject.label }
        let asker = whoAsked(entry, names: names, subjectLabel: subjectLabel)
        guard !entry.about.isEmpty else { return asker }
        // A list for all Fonsos can have forty.
        let shown = entry.about.count > 3 ? 2 : entry.about.count
        var fonsos = entry.about.prefix(shown).map { names.agents[$0] ?? String(localized: .Permissions.answersAboutAFonso) }
        if shown < entry.about.count { fonsos.append(String(localized: .Permissions.answersAboutMore(count: entry.about.count - shown))) }
        let whom = fonsos.formatted(.list(type: .and).locale(SentenceValues(locale: locale).numbers))
        return asker.map { String(localized: .Permissions.answersAskedFor(asker: $0, fonsos: whom)) } ?? String(localized: .Permissions.answersFor(fonsos: whom))
    }

    private static func whoAsked(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames, subjectLabel: String?) -> String? {
        guard let subject = entry.subject else { return nil }
        guard let asker = fonso(entry, names: names, subjectLabel: subjectLabel) else { return subjectLabel ?? subject.label }
        guard subject.viaWorker else { return asker.title }
        return subject.workerTitle.map { String(localized: .Permissions.answersAskerWorkerTitled(fonso: asker.name, title: $0)) }
            ?? String(localized: .Permissions.answersAskerWorker(fonso: asker.name))
    }

    /// The Fonso that answered for its worker, nil for a person's answer.
    static func answeringFonso(_ entry: AnswerHistoryEntry, names: AnswerHistoryNames) -> AnsweringFonso? {
        guard entry.answeredBy.kind == .fonso else { return nil }
        if let name = entry.answeredBy.agentID.flatMap({ names.agents[$0] }) { return .named(name) }
        switch fonso(entry, names: names) {
        case let .named(name)?: return .named(name)
        case .unnamed?: return .asker
        case nil: return .unknown
        }
    }

    enum AnsweringFonso: Equatable {
        case named(String)
        /// The Fonso of the entry itself, which has no name here.
        case asker
        case unknown

        /// After the answer in a row.
        var place: String {
            switch self {
            case let .named(name): String(localized: .Permissions.answersBy(fonso: name))
            case .asker: String(localized: .Permissions.answersByTheAsker)
            case .unknown: String(localized: .Permissions.answersByAFonso)
            }
        }

        /// Above the answer on its page.
        var heading: String {
            switch self {
            case let .named(name): String(localized: .Permissions.answersAnswerOf(fonso: name))
            case .asker: String(localized: .Permissions.answersAnswerOfTheAsker)
            case .unknown: String(localized: .Permissions.answersAnswerOfAFonso)
            }
        }
    }

    /// The device the person answered on. Nil for a Fonso's answer, and for one
    /// whose computer doesn't know the device, such as an answer in the Catalog:
    /// that can have been this phone, too.
    static func device(_ located: LocatedAnswer, names: AnswerHistoryNames) -> String? {
        let answerer = located.entry.answeredBy
        guard answerer.kind != .fonso else { return nil }
        if let device = answerer.device, device == names.ownFingerprint { return String(localized: .Permissions.answersThisDevice(device: names.ownKind)) }
        if let name = answerer.deviceName { return answerer.deviceRemoved ? String(localized: .Permissions.answersDeviceRemoved(name: name)) : name }
        if answerer.device == nil, answerer.surface == AnswerHistoryEntry.Answerer.desktop {
            return String(localized: .Permissions.answersOnAlfonso(computer: names.computer(located.computerID)))
        }
        return answerer.device == nil ? nil : anotherDevice
    }

    /// What stands after the answer in a row: the device, or "by Cedar".
    static func place(_ located: LocatedAnswer, names: AnswerHistoryNames) -> String? {
        answeringFonso(located.entry, names: names)?.place ?? device(located, names: names)
    }

    // MARK: Times

    static func time(_ date: Date, locale: Locale = .current) -> String { SentenceValues(locale: locale).time(date) }

    /// "24 December 2026, 13:47:09"
    static func fullTime(_ date: Date, locale: Locale = .current) -> String {
        let values = SentenceValues(locale: locale)
        return "\(values.day(date, year: .always)), \(values.timeWithSeconds(date))"
    }

    /// "Today", "Yesterday", then "Monday, 21 December", with the year when it's another one.
    static func day(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: .Permissions.dayToday) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: .Permissions.dayYesterday)
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        var day = style.day().month(.wide)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
        return "\(date.formatted(style.weekday(.wide))), \(date.formatted(day))"
    }

    // MARK: Computers that aren't in the list

    static func absence(_ computer: String?, _ reason: AnswerHistoryTimeline.Absence, isPartlyShown: Bool) -> String {
        switch reason {
        case .noAnswer where isPartlyShown: return String(localized: .Permissions.answersSilentPartly(computer: computer))
        case .noAnswer: return String(localized: .Permissions.answersSilent(computer: computer))
        case .notOffered: return String(localized: .Permissions.answersNotKept(computer: computer))
        case .unreadable: return String(localized: .Permissions.answersUnreadable(computer: computer))
        }
    }

    static func unreachable(_ computer: String?, _ reason: AnswerHistoryTimeline.Absence) -> String {
        switch reason {
        case .noAnswer: String(localized: .Permissions.answersUnreachable(computer: computer))
        case .notOffered: absence(computer, reason, isPartlyShown: false)
        case .unreadable: String(localized: .Permissions.answersUnreadableOnly(computer: computer))
        }
    }
}
