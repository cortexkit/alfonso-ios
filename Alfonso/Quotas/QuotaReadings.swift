import Foundation

/// One reply of insula's `usage.get`: every quota reading the computer holds,
/// with separate entries for people who share a provider account.
///
/// insula answers from memory and never waits on a provider, so a reading can
/// be older than the read. Every string that names a kind (provider, window
/// kind, stale class, funding) decodes as an open string, so a value insula
/// adds later never fails the reply.
struct QuotaReading: Decodable, Sendable {
    /// The providers whose every account insula has tried at least once.
    var completeProviders: [String]
    var entries: [QuotaEntry]

    init(completeProviders: [String] = [], entries: [QuotaEntry] = []) {
        self.completeProviders = completeProviders
        self.entries = entries
    }

    /// insula answers `{completeProviders, result: [entry]}`. The phone's
    /// client lifts a reply's `result` out of its envelope, which here takes
    /// insula's own `result` and leaves the bare list of entries, so that
    /// shape is read too, with no complete providers.
    ///
    /// An entry that doesn't decode is left out rather than failing the whole
    /// reading, and its error is kept in `skipped`, so one provider's odd row
    /// never hides every other provider.
    init(from decoder: any Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            let (entries, skipped) = try Self.entries(from: &list)
            self.init(entries: entries)
            self.skipped = skipped
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let providers = try container.decodeIfPresent([String].self, forKey: .completeProviders) ?? []
        if var list = try? container.nestedUnkeyedContainer(forKey: .result) {
            let (entries, skipped) = try Self.entries(from: &list)
            self.init(completeProviders: providers, entries: entries)
            self.skipped = skipped
        } else {
            self.init(completeProviders: providers)
        }
    }

    /// Why each left-out entry didn't decode, for the log.
    var skipped: [String] = []

    private static func entries(from list: inout any UnkeyedDecodingContainer) throws -> ([QuotaEntry], [String]) {
        var entries: [QuotaEntry] = []
        var skipped: [String] = []
        while !list.isAtEnd {
            let lossy = try list.decode(Lossy.self)
            switch lossy.result {
            case let .success(entry): entries.append(entry)
            case let .failure(error): skipped.append(String(describing: error))
            }
        }
        return (entries, skipped)
    }

    private struct Lossy: Decodable {
        let result: Result<QuotaEntry, any Error>
        init(from decoder: any Decoder) throws {
            result = Result { try QuotaEntry(from: decoder) }
        }
    }

    private enum CodingKeys: String, CodingKey { case completeProviders, result }
}

/// One provider allowance: its limit windows, its credit pools, and how
/// fresh the reading is.
struct QuotaEntry: Decodable, Equatable, Sendable {
    /// The provider's id, such as `claude` or `kimi-for-coding`.
    let provider: String
    /// The vault account id, a UUID or an email. Absent for a provider read by
    /// an API key.
    let account: String?
    /// The stored key or sign-in that the entry was read with, which is all that tells two keys of one provider apart.
    let credentialRef: String?
    /// The person's own word for the key, such as "server".
    var label: String?
    /// The same on every computer that holds this key. Nothing else says that two computers have the same one, so anything that isn't
    /// 32 hexadecimal digits counts as absent: two computers with the same wrong value must not join two people's keys.
    let sameKey: String?
    /// The vault's person ID, when known. It is not the workspace or sign-in ID.
    var personId: String? { personIDBytes.map { String(decoding: $0, as: UTF8.self) } }
    // Keep byte equality in both the sheet lookup and the page's render token.
    private let personIDBytes: Data?
    let email: String?
    let organisation: String?
    let plan: String?
    /// When the provider was last read successfully. A row whose refresh is
    /// failing keeps its last good reading and this time.
    let fetchedAt: Date?
    let windows: [QuotaWindow]
    /// Pools the provider measures no usage for, such as an enterprise
    /// Antigravity sign-in's Gemini models. They have no percentage, so they
    /// never count toward a provider's summary.
    let unmeteredPools: [QuotaUnmeteredPool]
    let pools: [QuotaPool]
    let savedResets: QuotaSavedResets?
    /// Set while refreshes fail: since when, and why.
    let stale: QuotaStale?
    /// Why there is no reading at all, such as `credential_absent`.
    let errorClass: String?
    /// What to do where nobody can tell whose key an entry is, for example
    /// because two are stored for one provider. The service writes it for
    /// people. Nil for an entry that names its account or sign-in, whose error
    /// text is a technical one.
    var advice: String? = nil
    /// Why the entry has no reading or an old one, as insula has sent it. Nil from an older insula. It only says something: what the
    /// app does goes by ``errorClass`` and ``stale``.
    var causes: Trouble.Causes? = nil
    /// Whether the entry carries a `usage` object, even an empty one: what
    /// `ck quota` calls a connected account. A credit-only provider is
    /// connected with no limits; an account insula can't read is not.
    let connected: Bool

    init(provider: String, account: String? = nil, personId: String? = nil, email: String? = nil, organisation: String? = nil,
         plan: String? = nil, fetchedAt: Date? = nil, windows: [QuotaWindow] = [],
         unmeteredPools: [QuotaUnmeteredPool] = [], pools: [QuotaPool] = [],
         savedResets: QuotaSavedResets? = nil, stale: QuotaStale? = nil, errorClass: String? = nil,
         connected: Bool = true, credentialRef: String? = nil, label: String? = nil, sameKey: String? = nil) {
        self.provider = provider
        self.account = account
        (self.credentialRef, self.label, self.sameKey) = (credentialRef, label, sameKey)
        personIDBytes = personId.map { Data($0.utf8) }
        self.email = email
        self.organisation = organisation
        self.plan = plan
        self.fetchedAt = fetchedAt
        self.windows = windows
        self.unmeteredPools = unmeteredPools
        self.pools = pools
        self.savedResets = savedResets
        self.stale = stale
        self.errorClass = errorClass
        self.connected = connected
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(String.self, forKey: .provider)
        account = try container.decodeIfPresent(String.self, forKey: .account)
        credentialRef = try container.decodeIfPresent(String.self, forKey: .credentialRef)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        sameKey = (try? container.decodeIfPresent(String.self, forKey: .sameKey))
            .flatMap { $0 }.flatMap { $0.wholeMatch(of: /[0-9a-f]{32}/) == nil ? nil : $0 }
        personIDBytes = try container.decodeIfPresent(String.self, forKey: .personId).map { Data($0.utf8) }
        let info = try container.decodeIfPresent(AccountInfo.self, forKey: .accountInfo)
        email = info?.email
        organisation = info?.orgName
        plan = info?.planType
        fetchedAt = try container.decodeIfPresent(String.self, forKey: .fetchedAt).flatMap(QuotaTime.parse)
        let usage = try container.decodeIfPresent(Usage.self, forKey: .usage)
        windows = usage?.windows ?? []
        unmeteredPools = usage?.unmeteredPools ?? []
        connected = usage != nil
        pools = try container.decodeIfPresent([QuotaPool].self, forKey: .spend) ?? []
        savedResets = try container.decodeIfPresent(QuotaSavedResets.self, forKey: .savedResets)
        stale = try container.decodeIfPresent(QuotaStale.self, forKey: .stale)
        errorClass = try container.decodeIfPresent(String.self, forKey: .errorClass)
        if errorClass != nil, account == nil, !container.contains(.credentialRef) {
            advice = try container.decodeIfPresent(String.self, forKey: .error).flatMap { PushPayloadReader.displayText($0, limit: 300) }
        }
        causes = try? container.decodeIfPresent(Trouble.Causes.self, forKey: .causes)
        causes?.message = try? container.decodeIfPresent(String.self, forKey: .error)
    }

    var hasFigures: Bool { !windows.isEmpty || !unmeteredPools.isEmpty || !pools.isEmpty }

    /// A key or sign-in that nobody has matched to an account. Two of them can belong to one, so they're never added up.
    var isWithoutAccount: Bool { account == nil && credentialRef != nil }

    /// Why there's no reading or an old one, in words. `computer` is what this phone calls the computer that has sent the entry.
    func trouble(on computer: String?) -> Trouble? { Trouble(causes, module: Trouble.usageLimits, on: computer) }

    struct Identity: Hashable {
        let provider: Data
        let account: Data?
        let person: Data?
        /// Only for an entry without an account: which stored key it is.
        let key: Data?
    }

    var identity: Identity {
        Identity(provider: Data(provider.utf8), account: account.map { Data($0.utf8) }, person: personIDBytes,
                 key: account == nil ? (sameKey ?? credentialRef).map { Data($0.utf8) } : nil)
    }

    /// Whether another computer's entry with the same identity is about the same account or key.
    var canShareAcrossComputers: Bool {
        account == nil ? sameKey != nil : provider != "codex" || personIDBytes != nil
    }

    private enum CodingKeys: String, CodingKey {
        case provider, account, personId, accountInfo, fetchedAt, usage, spend, savedResets, stale, errorClass, error, credentialRef, label, sameKey, causes
    }

    private struct AccountInfo: Decodable {
        let email: String?
        let orgName: String?
        let planType: String?
    }

    /// `primary`, `secondary` and `tertiary` in that order, then the named
    /// extra windows, as `ck quota` lists them, and the pools with no
    /// measured usage.
    private struct Usage: Decodable {
        let windows: [QuotaWindow]
        let unmeteredPools: [QuotaUnmeteredPool]

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var windows: [QuotaWindow] = []
            for (slot, key) in [("primary", CodingKeys.primary), ("secondary", .secondary), ("tertiary", .tertiary)] {
                if let raw = try container.decodeIfPresent(QuotaWindow.Raw.self, forKey: key),
                   let window = QuotaWindow(id: slot, title: nil, raw: raw) {
                    windows.append(window)
                }
            }
            for extra in try container.decodeIfPresent([Extra].self, forKey: .extraRateWindows) ?? [] {
                if let window = QuotaWindow(id: "extra:\(extra.id)", title: extra.title ?? extra.id, raw: extra.window) {
                    windows.append(window)
                }
            }
            self.windows = windows
            unmeteredPools = try container.decodeIfPresent([QuotaUnmeteredPool].self, forKey: .unmeteredPools) ?? []
        }

        private enum CodingKeys: String, CodingKey { case primary, secondary, tertiary, extraRateWindows, unmeteredPools }

        private struct Extra: Decodable {
            let id: String
            let title: String?
            let window: QuotaWindow.Raw
        }
    }
}

/// One limit: how much of it is used, and when it starts over.
struct QuotaWindow: Equatable, Sendable, Identifiable {
    /// `primary`, `secondary`, `tertiary`, or `extra:<id>` for a named window.
    let id: String
    /// The provider's own name for a named window, such as "7 Day (Fable)".
    let title: String?
    let usedPercent: Double
    let resetsAt: Date?
    let windowMinutes: Int?
    /// `five_hour`, `weekly`, `monthly` and so on; absent on some providers.
    let windowKind: String?

    init(id: String, title: String? = nil, usedPercent: Double, resetsAt: Date? = nil,
         windowMinutes: Int? = nil, windowKind: String? = nil) {
        self.id = id
        self.title = title
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.windowKind = windowKind
    }

    /// Reads `rawUsedPercent` first, else `usedPercent`, as `ck quota` does. A
    /// window with neither is no reading, and is left out.
    fileprivate init?(id: String, title: String?, raw: Raw) {
        guard let used = raw.rawUsedPercent ?? raw.usedPercent else { return nil }
        self.init(id: id, title: title, usedPercent: used,
                  resetsAt: raw.resetsAt.flatMap(QuotaTime.parse),
                  windowMinutes: raw.windowMinutes, windowKind: raw.windowKind)
    }

    fileprivate struct Raw: Decodable {
        let rawUsedPercent: Double?
        let usedPercent: Double?
        let resetsAt: String?
        let windowMinutes: Int?
        let windowKind: String?
    }
}

/// A pool of models the provider bills from but reports no usage for. It is
/// neither empty nor full: the page shows how it is charged, never a
/// percentage.
struct QuotaUnmeteredPool: Decodable, Equatable, Sendable, Identifiable {
    /// insula's stable id, such as `gemini` or `3p`.
    let id: String
    /// The provider's name for the pool, such as "Gemini Models".
    let title: String?
    /// `included` when the plan has an allowance for the pool, or
    /// `pay_as_you_go` when every request costs money. Kept as sent, so a
    /// value insula adds later decodes; the page reads any value other than
    /// `included` as pay as you go, the cautious side.
    let charge: String
    /// `all` or `subset`, as on a limit window.
    let modelScope: String?

    init(id: String, title: String? = nil, charge: String, modelScope: String? = nil) {
        self.id = id
        self.title = title
        self.charge = charge
        self.modelScope = modelScope
    }

    /// Whether the plan includes the pool, rather than charging per request.
    var isIncluded: Bool { charge == "included" }
}

/// A pool of credit: an allowance that comes with a plan, credit bought, or a
/// balance granted.
struct QuotaPool: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let label: String
    /// `subscription`, `purchased`, `granted` or `unknown`.
    let funding: String?
    let remaining: QuotaAmount?
    let total: QuotaAmount?
    let expiresAt: Date?
    let resetsAt: Date?

    init(id: String, label: String, funding: String? = nil, remaining: QuotaAmount? = nil,
         total: QuotaAmount? = nil, expiresAt: Date? = nil, resetsAt: Date? = nil) {
        self.id = id
        self.label = label
        self.funding = funding
        self.remaining = remaining
        self.total = total
        self.expiresAt = expiresAt
        self.resetsAt = resetsAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? id
        funding = try container.decodeIfPresent(String.self, forKey: .funding)
        remaining = try container.decodeIfPresent(QuotaAmount.self, forKey: .remaining)
        total = try container.decodeIfPresent(QuotaAmount.self, forKey: .total)
        expiresAt = try container.decodeIfPresent(String.self, forKey: .expiresAt).flatMap(QuotaTime.parse)
        resetsAt = try container.decodeIfPresent(String.self, forKey: .resetsAt).flatMap(QuotaTime.parse)
    }

    private enum CodingKeys: String, CodingKey { case id, label, funding, remaining, total, expiresAt, resetsAt }
}

/// An amount as insula sends it: an integer count of the unit's smallest
/// part and its decimal exponent, so `{minor: 19219, exponent: 2, unit: USD}`
/// is $192.19. A balance can be negative when an account is overdrawn.
struct QuotaAmount: Decodable, Equatable, Sendable {
    let minor: Int64
    let exponent: Int
    let unit: String

    var value: Decimal {
        Decimal(sign: minor < 0 ? .minus : .plus, exponent: -exponent, significand: Decimal(minor.magnitude))
    }
}

struct QuotaSavedResets: Decodable, Equatable, Sendable {
    let availableCount: Int
    let expiries: [Date]
    let kinds: [Kind]

    init(availableCount: Int, expiries: [Date] = [], kinds: [Kind] = []) {
        self.availableCount = availableCount
        self.expiries = expiries
        self.kinds = kinds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        availableCount = try container.decodeIfPresent(Int.self, forKey: .availableCount) ?? 0
        let credits = try container.decodeIfPresent([Credit].self, forKey: .credits) ?? []
        expiries = credits.compactMap { $0.expiresAt.flatMap(QuotaTime.parse) }.sorted()
        kinds = try container.decodeIfPresent([Kind].self, forKey: .kinds) ?? []
    }

    var availableKinds: [Kind] {
        kinds.filter { $0.availableCount > 0 }.sorted {
            let left = Kind.order.firstIndex(of: $0.kind) ?? Kind.order.count
            let right = Kind.order.firstIndex(of: $1.kind) ?? Kind.order.count
            return left == right ? $0.kind < $1.kind : left < right
        }
    }

    struct Kind: Decodable, Equatable, Sendable, Identifiable {
        static let order = ["session", "weekly", "full", "model_weekly"]
        let kind: String
        let availableCount: Int
        let soonestExpiresAt: Date?
        var id: String { kind }
        var isKnown: Bool { Self.order.contains(kind) }
        var name: String {
            switch kind {
            case "session": String(localized: .Quotas.quotaResetSession)
            case "weekly": String(localized: .Quotas.quotaResetWeekly)
            case "full": String(localized: .Quotas.quotaResetFull)
            case "model_weekly": String(localized: .Quotas.quotaResetModel)
            default: String(localized: .Quotas.quotaResetOther)
            }
        }
        var explanation: String? {
            kind == "model_weekly" ? String(localized: .Quotas.quotaResetModelNote) : nil
        }

        init(kind: String, availableCount: Int, soonestExpiresAt: Date? = nil) {
            self.kind = kind
            self.availableCount = availableCount
            self.soonestExpiresAt = soonestExpiresAt
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(String.self, forKey: .kind)
            availableCount = try container.decode(Int.self, forKey: .availableCount)
            soonestExpiresAt = try container.decodeIfPresent(String.self, forKey: .soonestExpiresAt).flatMap(QuotaTime.parse)
        }
        private enum CodingKeys: String, CodingKey { case kind, availableCount, soonestExpiresAt }
    }

    private enum CodingKeys: String, CodingKey { case availableCount, credits, kinds }
    private struct Credit: Decodable { let expiresAt: String? }
}

struct QuotaStale: Decodable, Equatable, Sendable {
    let since: Date?
    /// Why refreshes fail, such as `upstream_failed`.
    let reason: String?

    init(since: Date?, reason: String?) {
        self.since = since
        self.reason = reason
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        since = try container.decodeIfPresent(String.self, forKey: .since).flatMap(QuotaTime.parse)
        reason = try container.decodeIfPresent(String.self, forKey: .class)
    }

    private enum CodingKeys: String, CodingKey { case since, `class` }
}

/// insula's times are RFC 3339 strings with up to nine fractional digits and
/// either `Z` or an offset. Foundation's parser takes at most three fractional
/// digits, so the rest are dropped before parsing; a millisecond is far finer
/// than anything the page shows.
enum QuotaTime {
    static func parse(_ text: String) -> Date? {
        var trimmed = text
        if let dot = text.firstIndex(of: ".") {
            let fraction = text[text.index(after: dot)...]
            let digits = fraction.prefix { $0.isNumber }
            let rest = fraction.dropFirst(digits.count)
            trimmed = String(text[..<dot]) + "." + String(digits.prefix(3)) + String(rest)
        }
        if let date = try? Date(trimmed, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(trimmed, strategy: Date.ISO8601FormatStyle())
    }
}

extension Trouble {
    /// The id of the part of CortexKit that reads quotas and uses saved resets.
    static let usageLimits = "insula"
}

extension ManagementClient {
    /// Reads every quota the computer holds. insula takes no parameters.
    func quotaReading() async throws -> QuotaReading {
        let data = try await call(method: FedOperation.usageGet.rawValue, params: [:])
        return try JSONDecoder().decode(QuotaReading.self, from: data)
    }
}
