import Foundation

/// How the Quotas page groups and words insula's readings, kept apart from the
/// views so it can be checked without drawing them.
enum QuotasPresentation {
    /// How much room a limit, an account or a provider has left.
    enum Tone: Int, Comparable, Equatable, Sendable {
        case plenty
        /// 80% or more used.
        case tight
        /// All of it used.
        case usedUp
        /// No reading to judge.
        case unknown

        static func < (lhs: Tone, rhs: Tone) -> Bool { lhs.severity < rhs.severity }

        /// Used up is the most pressing, then tight, then a missing reading.
        private var severity: Int {
            switch self {
            case .plenty: 0
            case .unknown: 1
            case .tight: 2
            case .usedUp: 3
            }
        }
    }

    static func tone(usedPercent: Double) -> Tone {
        if usedPercent >= 100 { return .usedUp }
        if usedPercent >= 80 { return .tight }
        return .plenty
    }

    /// One provider's accounts, in the order insula served them.
    struct ProviderGroup: Equatable, Identifiable {
        let provider: String
        let entries: [QuotaEntry]
        var id: String { provider }
    }

    /// The providers to show, in the order insula served them. Two kinds of
    /// account have nothing to say and are left out, as `ck quota` leaves them
    /// out: one whose credential isn't set up (`credential_absent`), and one
    /// whose sign-in works but whose plan has no quota to report
    /// (`no_quota_reported`, such as JetBrains or Cline Pass). A provider left
    /// with no account goes too. A sign-in that needs doing again
    /// (`credential_rejected`, `credential_unusable`) stays, so the person sees
    /// it.
    static func groups(_ entries: [QuotaEntry]) -> [ProviderGroup] {
        var order: [String] = []
        var byProvider: [String: [QuotaEntry]] = [:]
        for entry in entries where shows(entry) {
            if byProvider[entry.provider] == nil { order.append(entry.provider) }
            byProvider[entry.provider, default: []].append(entry)
        }
        return order.map { ProviderGroup(provider: $0, entries: byProvider[$0] ?? []) }
    }

    /// Why an account has no reading. A class that this build doesn't know says only that there is none.
    static func noReading(_ errorClass: String) -> String {
        let reason: String? = switch errorClass {
        case "credential_unusable": String(localized: .Quotas.quotaNoReadingUnusable)
        case "credential_rejected": String(localized: .Quotas.quotaNoReadingRefused)
        case "local_source_unavailable": String(localized: .Quotas.quotaNoReadingProgram)
        case "upstream_failed": String(localized: .Quotas.quotaNoReadingUnreachable)
        case "decode_failed": String(localized: .Quotas.quotaNoReadingUnclear)
        case "internal_error": String(localized: .Quotas.quotaNoReadingFault)
        default: nil
        }
        return [String(localized: .Quotas.quotaReadingNone), reason].compactMap(\.self).joined(separator: " ")
    }

    private static let hiddenErrorClasses: Set<String> = ["credential_absent", "no_quota_reported"]

    static func shows(_ entry: QuotaEntry) -> Bool {
        !hiddenErrorClasses.contains(entry.errorClass ?? "")
    }

    /// "claude-console" reads "Claude Console", "kimi-for-coding" reads
    /// "Kimi For Coding", as `ck quota` names them. Where the maker writes the same letters in its own way, that counts, for the whole name
    /// as in "OpenCode Go" (`opencodego`) and for a word of it as in "OpenAI Platform".
    static func providerName(_ provider: String) -> String {
        makersSpelling[letters(provider)] ?? provider.split(separator: "-")
            .map { makersSpelling[letters(String($0))] ?? $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func letters(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The makers' names by their letters alone. Of several with the same letters, the one with the shortest id counts.
    private static let makersSpelling = Dictionary(
        ProviderNames.byID.sorted { ($0.key.count, $0.key) < ($1.key.count, $1.key) }.map { (letters($0.value), $0.value) }, uniquingKeysWith: { first, _ in first })

    /// The name on an entry's row: its account's, or for a stored key the provider's with the person's own word for the key.
    static func rowName(_ entry: QuotaEntry) -> String {
        if let account = accountName(entry) { return account }
        let label = entry.isWithoutAccount ? entry.label.flatMap { PushPayloadReader.displayText($0, limit: 80) } : nil
        return [providerName(entry.provider), label].compactMap(\.self).joined(separator: " · ")
    }

    /// How many rows a provider has, such as "2 accounts · 1 key". Two keys can belong to one account, so a key never counts as an account, and
    /// neither does a sign-in that nobody could name.
    static func countLine(_ group: ProviderGroup) -> String {
        let nameless = group.entries.filter(\.isWithoutAccount), keys = nameless.count { $0.credentialRef?.hasPrefix("apikey:") == true }
        let accounts = group.entries.count - nameless.count, signIns = nameless.count - keys
        return [accounts > 0 ? String(localized: .Quotas.quotaAccounts(count: accounts)) : nil, signIns > 0 ? String(localized: .Quotas.quotaSignIns(count: signIns)) : nil,
                keys > 0 ? String(localized: .Quotas.quotaKeys(count: keys)) : nil].compactMap(\.self).joined(separator: " · ")
    }

    /// The account's name: its email, else its organisation, else its vault
    /// id, shortened to its first eight characters when it's a UUID, as
    /// `ck quota` shows it. Nil for an account insula names by none of these,
    /// such as one read by an API key; the provider's own name stands for it
    /// then.
    static func accountName(_ entry: QuotaEntry) -> String? {
        for candidate in [entry.email, entry.organisation] {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        }
        guard let account = entry.account?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty
        else { return nil }
        return UUID(uuidString: account) == nil ? account : String(account.prefix(8))
    }

    static func personLines(in group: ProviderGroup) -> [String?] {
        let names = group.entries.map { accountName($0)?.folding(options: .caseInsensitive, locale: nil) }
        let counts = names.compactMap { $0 }.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return zip(group.entries, names).map { entry, name in
            guard let name, counts[name, default: 0] > 1 else { return nil }
            return entry.personId.map { String(localized: .Quotas.quotaPerson(id: $0)) } ?? String(localized: .Quotas.quotaPersonUnknown)
        }
    }

    static func computerLines(in group: ProviderGroup, computerIDs: [String], names: [String: String]) -> [String?] {
        struct Label: Hashable {
            let name: String
            let person: String?
        }
        let labels = zip(group.entries, personLines(in: group)).map { entry, person in
            Label(name: rowName(entry).folding(options: .caseInsensitive, locale: nil),
                  person: person)
        }
        var sources: [Label: Set<String>] = [:]
        for (label, id) in zip(labels, computerIDs) { sources[label, default: []].insert(id) }
        return zip(labels, computerIDs).map { label, id in
            guard (sources[label]?.count ?? 0) > 1, let name = names[id] else { return nil }
            return String(localized: .Quotas.connOnComputer(computer: name))
        }
    }

    /// A limit's name: the provider's own for a named window, else its length.
    static func windowName(_ window: QuotaWindow) -> String {
        if let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        switch window.windowKind {
        case "five_hour": return String(localized: .Quotas.quotaFiveHours)
        case "daily": return String(localized: .Quotas.quotaDay)
        case "weekly": return String(localized: .Quotas.quotaWeek)
        case "monthly": return String(localized: .Quotas.quotaMonth)
        default: break
        }
        guard let minutes = window.windowMinutes, minutes > 0 else { return String(localized: .Quotas.quotaLimit) }
        switch minutes {
        case 1_440: return String(localized: .Quotas.quotaDay)
        case 10_080: return String(localized: .Quotas.quotaWeek)
        default:
            if minutes % 1_440 == 0 { return String(localized: .Quotas.quotaDays(days: minutes / 1_440)) }
            if minutes % 60 == 0 { return String(localized: .Quotas.quotaHours(hours: minutes / 60)) }
            return String(localized: .Quotas.quotaMinutes(minutes: minutes))
        }
    }

    /// What of a limit the ring counts. A length alone would read as a time.
    static func usedName(_ window: QuotaWindow) -> String {
        if let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return String(localized: .Quotas.quotaUsedNamed(name: title)) }
        let minutes = switch window.windowKind {
        case "five_hour": 300
        case "daily": 1_440
        case "weekly": 10_080
        case "monthly": 0
        default: window.windowMinutes ?? -1
        }
        return switch minutes {
        case 0 where window.windowKind == "monthly": String(localized: .Quotas.quotaUsedMonth)
        case ...0: String(localized: .Quotas.quotaUsedUnknown)
        case 1_440: String(localized: .Quotas.quotaUsedDay)
        case 10_080: String(localized: .Quotas.quotaUsedWeek)
        case _ where minutes % 1_440 == 0: String(localized: .Quotas.quotaUsedDays(days: minutes / 1_440))
        case _ where minutes % 60 == 0: String(localized: .Quotas.quotaUsedHours(hours: minutes / 60))
        default: String(localized: .Quotas.quotaUsedMinutes(minutes: minutes))
        }
    }

    /// The worst tone among an account's limits, as `ck quota` colours its
    /// dot. An account with no limit reading, including a credit-only one, is
    /// unknown.
    static func tone(of entry: QuotaEntry) -> Tone {
        entry.windows.map { tone(usedPercent: $0.usedPercent) }.max() ?? .unknown
    }

    /// The name `ck quota` groups a limit under when it sums accounts: its
    /// length ("week", "day", "5h", "3d"), else its slot, and a named
    /// window's own title. Two limits of the same length share a group even
    /// when the page words them differently.
    static func capacityKey(_ window: QuotaWindow) -> String {
        if window.id.hasPrefix("extra:") { return window.title ?? window.id }
        guard let minutes = window.windowMinutes, minutes > 0 else { return window.id }
        if minutes == 10_080 { return "week" }
        if minutes == 1_440 { return "day" }
        if minutes % 1_440 == 0 { return "\(minutes / 1_440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    /// The same limit summed across a provider's accounts: "Week · 2.8 of 5
    /// used". `ck quota` adds them up the same way and prints what is left.
    struct Pooled: Equatable, Identifiable {
        let name: String
        /// The words for what is used of it, below a ring.
        let usedName: String
        /// How many accounts carry this limit.
        let accounts: Int
        /// The accounts' used fractions added up, each capped at one.
        let used: Double
        /// Each account's used fraction for the segmented bar, most used first,
        /// so the bar reads from the used-up accounts on its left to the
        /// freest on its right. The segments name no account, so their order
        /// is free to follow the amounts.
        let segments: [Double]

        var id: String { name }
        var left: Double { max(0, Double(accounts) - used) }
        var leftFraction: Double { accounts == 0 ? 0 : left / Double(accounts) }
        var usedFraction: Double { 1 - leftFraction }

        /// How many accounts' worth is used. A figure short of either end never reads as that end.
        func usedFigure(_ values: SentenceValues = .init()) -> String {
            let all = Double(accounts), rounded = (used * 10).rounded() / 10
            if used > 0, rounded == 0 { return "<" + values.number(0.1, decimals: 0...1) }
            if used < all, rounded >= all { return ">" + values.number(all - 0.1, decimals: 0...1) }
            return values.number(used, decimals: 0...1)
        }
        var tone: Tone {
            if left <= 0 { return .usedUp }
            return leftFraction <= 0.25 ? .tight : .plenty
        }
    }

    /// Each limit two or more of the provider's accounts report, in the
    /// order it first appears, by `ck quota`'s rule: grouped by
    /// `capacityKey`, each account counting its fraction used capped at one
    /// (the larger, when it has two limits in one group), and only the
    /// accounts that report the limit counted. A stale account counts with
    /// its last good reading, as there. Keys without an account are left out, because two of them can share one limit.
    static func pooled(_ group: ProviderGroup) -> [Pooled] {
        var order: [String] = []
        var names: [String: (name: String, used: String)] = [:]
        var fractions: [String: [Double]] = [:]
        for entry in group.entries where !entry.isWithoutAccount {
            var mine: [String: Double] = [:]
            var mineOrder: [String] = []
            for window in entry.windows {
                let key = capacityKey(window)
                let fraction = min(1, max(0, window.usedPercent / 100))
                if let held = mine[key] {
                    mine[key] = max(held, fraction)
                } else {
                    mine[key] = fraction
                    mineOrder.append(key)
                }
                if names[key] == nil {
                    names[key] = (windowName(window), usedName(window))
                    order.append(key)
                }
            }
            for key in mineOrder { fractions[key, default: []].append(mine[key] ?? 0) }
        }
        return order.compactMap { key in
            guard let values = fractions[key], values.count >= 2 else { return nil }
            return Pooled(name: names[key]?.name ?? key, usedName: names[key]?.used ?? key, accounts: values.count, used: values.reduce(0, +),
                          segments: values.sorted(by: >))
        }
    }

    /// The provider's tightest shared limit, for its tile at the top of the
    /// page; when no limit is shared, including a provider with one account,
    /// its most used limit. Nil for a provider with credit only, or with only
    /// pools the provider doesn't measure: those have no percentage to show.
    static func headline(_ group: ProviderGroup) -> Pooled? {
        let shared = pooled(group)
        if let tightest = shared.min(by: { $0.leftFraction < $1.leftFraction }) { return tightest }
        let single = group.entries.flatMap(\.windows).max(by: { $0.usedPercent < $1.usedPercent })
        return single.map {
            let used = min(1, max(0, $0.usedPercent / 100))
            return Pooled(name: windowName($0), usedName: usedName($0), accounts: 1, used: used, segments: [used])
        }
    }

    /// How an unmetered pool is charged, in words: "Quota unknown" when the
    /// plan includes it, else "Pay as you go". A charge the phone doesn't know
    /// yet reads as pay as you go, the cautious side.
    static func charge(_ pool: QuotaUnmeteredPool) -> String {
        pool.isIncluded ? String(localized: .Quotas.quotaUnknown) : String(localized: .Quotas.quotaPayAsYouGo)
    }

    /// An unmetered pool's name: the provider's title, or nil when it sent
    /// none, so the row shows only how the pool is charged.
    static func poolTitle(_ pool: QuotaUnmeteredPool) -> String? {
        guard let title = pool.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    /// What the provider's tile says when it has no limit to show and its
    /// accounts' only readings are pools the provider doesn't measure:
    /// "Pay as you go" when every such pool is charged per request, else
    /// "Quota unknown". Nil when any account reports a limit or a credit
    /// pool, or no account reports an unmetered pool; the tile then shows
    /// those as before.
    static func unmeteredHeadline(_ group: ProviderGroup) -> String? {
        let entries = group.entries
        guard entries.allSatisfy({ $0.windows.isEmpty && $0.pools.isEmpty }) else { return nil }
        let pools = entries.flatMap(\.unmeteredPools)
        guard !pools.isEmpty else { return nil }
        return pools.contains(where: \.isIncluded) ? String(localized: .Quotas.quotaUnknown) : String(localized: .Quotas.quotaPayAsYouGo)
    }

    /// "in 4d 15h", "in 3h 53m", "in 7m", "in under a minute". Nil when the
    /// time has passed: the next reading will show the new window.
    static func countdown(to date: Date, now: Date) -> String? {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        let minutes = Int(seconds / 60)
        if minutes < 1 { return String(localized: .Quotas.aheadUnderMinute) }
        if minutes < 60 { return String(localized: .Quotas.aheadMinutes(minutes: minutes)) }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? String(localized: .Quotas.aheadHours(hours: hours)) : String(localized: .Quotas.aheadHoursMinutes(hours: hours, minutes: minutes % 60)) }
        return hours % 24 == 0 ? String(localized: .Quotas.aheadDays(days: hours / 24)) : String(localized: .Quotas.aheadDaysHours(days: hours / 24, hours: hours % 24))
    }

    /// "5 min ago", "2 h ago", for how old a reading is.
    static func age(of date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return String(localized: .Quotas.ageJustNow) }
        if minutes < 60 { return String(localized: .Quotas.ageMinAgo(minutes: minutes)) }
        let hours = minutes / 60
        if hours < 24 { return String(localized: .Quotas.ageHAgo(hours: hours)) }
        return String(localized: .Quotas.ageDAgo(days: hours / 24))
    }

    /// "$192.19", "55,598.24 credits", "1,200 tokens": two decimals at most, grouped. A unit that this app doesn't know stands as it was served.
    static func amount(_ amount: QuotaAmount, locale: Locale = .current) -> String {
        let value = amount.value
        switch amount.unit.uppercased() {
        case "USD":
            return SentenceValues(locale: locale).dollars(value)
        case "EUR", "GBP", "JPY", "CNY", "CHF", "CAD", "AUD":
            return value.formatted(.currency(code: amount.unit.uppercased()).locale(SentenceValues(locale: locale).numbers))
        default:
            let number = SentenceValues(locale: locale).number(NSDecimalNumber(decimal: value).doubleValue, decimals: 0...2)
            // A fraction takes the form of several: "0.5 credits".
            let count = value == 1 ? 1 : 2
            return switch amount.unit.lowercased() {
            case "credit", "credits": String(localized: .Quotas.quotaAmountCredits(amount: number, count: count))
            case "token", "tokens": String(localized: .Quotas.quotaAmountTokens(amount: number, count: count))
            default: "\(number) \(amount.unit)"
            }
        }
    }

    /// "Plan: pro" reads "Pro".
    static func plan(_ plan: String) -> String {
        plan.prefix(1).uppercased() + plan.dropFirst()
    }

    /// Why a refresh fails, in words: `upstream_failed` reads "the provider
    /// isn't answering". A reason that this build doesn't know is left out.
    static func staleReason(_ reason: String?) -> String? {
        switch reason {
        case nil: nil
        case "upstream_failed": String(localized: .Quotas.quotaWhySilent)
        case "auth_failed", "credential_rejected": String(localized: .Quotas.quotaWhyRefused)
        case "rate_limited": String(localized: .Quotas.quotaWhyLimits)
        case "credential_unusable": String(localized: .Quotas.quotaWhyUnusable)
        case "local_source_unavailable": String(localized: .Quotas.quotaWhyProgram)
        case "decode_failed": String(localized: .Quotas.quotaWhyUnclear)
        case "internal_error": String(localized: .Quotas.quotaWhyFault)
        default: nil
        }
    }

    /// "Mon 25 Oct" for an expiry, with the year when it isn't this year.
    static func date(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: calendar.locale ?? .current,
                                     calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
        if !sameYear { style = style.year() }
        return date.formatted(style)
    }
}
