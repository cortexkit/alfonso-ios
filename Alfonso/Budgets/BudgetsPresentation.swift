import UIKit

@MainActor
struct BudgetsPresentation {
    enum Artwork { case symbol(String), creature(UIImage?), provider(String), none }
    enum Tone: Equatable { case green, amber, red }

    struct Period {
        let amount: Decimal?
        var limit: UInt64? = nil
        var reached = false

        init(amount: Decimal?, limit: UInt64? = nil, reached: Bool = false) {
            self.amount = amount
            self.limit = limit
            self.reached = reached
        }

        init(_ wire: BudgetStatus.Period) {
            self.init(amount: wire.spend.total, limit: wire.limitNanos, reached: wire.reached)
        }

        var fraction: CGFloat {
            guard let amount, let limit else { return 0 }
            if limit == 0 { return amount > 0 ? 1 : 0 }
            return min(1, CGFloat(NSDecimalNumber(decimal: amount / Decimal(limit)).doubleValue))
        }

        var tone: Tone? {
            guard let amount, let limit else { return nil }
            if reached { return .red }
            return amount * 5 >= Decimal(limit) * 4 ? .amber : .green
        }

        static func money(_ nanos: Decimal) -> String {
            SentenceValues().dollars(nanos / 1_000_000_000)
        }

        var limitText: String? { limit.map { SentenceValues().shortDollars(Decimal($0) / 1_000_000_000) } }
    }

    struct Row {
        let name: String
        var detail: String? = nil
        /// What the person should know about these amounts, in amber.
        var warnings: [String] = []
        let artwork: Artwork
        let today: Period
        let month: Period
        var ownLimits = false
    }

    struct Fold {
        let visible: [Row]
        let folded: [Row]

        init(_ rows: [Row]) {
            func spent(_ row: Row) -> Decimal { row.month.amount ?? 0 }
            func active(_ row: Row) -> Bool { spent(row) > 0 || row.ownLimits }
            func byName(_ a: Row, _ b: Row) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
            visible = rows.filter(active).sorted { a, b in spent(a) == spent(b) ? byName(a, b) : spent(a) > spent(b) }
            folded = rows.filter { !active($0) }.sorted(by: byName)
        }

        var title: String { String(localized: .Budgets.budgetFolded(count: folded.count)) }
    }

    struct EventRow {
        let title: String
        let detail: String
        let cardID: String?
    }

    let reading: BudgetsModel.Reading
    let names: BudgetNames
    let paired: [BudgetsModel.Computer]
    let machineIDs: [String: String]
    let now: Date
    var calendar = Calendar.current
    var locale = Locale.current

    private var status: BudgetStatus { reading.status }
    var asksFirst: Bool { status.atLimit == "card" }
    /// The Spending Tracker sends `stop`.
    var stopPaidWork: Bool { status.whenUnreachable == "stop" }

    var noLimits: Bool { status.hasNoLimits }

    var zoneSentence: String {
        let id = status.timeZone
        let zone = TimeZone(identifier: id)?.localizedName(for: .generic, locale: .current) ?? id
        return String(localized: .Budgets.budgetsZone(zone: zone))
    }

    var overall: Row {
        row(String(localized: .Budgets.budgetAllUsage), nil, .none, status.overall)
    }

    /// The calls that today's amount doesn't have yet.
    var notPriced: String? {
        let count = status.unresolvedUnmatchedMeteredCalls
        return count > 0 ? String(localized: .Budgets.budgetNoPrice(calls: count)) : nil
    }

    /// The limit that a Fonso without one of its own has.
    var fonsoLimit: (name: String, values: [String]) {
        let limits = status.alfonsoDefault
        func amount(_ nanos: UInt64) -> String { SentenceValues().shortDollars(Decimal(nanos) / 1_000_000_000) }
        let values = [limits.dayNanos.map { String(localized: .Budgets.budgetADay(amount: amount($0))) },
                      limits.monthNanos.map { String(localized: .Budgets.budgetAMonth(amount: amount($0))) }].compactMap(\.self)
        let someHaveTheirOwn = status.alfonso.values.contains { $0.day.source == "override" || $0.month.source == "override" }
        return (String(localized: someHaveTheirOwn ? .Budgets.budgetEachOtherFonso : .Budgets.budgetEachFonso),
                values.isEmpty ? [String(localized: .Budgets.budgetNone)] : values)
    }

    var alfonsos: Fold {
        Fold(Set(names.agents.keys).union(status.alfonso.keys).sorted().map { id in
            let name = names.agents[id]
            let amounts = status.alfonso[id]
            let own = amounts?.day.source == "override" || amounts?.month.source == "override"
            return row(name?.name ?? String(localized: .Budgets.anotherFonsoFirst), nil, .creature(name?.creature), amounts, own: own, usesDefaults: true)
        })
    }

    var projects: Fold {
        let known = names.projects
        let counts = Dictionary(known.values.map { ($0.name, 1) }, uniquingKeysWith: +)
        return Fold(Set(known.keys).union(status.project.keys).sorted().map { id in
            let name = known[id]
            let amounts = status.project[id]
            // The workspace only tells two projects with one name apart.
            let workspace = name.flatMap { counts[$0.name, default: 0] > 1 ? $0.workspace : nil }
            return row(name?.name ?? String(localized: .Budgets.budgetAnotherProject), workspace, .symbol("folder"), amounts,
                own: amounts?.day.limitNanos != nil || amounts?.month.limitNanos != nil)
        })
    }

    var signIns: [Row] {
        status.signIn.keys.sorted().compactMap { id in
            guard let amounts = status.signIn[id] else { return nil }
            let name = names.signIns[id]
            return row(name?.name ?? String(localized: .Budgets.budgetAnotherSignIn), name?.detail,
                name.map { .provider($0.provider) } ?? .none, amounts)
        }.sorted { ($0.month.amount ?? 0) > ($1.month.amount ?? 0) }
    }

    struct UncountedKey {
        let credentialID: String
        /// Nil for a key without a known provider.
        let knownName: String?
        let artwork: Artwork
        let count: Int

        /// On a line of its own.
        var name: String { knownName ?? String(localized: .Budgets.budgetAnotherKey) }
        var calls: String { String(localized: .Budgets.budgetCalls(calls: count)) }
    }

    /// The keys that no limit counts, named as on Sign-ins & keys. An id is
    /// never shown, so a key without a known provider has no name.
    var uncountedKeys: [UncountedKey] {
        (status.unknownPayer?.keys ?? []).map { key in
            let name = names.signIns[key.credentialId] ?? BudgetNames.provider(of: key.credentialId)
            return UncountedKey(credentialID: key.credentialId, knownName: name?.cardTitle,
                                artwork: name.map { .provider($0.provider) } ?? .symbol("key"), count: key.callsThisMonth)
        }
    }

    private func row(_ name: String, _ detail: String?, _ artwork: Artwork, _ amounts: BudgetStatus.Row?,
                     own: Bool = false, usesDefaults: Bool = false) -> Row {
        Row(name: name, detail: detail, artwork: artwork,
            today: amounts.map { Period($0.day) } ?? Period(amount: 0, limit: usesDefaults ? status.alfonsoDefault.dayNanos : nil),
            month: amounts.map { Period($0.month) } ?? Period(amount: 0, limit: usesDefaults ? status.alfonsoDefault.monthNanos : nil),
            ownLimits: own)
    }

    /// Whether `computer` has other limits, or can only say that something differs.
    private func limitsDiffer(on computer: BudgetStatus.Computer) -> Bool {
        guard !computer.limitsMatch else { return false }
        return computer.differs?.contains { $0.what == "limits" } == true || differences(of: computer).isEmpty
    }

    /// All that other computers have set differently, in sentences.
    var differences: [String] {
        (status.computers ?? []).filter { !$0.limitsMatch }.flatMap { computer in
            let limits = limitsDiffer(on: computer)
                ? [String(localized: .Budgets.budgetsDifferOn(computer: name(machine: computer.computer, reportedName: computer.name)))] : []
            return limits + differences(of: computer)
        }
    }

    /// What else `computer` has set differently, in sentences. A setting or a
    /// choice this app doesn't know is left out.
    private func differences(of computer: BudgetStatus.Computer) -> [String] {
        let here = reading.computer.name
        let there = name(machine: computer.computer, reportedName: computer.name)
        return (computer.differs ?? []).compactMap { difference in
            switch (difference.what, difference.here, difference.there) {
            case ("at_limit", "card", "refuse"):
                String(localized: .Budgets.budgetsDifferStops(there: there, here: here))
            case ("at_limit", "refuse", "card"):
                String(localized: .Budgets.budgetsDifferAsks(there: there, here: here))
            case ("when_unreachable", "keep_going", "stop"):
                String(localized: .Budgets.budgetsDifferUncheckedStops(there: there, here: here))
            case ("when_unreachable", "stop", "keep_going"):
                String(localized: .Budgets.budgetsDifferUncheckedGoesOn(there: there, here: here))
            case let ("time_zone", _, zone?) where TimeZone(identifier: zone) != nil:
                String(localized: .Budgets.budgetsDifferZone(there: there, zone: zone))
            default:
                nil
            }
        }
    }

    var computerRows: [Row] {
        let reports = status.computers ?? []
        let day = status.overall.day.byComputer ?? [:]
        let month = status.overall.month.byComputer ?? [:]
        let recorded = Set(reports.map(\.computer)).union(day.keys).union(month.keys)
        let missing = paired.filter { !recorded.contains(machineIDs[$0.key] ?? "") }
        guard recorded.count + missing.count > 1 else { return [] }
        let served = reports.map { report in
            computer(name: name(machine: report.computer, reportedName: report.name), report: report,
                day: day[report.computer], month: month[report.computer])
        }
        let sharesWithoutMetadata = recorded.subtracting(reports.map(\.computer)).sorted().map { id in
            computer(name: name(machine: id), report: nil, day: day[id], month: month[id])
        }
        return served + sharesWithoutMetadata + missing.map { computer(name: $0.name, report: nil, day: nil, month: nil) }
    }

    private func name(machine: String, reportedName: String? = nil) -> String? {
        // A computer restored from another one's backup has the same id. Then the id can't say which of the two it is.
        let matches = paired.filter { machineIDs[$0.key] == machine }
        return (matches.count == 1 ? matches[0].name : nil) ?? reportedName
    }

    private func computer(name: String?, report: BudgetStatus.Computer?, day: BudgetStatus.Spend?,
                          month: BudgetStatus.Spend?) -> Row {
        let name = name ?? String(localized: .Budgets.budgetsAnotherComputer)
        let hasPart = day != nil || month != nil
        if let report, !report.this, report.timeZone == nil, !hasPart {
            return Row(name: name, detail: String(localized: .Budgets.budgetUpdateBoth(computer: reading.computer.name)),
                       warnings: [String(localized: .Budgets.budgetSpendingUnread)], artwork: .symbol("desktopcomputer"),
                       today: Period(amount: nil), month: Period(amount: nil))
        }
        let reported = report?.writtenAtMs.map(Self.date) ?? (report?.this == true && hasPart ? reading.readAt : nil)
        let stale = report?.stale == true || (reported.map { now.timeIntervalSince($0) > 5 * 60 } ?? false)
        var detail: String?, warnings: [String] = []
        if stopPaidWork, report?.this == true, status.syncedAtMs == nil {
            warnings.append(String(localized: .Budgets.budgetNotSynced))
        } else if let reported {
            if stale { warnings.append(String(localized: .Budgets.budgetLastReport(time: reportTime(reported)))) }
        } else {
            detail = String(localized: .Budgets.budgetNoReport)
        }
        if let report, !report.limitsMatch {
            warnings.append(String(localized: limitsDiffer(on: report) ? .Budgets.budgetLimitsDiffer : .Budgets.budgetRulesDiffer))
        }
        return Row(name: name, detail: detail, warnings: warnings, artwork: .symbol("desktopcomputer"),
                   today: Period(amount: day?.total), month: Period(amount: month?.total))
    }

    func events(cardIsOpen: (String) -> Bool) -> [EventRow] {
        reading.events.sorted { $0.atMs > $1.atMs }.compactMap { event in
            guard let title = reached(event) else { return nil }
            let card = event.decision == "pending" ? event.cardId.flatMap { cardIsOpen($0) ? $0 : nil } : nil
            let disposition = card != nil ? String(localized: .Budgets.budgetWaits) : event.decision == "pending" ? String(localized: .Budgets.budgetAskedFirst) : String(localized: .Budgets.budgetRefused)
            let date = Self.date(event.atMs)
            let day = calendar.isDate(date, inSameDayAs: now) ? String(localized: .Budgets.dayToday)
                : calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } == true
                    ? String(localized: .Budgets.dayYesterday) : values.day(date, month: .abbreviated, year: .never)
            return EventRow(title: title, detail: "\(day) \(clock(date)) · \(disposition)", cardID: card)
        }
    }

    /// Who reached which limit, or nil for a limit this app doesn't know.
    private func reached(_ event: BudgetEvents.Event) -> String? {
        let limit = event.limit
        guard limit.period == "day" || limit.period == "month" else { return nil }
        let isDaily = limit.period == "day", amount = Period.money(Decimal(limit.limitNanos))
        func named(_ name: String) -> String {
            isDaily ? String(localized: .Budgets.budgetHitDay(name: name, limit: amount)) : String(localized: .Budgets.budgetHitMonth(name: name, limit: amount))
        }
        switch limit.scope {
        case "overall":
            return isDaily ? String(localized: .Budgets.budgetHitDayAll(limit: amount)) : String(localized: .Budgets.budgetHitMonthAll(limit: amount))
        case "alfonso":
            if let name = (limit.id ?? event.agentId).flatMap({ names.agents[$0]?.name }) { return named(name) }
            return isDaily ? String(localized: .Budgets.budgetHitDayAFonso(limit: amount)) : String(localized: .Budgets.budgetHitMonthAFonso(limit: amount))
        case "project":
            if let name = (limit.id ?? event.projectId).flatMap({ names.projects[$0]?.name }) { return named(name) }
            return isDaily ? String(localized: .Budgets.budgetHitDayAProject(limit: amount)) : String(localized: .Budgets.budgetHitMonthAProject(limit: amount))
        case "sign_in":
            if let name = limit.id.flatMap({ names.signIns[$0]?.name }) { return named(name) }
            return isDaily ? String(localized: .Budgets.budgetHitDayASignIn(limit: amount)) : String(localized: .Budgets.budgetHitMonthASignIn(limit: amount))
        default:
            return nil
        }
    }

    private func reportTime(_ date: Date) -> String {
        let time = clock(date)
        return calendar.isDate(date, inSameDayAs: now) ? time
            : String(localized: .Budgets.budgetReportDay(day: values.day(date, month: .abbreviated, year: .never), time: time))
    }

    func clock(_ date: Date) -> String { values.time(date) }
    private var values: SentenceValues { SentenceValues(now: now, locale: locale, calendar: calendar) }

    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1_000) }

    static func unavailable(_ failure: BudgetsModel.Failure, computerCount: Int, lastTime: String?) -> String {
        // Only the first kind can be without a computer.
        let name = failure.computerName ?? String(localized: .Budgets.budgetsAnotherComputer)
        switch failure.kind {
        case .notAnswering:
            if computerCount > 1 {
                return lastTime.map { String(localized: .Budgets.budgetsUnansweredAllOld(time: $0)) } ?? String(localized: .Budgets.budgetsUnansweredAll)
            }
            return lastTime.map { String(localized: .Budgets.budgetsUnansweredOld(computer: failure.computerName, time: $0)) }
                ?? String(localized: .Budgets.budgetsUnanswered(computer: failure.computerName))
        case .trackerDown:
            return String(localized: .Budgets.budgetsDown(name: name))
        case .older:
            return String(localized: .Budgets.budgetsOlder(computer: name, again: name))
        case .notOffered:
            return String(localized: .Budgets.budgetsClosed(name: name))
        }
    }
}
