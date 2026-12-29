import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How the phone reads insula's `usage.get` reply.
struct QuotaReadingDecodeTests {
    /// Rows shaped as insula serves them: a Claude account with a used-up week
    /// and a named window, a credit-only console account, a Codex account with
    /// saved resets and prepaid credit, an overdrawn balance, and a provider
    /// whose credential isn't set up.
    static let reply = """
    {"completeProviders": ["claude", "codex"], "result": [
      {"provider": "claude", "account": "ec72a6ee-4223-47a6-8148-6d87bff71ebe",
       "accountInfo": {"email": "one@example.com", "orgName": "one@example.com's Organization"},
       "fetchedAt": "2026-10-23T12:17:53.045122000+00:00", "source": "vault",
       "usage": {"primary": {"usedPercent": 0.0, "windowKind": "five_hour", "windowMinutes": 300},
                 "secondary": {"usedPercent": 100.0, "rawUsedPercent": 104.5, "resetsAt": "2026-10-28T13:59:59.890073+00:00",
                               "windowKind": "weekly", "windowMinutes": 10080},
                 "extraRateWindows": [{"id": "Fable", "title": "7 Day (Fable)",
                     "window": {"usedPercent": 0.0, "resetsAt": "2026-10-28T13:59:59Z", "windowMinutes": 10080}}]},
       "stale": {"since": "2026-10-23T12:00:00Z", "class": "upstream_failed"}},
      {"provider": "claude-console", "account": "fc0d790d-44c3-4cba-8a88-9efc0eeef3b5",
       "accountInfo": {"orgName": "Team"}, "fetchedAt": "2026-10-23T12:19:22.769285000+00:00",
       "spend": [{"id": "a", "label": "API credit", "funding": "subscription", "basis": "reported",
                  "expiresAt": "2026-10-25T00:00:00Z",
                  "remaining": {"minor": 19219, "exponent": 2, "unit": "USD"},
                  "total": {"minor": 20000, "exponent": 2, "unit": "USD"}}],
       "usage": {}},
      {"provider": "codex", "accountInfo": {"email": "two@example.com", "planType": "pro"},
       "savedResets": {"availableCount": 1, "credits": [{"expiresAt": "2026-11-06T23:36:33.124035000+00:00"}]},
       "spend": [{"id": "credits", "label": "Prepaid credits", "funding": "unknown",
                  "remaining": {"minor": 55598241861500, "exponent": 9, "unit": "credit"}}],
       "usage": {"primary": {"usedPercent": 32.0, "resetsAt": "2026-10-29T17:10:32Z", "windowMinutes": 10080},
                 "secondary": {"resetsAt": "2026-10-29T17:10:32Z"}}},
      {"provider": "deepseek", "spend": [{"id": "topped_up_balance", "label": "Purchased credit", "funding": "purchased",
                  "remaining": {"minor": -2, "exponent": 2, "unit": "USD"}}], "usage": {}},
      {"provider": "codebuff", "errorClass": "credential_absent", "error": "no session"},
      {"provider": "broken", "usage": "not an object"}
    ]}
    """

    @Test func theReplyDecodesAsServed() throws {
        let reading = try JSONDecoder().decode(QuotaReading.self, from: Data(Self.reply.utf8))
        #expect(reading.completeProviders == ["claude", "codex"])
        #expect(reading.entries.map(\.provider) == ["claude", "claude-console", "codex", "deepseek", "codebuff"])
        #expect(reading.skipped.count == 1, "the malformed row wasn't left out on its own")

        let claude = reading.entries[0]
        #expect(claude.windows.map(\.id) == ["primary", "secondary", "extra:Fable"])
        #expect(claude.windows[1].usedPercent == 104.5, "rawUsedPercent wasn't preferred")
        #expect(claude.windows[2].title == "7 Day (Fable)")
        #expect(claude.stale?.reason == "upstream_failed")
        #expect(claude.fetchedAt != nil, "a nine-digit fraction didn't parse")

        let console = reading.entries[1]
        #expect(console.connected && console.windows.isEmpty)
        #expect(console.pools.first?.remaining?.value == Decimal(string: "192.19"))

        let codex = reading.entries[2]
        #expect(codex.windows.map(\.id) == ["primary"], "a window with no reading was kept")
        #expect(codex.savedResets?.availableCount == 1 && codex.savedResets?.expiries.count == 1)
        #expect(codex.pools.first?.remaining?.value == Decimal(string: "55598.2418615"))

        #expect(reading.entries[3].pools.first?.remaining?.value == Decimal(string: "-0.02"),
                "the overdrawn balance lost its sign")
        #expect(!reading.entries[4].connected, "an account with no usage counted as connected")
    }

    /// The phone's client lifts a reply's `result` out of its envelope, which
    /// leaves insula's own list of entries; that shape reads too.
    @Test func theBareListOfEntriesDecodes() throws {
        let list = #"[{"provider": "grok", "usage": {"primary": {"usedPercent": 5, "windowMinutes": 10080}}}]"#
        let reading = try JSONDecoder().decode(QuotaReading.self, from: Data(list.utf8))
        #expect(reading.entries.map(\.provider) == ["grok"])
        #expect(reading.completeProviders.isEmpty)
    }

    @Test func timesParseWithAnyFractionAndOffset() {
        #expect(QuotaTime.parse("2026-10-25T00:00:00Z") != nil)
        #expect(QuotaTime.parse("2026-10-28T13:59:59.890223+00:00") != nil)
        let nanos = QuotaTime.parse("2026-10-23T12:19:22.769285000+00:00")
        let millis = QuotaTime.parse("2026-10-23T12:19:22.769Z")
        #expect(nanos == millis)
        #expect(QuotaTime.parse("5d1h") == nil)
    }

    /// insula's reads take no parameters, and go to insula as built.
    @Test func theReadGoesToInsulaWithNoIdentityFields() throws {
        #expect(FedManagementClient.moduleOverrides[FedOperation.usageGet.rawValue] == "insula")
        #expect(FedManagementClient.moduleOverrides[FedOperation.usageWatch.rawValue] == "insula")
        let params = try FedManagementClient.wireParams(
            [:], harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/tmp/x",
            method: FedOperation.usageGet.rawValue)
        let object = try #require(try JSONSerialization.jsonObject(with: params.jsonData()) as? [String: Any])
        #expect(object.isEmpty)
    }
}

/// The page's grouping and wording, matching `ck quota` where it sums or
/// colours.
struct QuotasPresentationTests {
    private static func entry(_ provider: String = "claude", email: String? = nil, account: String? = nil,
                              windows: [QuotaWindow] = [], connected: Bool = true,
                              errorClass: String? = nil) -> QuotaEntry {
        QuotaEntry(provider: provider, account: account, email: email, windows: windows,
                   errorClass: errorClass, connected: connected)
    }

    private static func window(_ id: String, _ used: Double, minutes: Int? = nil, title: String? = nil,
                               kind: String? = nil) -> QuotaWindow {
        QuotaWindow(id: id, title: title, usedPercent: used, windowMinutes: minutes, windowKind: kind)
    }

    @Test func unconfiguredAccountsAreLeftOutAndOrderIsKept() {
        let groups = QuotasPresentation.groups([
            Self.entry("codex"), Self.entry("claude"), Self.entry("codebuff", errorClass: "credential_absent"),
            Self.entry("codex"),
        ])
        #expect(groups.map(\.provider) == ["codex", "claude"])
        #expect(groups[0].entries.count == 2)
    }

    /// A sign-in that works but holds no plan with quota has no row; a sign-in
    /// that needs doing again keeps its row, so the person sees it.
    @Test func accountsWithNoPlanAreLeftOutButRefusedSignInsStay() {
        let groups = QuotasPresentation.groups([
            Self.entry("jetbrains", errorClass: "no_quota_reported"),
            Self.entry("cline", errorClass: "no_quota_reported"),
            Self.entry("openai-platform", errorClass: "credential_rejected"),
            Self.entry("claude", errorClass: "credential_unusable"),
            Self.entry("claude"),
        ])
        #expect(groups.map(\.provider) == ["openai-platform", "claude"])
        #expect(groups[1].entries.count == 2)
    }

    /// Whoever only reads "credential unusable" signs in once more, and has a third key.
    @Test func anEntryThatNobodyCanPlaceSaysWhatToDo() throws {
        func advice(_ more: [String: Any]) throws -> String? {
            let fields = ["provider": "deepseek", "errorClass": "credential_unusable",
                          "error": "Two keys are stored for this provider. Keep one."].merging(more) { $1 }
            return try JSONDecoder().decode(QuotaEntry.self, from: JSONSerialization.data(withJSONObject: fields)).advice
        }
        #expect(try advice([:]) == "Two keys are stored for this provider. Keep one.")
        #expect(QuotasPresentation.noReading("credential_rejected") == "No reading. The provider refused the sign-in or key.")
        #expect(QuotasPresentation.noReading("a_newer_class") == "No reading.")
        #expect(QuotasPresentation.staleReason("a_newer_class") == nil)
        #expect(try advice(["account": "a@example.com"]) == nil && advice(["credentialRef": "apikey:deepseek"]) == nil)
    }

    @Test func namesReadAsCkQuotaNamesThem() {
        #expect(QuotasPresentation.providerName("kimi-for-coding") == "Kimi For Coding")
        #expect(QuotasPresentation.providerName("claude-console") == "Claude Console")
        #expect(QuotasPresentation.providerName("openai-platform") == "OpenAI Platform")
        #expect(QuotasPresentation.providerName("opencodego") == "OpenCode Go")
        #expect(["codex", "claude", "cursor", "deepseek", "ollama", "antigravity"].map(QuotasPresentation.providerName)
            == ["Codex", "Claude", "Cursor", "DeepSeek", "Ollama", "Antigravity"])
        #expect(QuotasPresentation.accountName(Self.entry(email: "a@b.c", account: "x")) == "a@b.c")
        #expect(QuotasPresentation.accountName(Self.entry(account: "819c167d-1ebc-4f00-9a00-7197a98a207e")) == "819c167d")
        #expect(QuotasPresentation.accountName(Self.entry(account: "user_01M0")) == "user_01M0")
        #expect(QuotasPresentation.accountName(Self.entry()) == nil)
    }

    @Test func windowsAreNamedByTitleKindOrLength() {
        #expect(QuotasPresentation.windowName(Self.window("extra:F", 0, title: "7 Day (Fable)")) == "7 Day (Fable)")
        #expect(QuotasPresentation.windowName(Self.window("primary", 0, minutes: 300, kind: "five_hour")) == "5 hours")
        #expect(QuotasPresentation.windowName(Self.window("primary", 0, minutes: 10_080)) == "Week")
        #expect(QuotasPresentation.windowName(Self.window("primary", 0, minutes: 43_200)) == "30 days")
        #expect(QuotasPresentation.windowName(Self.window("primary", 0)) == "Limit")
        // "5 hours used" would read as a time.
        let limits = [Self.window("primary", 0, minutes: 300, kind: "five_hour"), Self.window("primary", 0, minutes: 10_080), Self.window("primary", 0, minutes: 1_440),
                    Self.window("primary", 0, kind: "monthly"), Self.window("primary", 0, minutes: 4_320), Self.window("primary", 0, minutes: 90),
                    Self.window("extra:F", 0, title: "7 Day (Fable)"), Self.window("primary", 0)]
        #expect(limits.map(QuotasPresentation.usedName) == ["5-hour limit used", "Weekly limit used", "Daily limit used", "Monthly limit used", "3-day limit used",
                                                         "90-minute limit used", "“7 Day (Fable)” used", "Limit used"])
    }

    /// Nothing used, or everything, is said only when it's so.
    @Test(arguments: [(0.0, "0"), (0.004, "<0.1"), (0.8, "0.8"), (2.95, ">2.9"), (2.996, ">2.9"), (3, "3")])
    func aFigureShortOfAnEndDoesNotReadAsThatEnd(used: Double, says: String) {
        #expect(QuotasPresentation.Pooled(name: "Week", usedName: "Weekly limit used", accounts: 3, used: used, segments: []).usedFigure() == says)
    }

    /// `ck quota` sums each limit over the accounts that report it, capping
    /// an account above 100% at one, taking the larger of two limits of the
    /// same length on one account, and shows a limit only from two accounts.
    @Test func sharedLimitsSumAsCkQuotaDoes() throws {
        let group = QuotasPresentation.ProviderGroup(provider: "claude", entries: [
            Self.entry(windows: [Self.window("primary", 10, minutes: 300), Self.window("secondary", 120, minutes: 10_080),
                                 Self.window("extra:Fable", 50, minutes: 10_080, title: "7 Day (Fable)")]),
            Self.entry(windows: [Self.window("primary", 30, minutes: 300), Self.window("secondary", 40, minutes: 10_080),
                                 Self.window("tertiary", 60, minutes: 10_080)]),
            Self.entry(windows: [Self.window("primary", 20, minutes: 300)]),
            Self.entry(connected: false),
        ])
        let pooled = QuotasPresentation.pooled(group)
        #expect(pooled.map(\.name) == ["5 hours", "Week"], "a limit one account reports was shown")
        let hours = try #require(pooled.first)
        #expect(hours.accounts == 3, "an account without the limit counted")
        #expect(abs(hours.used - 0.6) < 1e-9)
        #expect(hours.segments == [0.3, 0.2, 0.1], "the bar's segments aren't most used first")
        let week = pooled[1]
        #expect(week.accounts == 2)
        #expect(abs(week.used - 1.6) < 1e-9, "an account above 100% or two week limits counted wrongly")
        #expect(abs(week.left - 0.4) < 1e-9)
    }

    @Test func tonesFollowCkQuotasThresholds() {
        #expect(QuotasPresentation.tone(usedPercent: 79.9) == .plenty)
        #expect(QuotasPresentation.tone(usedPercent: 80) == .tight)
        #expect(QuotasPresentation.tone(usedPercent: 100) == .usedUp)
        #expect(QuotasPresentation.tone(of: Self.entry(windows: [Self.window("p", 10), Self.window("s", 95)])) == .tight)
        #expect(QuotasPresentation.tone(of: Self.entry()) == .unknown, "an account with no limit reading wasn't grey")
    }

    @Test func countdownsAgesAndAmountsRead() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(QuotasPresentation.countdown(to: now.addingTimeInterval(-5), now: now) == nil)
        #expect(QuotasPresentation.countdown(to: now.addingTimeInterval(30), now: now) == "in under a minute")
        #expect(QuotasPresentation.countdown(to: now.addingTimeInterval(7 * 60), now: now) == "in 7m")
        #expect(QuotasPresentation.countdown(to: now.addingTimeInterval((3 * 60 + 53) * 60), now: now) == "in 3h 53m")
        #expect(QuotasPresentation.countdown(to: now.addingTimeInterval((4 * 24 + 15) * 3_600), now: now) == "in 4d 15h")
        #expect(QuotasPresentation.age(of: now.addingTimeInterval(-300), now: now) == "5 min ago")

        let english = Locale(identifier: "en_US")
        #expect(QuotasPresentation.amount(QuotaAmount(minor: 19219, exponent: 2, unit: "USD"), locale: english) == "$192.19")
        #expect(QuotasPresentation.amount(QuotaAmount(minor: -2, exponent: 2, unit: "USD"), locale: english) == "-$0.02")
        #expect(QuotasPresentation.amount(QuotaAmount(minor: 55598241861500, exponent: 9, unit: "credit"),
                                          locale: english) == "55,598.24 credits")
    }
}

struct QuotaAccountsTests {
    private let time = Date(timeIntervalSince1970: 1_000_000)

    private func entry(_ provider: String = "claude", account: String? = "workspace", person: String? = "seat",
                       at: Date? = nil, used: Double = 10, error: String? = nil, stale: Bool = false) -> QuotaEntry {
        .init(provider: provider, account: account, personId: person, email: "same@example.com", organisation: "Same",
              fetchedAt: at, windows: [.init(id: "primary", usedPercent: used)],
              stale: stale ? QuotaStale(since: at, reason: "upstream_failed") : nil, errorClass: error)
    }

    private func join(_ entries: [[QuotaEntry]]) -> [QuotaAccounts.Provider] {
        QuotaAccounts.join(entries.enumerated().map { .init(id: String($0.offset), entries: $0.element) })
    }

    @Test(arguments: ["provider", "account", "person"])
    func canonicallyEquivalentIdentityFieldsAreDifferentAccounts(field: String) {
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        #expect(composed == decomposed)
        func row(_ value: String) -> QuotaEntry {
            entry(field == "provider" ? value : "claude", account: field == "account" ? value : "workspace",
                  person: field == "person" ? value : "seat")
        }
        let providers = join([[row(composed)], [row(decomposed)]])
        #expect(providers.count == (field == "provider" ? 2 : 1))
        #expect(providers.flatMap(\.accounts).map(\.computerIDs) == [["0"], ["1"]])
    }

    @Test func missingAccountAndCodexWithoutAPersonStayLocal() {
        let key = entry(account: nil)
        let codex = entry("codex", person: nil)
        let claude = entry(person: nil)
        let accounts = join([[key, codex, claude], [key, codex, claude]]).flatMap(\.accounts)
        #expect(accounts.filter { $0.entry.account == nil }.map(\.computerIDs) == [["0"], ["1"]])
        #expect(accounts.filter { $0.entry.provider == "codex" }.map(\.computerIDs) == [["0"], ["1"]])
        #expect(accounts.filter { $0.entry.account != nil && $0.entry.provider == "claude" }.map(\.computerIDs) == [["0", "1"]])
    }

    private func recorded(_ name: String) throws -> [QuotaEntry] {
        let body = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("quota-wire-v6/usage-get-\(name).json"))
        return try JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.served(body)).entries
    }

    @Test func eachStoredKeyHasItsOwnRowAndNothingIsAddedUp() throws {
        let provider = try #require(join([recorded("two-keys")]).first), group = provider.group
        #expect(group.entries.map(QuotasPresentation.rowName) == ["DeepSeek", "DeepSeek · server"])
        #expect(QuotasPresentation.countLine(group) == "2 keys")
        let mixed = QuotasPresentation.ProviderGroup(provider: "deepseek", entries: group.entries + [entry("deepseek", account: "a"), entry("deepseek", account: "b")])
        #expect(QuotasPresentation.countLine(mixed) == "2 accounts · 2 keys")
        #expect(QuotasPresentation.pooled(group).isEmpty)
        // The tile shows the fuller one alone.
        #expect(QuotasPresentation.headline(group)?.accounts == 1 && QuotasPresentation.headline(group)?.used == 0.7)

        let failing = try #require(join([recorded("one-failing")]).first).group
        #expect(failing.entries.map(\.errorClass) == [nil, "credential_rejected"])
        #expect(failing.entries.allSatisfy { $0.advice == nil })
    }

    @Test func twoComputersHaveOneKeyOnlyWhereBothSaySo() throws {
        let one = try recorded("two-keys"), other = try recorded("other-computer")
        let accounts = join([one, other]).flatMap(\.accounts)
        #expect(accounts.map(\.computerIDs) == [["0", "1"], ["0"]])
        // The name stays that of the first computer, whichever has read it last.
        #expect(accounts.map { QuotasPresentation.rowName($0.entry) } == ["DeepSeek", "DeepSeek · server"])
        #expect(join([other, one]).flatMap(\.accounts).map { QuotasPresentation.rowName($0.entry) } == ["DeepSeek · desktop-copy", "DeepSeek · server"])

        let sameLabel = one.map { entry in
            QuotaEntry(provider: entry.provider, credentialRef: entry.credentialRef, label: entry.label)
        }
        #expect(join([sameLabel, sameLabel]).flatMap(\.accounts).map(\.computerIDs) == [["0"], ["0"], ["1"], ["1"]])
        // A value of another form says nothing, even if both computers have it.
        let odd = try ["same", String(repeating: "A", count: 32)].map { value in
            try JSONDecoder().decode(QuotaEntry.self, from: Data(#"{"provider":"deepseek","credentialRef":"apikey:deepseek","sameKey":"\#(value)"}"#.utf8))
        }
        #expect(odd.allSatisfy { $0.sameKey == nil })
        // Stored twice on one computer.
        #expect(join([[one[0], one[0]]]).flatMap(\.accounts).count == 2)
    }

    @Test func aSignInWithoutANameStaysAnEntryOfItsOwn() throws {
        let group = try #require(join([recorded("unnamed-sign-in")]).first).group
        #expect(group.entries.map(QuotasPresentation.rowName) == ["Claude"])
    }

    @Test func newerWholeReadingWinsDespiteDifferentNamesOrOrganisations() throws {
        let first = entry("codex", at: time)
        let newest = QuotaEntry(provider: "codex", account: "workspace", personId: "seat", email: "new@example.com",
            organisation: "New", fetchedAt: time.addingTimeInterval(1), windows: [.init(id: "weekly", usedPercent: 70)],
            savedResets: .init(availableCount: 2))
        let accounts = join([[first], [newest]]).flatMap(\.accounts)
        let account = try #require(accounts.first)
        #expect(accounts.count == 1)
        #expect(account.computerIDs == ["0", "1"])
        #expect(account.readingComputerID == "1" && account.entry == newest)
    }

    @Test(arguments: [false, true], [900.0, 901.0])
    func unhealthyNewestYieldsOnlyToHealthWithinFifteenMinutes(stale: Bool, age: Double) throws {
        let first = entry(at: time.addingTimeInterval(-age - 1), used: 15)
        let healthy = entry(at: time.addingTimeInterval(-age), used: 42)
        let newest = entry(at: time, used: 90, error: stale ? nil : "credential_rejected", stale: stale)
        let account = try #require(join([[first], [healthy], [newest]]).first?.accounts.first)
        #expect(account.entry == (age == 900 ? healthy : newest))
        #expect(account.readingComputerID == (age == 900 ? "1" : "2"))
    }

    @Test func absentTimestampsComeLastAndTiesKeepPairingOrder() throws {
        let undated = entry(used: 10)
        let dated = entry(at: time, used: 20)
        let tied = entry(at: time, used: 30)
        let winner = try #require(join([[undated], [dated], [tied]]).first?.accounts.first)
        #expect(winner.readingComputerID == "1")
        #expect(winner.entry == dated)
        #expect(join([[undated], [entry(used: 99)]]).first?.accounts.first?.entry == undated)
        let unhealthy = entry(at: time, error: "credential_rejected")
        #expect(join([[undated], [unhealthy]]).first?.accounts.first?.entry == unhealthy)
    }

    @Test(arguments: ["credential_absent", "no_quota_reported"])
    func hiddenEntriesNeitherClaimAPlaceNorHideAReading(error: String) {
        let visible = entry(at: time)
        let hidden = entry(at: time.addingTimeInterval(3600), error: error)
        let providers = join([[hidden, entry("codex")], [visible]])
        #expect(providers.map(\.name) == ["codex", "claude"])
        #expect(providers.last?.accounts.first?.computerIDs == ["1"])
        #expect(providers.last?.accounts.first?.entry == visible)
    }

    @Test func laterReportsDoNotMoveProvidersOrAccounts() {
        let first = [entry("claude", account: "one", at: time), entry("codex"), entry("claude", account: "two")]
        let last = [entry("kimi"), entry("claude", account: "two", at: time),
                    entry("claude", account: "one", at: time.addingTimeInterval(500))]
        let providers = join([first, last])
        #expect(providers.map(\.name) == ["claude", "codex", "kimi"])
        #expect(providers.first?.accounts.map(\.entry.account) == ["one", "two"])
        #expect(providers.first?.accounts.map(\.readingComputerID) == ["1", "1"])
    }
}

/// Every limit row has one shape, its name and figures on one line and its
/// bar under them, so a row named "7 Day (Fable)", or one with a name long
/// enough to be cut, is as tall as a row named "Week".
@MainActor
@Suite(.serialized)
struct QuotaRowLayoutTests {
    @Test func eachOpenSheetFollowsItsOwnSeatAfterRefreshReordersSeats() async throws {
        let initialSeats = try QuotaPersonSamples.rows(QuotaPersonSamples.twoSeats())
        let unknown = try QuotaPersonSamples.rows(QuotaPersonSamples.personUnknown())
        let original = try QuotaPersonSamples.reply(initialSeats + unknown)
        let refreshedAmounts = [41, 91, 61]
        let refreshed = zip(initialSeats + unknown, refreshedAmounts).map { row, amount in
            row.merging(["usage": ["primary": ["usedPercent": amount, "windowMinutes": 300]]]) { _, new in new }
        }
        let reordered = try QuotaPersonSamples.reply([refreshed[1], refreshed[2], refreshed[0]])
        let computer = QuotaComputer()
        let model = QuotasModel(computers: [.init(id: "a", name: "Desk", client: computer)])
        let page = QuotasPage(model: model, sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)

        for (index, amount) in refreshedAmounts.enumerated() {
            await computer.setUsageReply(original)
            await model.refresh()
            let rows = page.render(width: 340, category: .large).flatMap { quotaSubviews(in: $0.make()) }
                .compactMap { $0 as? UIButton }
                .filter { row in
                    ["first@example.com,", "second@example.com,"].contains { row.accessibilityLabel?.hasPrefix($0) == true }
                }
            try #require(rows.count == 3)
            rows[index].sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually {
                guard let sheet = page.presentedViewController as? QuotaAccountSheet else { return false }
                return sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
            })
            let sheet = try #require(page.presentedViewController as? QuotaAccountSheet)

            await computer.setUsageReply(reordered)
            await model.refresh()
            let labels = sheet.render(width: 340, category: .large).flatMap { quotaSubviews(in: $0.make()) }
                .compactMap(\.accessibilityLabel)
            #expect(labels.contains { $0.hasPrefix("5 hours, \(amount)%") }, "Wrong limit for row \(index): \(labels)")
            await withCheckedContinuation { continuation in page.dismiss(animated: false) { continuation.resume() } }
        }
    }

    @Test func budgetsOpensFromTheLastRowAfterAllQuotaReadings() async throws {
        let second = QuotaComputer()
        let model = QuotasModel(computers: [.init(id: "a", name: "Desk", client: QuotaComputer()),
                                            .init(id: "b", name: "Studio", client: second)])
        let page = QuotasPage(model: model, sceneState: .foregroundInactive)
        var opens = 0
        page.openBudgets = { opens += 1 }
        func checkFooter(providerCount: Int) throws {
            let boxes = page.render(width: 340, category: .large)
            #expect(boxes.compactMap(\.group).count == providerCount)
            let rows = boxes.map { $0.make() }
            let links = rows.compactMap { $0 as? UIButton }.filter {
                $0.accessibilityLabel == "For paid usage, see the Budgets page."
            }
            try #require(links.count == 1)
            #expect(rows.last === links[0])
            links[0].sendActions(for: .touchUpInside)
        }
        try checkFooter(providerCount: 0)
        await model.refresh()
        try #require(model.readings.count == 2)
        try checkFooter(providerCount: 1)
        await second.setFailing(true)
        await model.refresh()
        try #require(!model.unanswered.isEmpty)
        try checkFooter(providerCount: 1)
        #expect(opens == 3)
    }

    @Test func twoComputersShowOneAccountAndTheOpenSheetFollowsTheWinningReading() async throws {
        func usage(at time: String, used: Int) -> Data {
            Data(#"[{"provider":"codex","account":"one","personId":"seat","fetchedAt":"\#(time)","usage":{"primary":{"usedPercent":\#(used),"windowMinutes":300}}}]"#.utf8)
        }
        let a = QuotaComputer()
        let b = QuotaComputer()
        await a.setUsageReply(usage(at: "2026-07-14T12:05:00Z", used: 10))
        await b.setUsageReply(usage(at: "2026-07-14T12:00:00Z", used: 20))
        let desk = QuotasModel.Computer(id: "a", name: "Desk", client: a)
        let studio = QuotasModel.Computer(id: "b", name: "Studio", client: b)
        let single = QuotasModel(computers: [desk])
        await single.refresh()
        let model = QuotasModel(computers: [desk, studio])
        await model.refresh()
        let clock = MenuPageClock(now: { Date(timeIntervalSince1970: 2_000_000_000) })
        let page = QuotasPage(model: model, sceneState: .foregroundInactive, clock: clock)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var singleLayout: [UIKitComparison.Element] = []
        try await AppearanceProbe.withWindow(in: scene, make: {
            QuotasPage(model: single, sceneState: .foregroundInactive, clock: clock)
        }) { window, _ in
            singleLayout = try UIKitComparison.capture(window).accessibility
        }
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        defer { window.isHidden = true; previous?.makeKey() }

        try await AppearanceProbe().show(page, in: window)
        let joinedLayout = try UIKitComparison.capture(window).accessibility
        #expect(joinedLayout == singleLayout, "A second report of the account added or moved visible elements")
        let rows = quotaSubviews(in: page.view).compactMap { $0 as? UIButton }.filter {
            $0.accessibilityHint == "Shows everything known about this account"
        }
        try #require(rows.count == 1)
        #expect(joinedLayout.contains { $0.label?.hasPrefix("Codex,") == true })
        #expect(!joinedLayout.contains { ["DESK", "STUDIO"].contains($0.label ?? "") })
        rows[0].sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            guard let sheet = page.presentedViewController as? QuotaAccountSheet else { return false }
            return sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
        })
        let sheet = try #require(page.presentedViewController as? QuotaAccountSheet)
        func shows(_ amount: Int, names: String, title: String) -> Bool {
            let labels = quotaSubviews(in: sheet.view).compactMap(\.accessibilityLabel)
            return labels.contains(title) && labels.contains(names) && labels.contains { $0.hasPrefix("5 hours, \(amount)%") }
        }
        #expect(shows(10, names: "Desk, Studio", title: "Computers"))
        await a.setUsageReply(Data("[]".utf8))
        await b.setUsageReply(usage(at: "2026-07-14T12:10:00Z", used: 80))
        await model.refresh()
        try #require(await WatchTestSupport.eventually { shows(80, names: "Studio", title: "Computer") })
        await b.setUsageReply(Data("[]".utf8))
        await model.refresh()
        #expect(shows(80, names: "Studio", title: "Computer"))
        await withCheckedContinuation { continuation in page.dismiss(animated: false) { continuation.resume() } }
    }

    @Test func everyLimitRowHasOneHeightWhateverItsName() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let resets = now.addingTimeInterval(4 * 86_400)
        let windows = [
            QuotaWindow(id: "secondary", usedPercent: 50, resetsAt: resets, windowMinutes: 10_080),
            QuotaWindow(id: "extra:Fable", title: "7 Day (Fable)", usedPercent: 0, resetsAt: resets, windowMinutes: 10_080),
            QuotaWindow(id: "extra:x", title: "Claude and GPT models weekly", usedPercent: 100, resetsAt: resets,
                        windowMinutes: 10_080),
        ]
        let heights = windows.map { window in
            QuotaWindowRow.row(window, now: now, width: 340).box.size.height
        }
        #expect(Set(heights.map { ($0 * 2).rounded() }).count == 1, "limit rows differ in height: \(heights)")
    }
}

/// The account row's saved-reset mark reads "+1 reset" for one reset
/// and "+N resets" for more, in the chip and in the row's VoiceOver
/// label; a stale reading's READING section shows no Problem row, since
/// the Why row already says the reason in the app's own words.
@MainActor
struct QuotaAccountWordingTests {
    @Test func computerLinesOnlyTellApartRowsThePersonLineCouldNot() throws {
        let model = QuotasModel(computers: [.init(id: "a", name: "Studio", client: QuotaComputer()),
                                            .init(id: "b", name: "Studio", client: QuotaComputer())])
        let entries = [QuotaEntry(provider: "codex", email: "same@example.com"),
                       QuotaEntry(provider: "codex", email: "same@example.com"),
                       QuotaEntry(provider: "codex", personId: "seat-x", email: "same@example.com"),
                       QuotaEntry(provider: "codex", email: "other@example.com")]
        let group = QuotasPresentation.ProviderGroup(provider: "codex", entries: entries)
        let names = model.displayNames
        let a = try #require(names["a"])
        let b = try #require(names["b"])
        #expect(a != b && a.hasPrefix("Studio · ") && b.hasPrefix("Studio · "))
        let lines = QuotasPresentation.computerLines(in: group, computerIDs: ["a", "b", "b", "a"], names: names)
        #expect(lines == ["On \(a)", "On \(b)", nil, nil])
        let card = QuotaProviderCard.box(group, now: Date(), width: 340, computerLines: lines) { _ in }.make()
        let rows = quotaSubviews(in: card).compactMap { $0 as? UIButton }
        try #require(rows.count == 4)
        expectPersonLine("On \(a)", in: rows[0])
        expectPersonLine("On \(b)", in: rows[1])
        #expect(rows[2].accessibilityLabel?.contains("On ") == false)
        #expect(rows[3].accessibilityLabel?.contains("On ") == false)
    }

    @Test func theComputersFactWrapsADeepList() throws {
        let names = ["Studio beside the big window", "Workstation in the second room", "Travel computer on the shelf",
                     "Desk across the hall", "Small computer under the stairs"]
        let sheet = QuotaAccountSheet(display: {
            .init(entry: QuotaEntry(provider: "claude"), computers: names, resetComputer: names.first,
                  offersHold: false, hasReplyToCheck: false, resetInFlight: false, openKind: nil, allowedKinds: [])
        }, clock: MenuPageClock(), useSavedReset: nil, checkSavedReset: nil, useClaudeSavedReset: nil)
        let labels = sheet.render(width: 260, category: .large).flatMap { quotaSubviews(in: $0.make()) }
            .compactMap { $0 as? UILabel }
        #expect(labels.contains { $0.text == "Computers" })
        let value = try #require(labels.first { $0.text == names.joined(separator: ", ") })
        #expect(value.lineBreakMode == .byWordWrapping && value.numberOfLines == 0)
        #expect(value.bounds.height > value.font.lineHeight * 2)
    }

    @Test(arguments: [SavedResetOutcome.unconfirmed, .refused(code: "provider_unavailable"), .noCredit])
    func theSheetStopsPromisingASafeRepeatWhenARequestExpires(outcome: SavedResetOutcome) {
        var openID: String? = "original"
        let entry = QuotaEntry(provider: "codex", account: "one", savedResets: .init(availableCount: 2))
        let sheet = QuotaAccountSheet(display: {
            .init(entry: entry, computers: ["Studio"], resetComputer: "Studio", offersHold: true,
                  hasReplyToCheck: false, resetInFlight: false, openKind: nil, allowedKinds: [], openRequestID: openID)
        }, clock: MenuPageClock(), useSavedReset: nil, checkSavedReset: nil, useClaudeSavedReset: nil,
           initialSavedResetOutcome: outcome)
        func showsOutcome() -> Bool {
            sheet.render(width: 340, category: .large).flatMap { labels(in: $0.make()) }.contains(outcome.message)
        }
        #expect(showsOutcome())
        openID = nil
        #expect(showsOutcome() == outcome.settlesRequest)
        openID = "replacement"
        #expect(showsOutcome() == outcome.settlesRequest)
    }

    /// insula's two seats name each person by their own email, so each row
    /// is told apart by its name and needs no person line.
    @Test func theRecordedSeatsShowEachPersonByTheirOwnName() throws {
        let seated = try JSONDecoder().decode(QuotaReading.self,
                                              from: QuotaPersonSamples.served(QuotaPersonSamples.twoSeats()))
        #expect(Set(seated.entries.map(\.account)) == [QuotaPersonSamples.workspace])
        let rows = try accountRows(seated.entries)
        try #require(rows.count == 2)
        #expect(rows[0].accessibilityLabel?.hasPrefix("first@example.com,") == true)
        #expect(rows[1].accessibilityLabel?.hasPrefix("second@example.com,") == true)
        #expect(rows.allSatisfy { $0.accessibilityLabel?.contains("Person ") == false })
    }

    /// Without an email, both seats and the merged row are named by their
    /// shared workspace, so a person line tells each seat apart and marks
    /// the merged row as having no person yet.
    @Test func duplicateAccountNamesShowEachSeatAndKeepAnUnknownPersonSeparate() throws {
        func unnamed(_ body: Data) throws -> Data {
            try QuotaPersonSamples.reply(QuotaPersonSamples.rows(body).map { $0.filter { $0.key != "accountInfo" } })
        }
        let twoSeats = try unnamed(QuotaPersonSamples.twoSeats())
        let unknown = try unnamed(QuotaPersonSamples.personUnknown())
        let decoder = JSONDecoder()
        let seated = try decoder.decode(QuotaReading.self, from: twoSeats)
        let unnamed = try decoder.decode(QuotaReading.self, from: unknown)
        #expect(seated.skipped.isEmpty && unnamed.skipped.isEmpty)
        #expect(try accountRows(seated.entries).count == 2)
        #expect(try accountRows(unnamed.entries).count == 1)

        let entries = seated.entries + unnamed.entries
        let rows = try accountRows(entries)
        try #require(rows.count == 3)
        expectPersonLine("Person ID: \(QuotaPersonSamples.seatA)", in: rows[0])
        expectPersonLine("Person ID: \(QuotaPersonSamples.seatB)", in: rows[1])
        expectPersonLine("Person not known yet", in: rows[2])

        for entry in entries {
            let row = try #require(try accountRows([entry]).first)
            #expect(row.accessibilityLabel?.contains("Person ") == false)
        }
    }

    @Test func duplicateDisplayNamesIgnoreCaseAndSurroundingWhitespace() throws {
        let rows = try QuotaPersonSamples.rows(QuotaPersonSamples.twoSeats())
        let variants = zip(rows, ["  Seat@example.com ", "seat@example.com"]).map { row, email in
            row.merging(["accountInfo": ["email": email]]) { _, new in new }
        }
        let reading = try JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.reply(variants))
        let buttons = try accountRows(reading.entries)
        try #require(buttons.count == 2)
        expectPersonLine("Person ID: \(QuotaPersonSamples.seatA)", in: buttons[0])
        expectPersonLine("Person ID: \(QuotaPersonSamples.seatB)", in: buttons[1])
    }

    private func accountRows(_ entries: [QuotaEntry]) throws -> [UIButton] {
        let group = try #require(QuotasPresentation.groups(entries).first)
        return quotaSubviews(in: QuotaProviderCard.box(group, now: Date(), width: 340) { _ in }.make())
            .compactMap { $0 as? UIButton }
    }

    private func expectPersonLine(_ text: String, in row: UIButton) {
        #expect(row.accessibilityLabel?.contains(text) == true)
        #expect(quotaSubviews(in: row).contains { ($0 as? UILabel)?.text == text })
    }

    @Test func theSavedResetMarkIsSingularForOneAndPluralForMore() {
        #expect(mark(availableCount: 1).contains("+1 reset"))
        #expect(!mark(availableCount: 1).contains("resets"))
        #expect(mark(availableCount: 2).contains("+2 resets"))
    }

    @Test func aStaleReadingWithAnErrorClassShowsNoProblemRow() {
        let entry = QuotaEntry(provider: "codex", email: "one@example.com", plan: "pro",
            fetchedAt: Date(timeIntervalSince1970: 1_000_000),
            stale: QuotaStale(since: Date(timeIntervalSince1970: 999_000), reason: "upstream_failed"),
            errorClass: "credential_rejected")
        let text = QuotaAccountSheet(entry: entry, computer: "Studio")
            .render(width: 360, category: .large).flatMap { labels(in: $0.make()) }
        #expect(!text.contains("Problem"))
        #expect(!text.contains { $0.contains("credential rejected") })
        #expect(text.contains("the provider isn't answering"))
        let order = ["Plan", "Read", "Refresh", "Why", "Computer"].compactMap { text.firstIndex(of: $0) }
        #expect(order == order.sorted() && order.count == 5, "a READING row went missing or moved: \(text)")
    }

    private func mark(availableCount: Int) -> String {
        let entry = QuotaEntry(provider: "codex", email: "one@example.com",
            savedResets: QuotaSavedResets(availableCount: availableCount))
        let group = QuotasPresentation.ProviderGroup(provider: "codex", entries: [entry])
        let labels = labels(in: QuotaProviderCard.box(group, now: Date(), width: 340) { _ in }.make())
        guard let label = labels.first(where: { $0.hasPrefix("one@example.com") }) else {
            Issue.record("no account row label in \(labels)")
            return ""
        }
        return label
    }

    private func labels(in view: UIView) -> [String] {
        if view.isAccessibilityElement, let label = view.accessibilityLabel { return [label] }
        return view.subviews.flatMap { labels(in: $0) }
    }
}

/// How the Quotas page reads its computers.
@MainActor
struct QuotasModelTests {
    @Test func aLateQuotaReadDoesNotReplaceTheNewerReading() async throws {
        let computer = QuotaComputer()
        let model = QuotasModel(computers: [.init(id: "a", name: "Desk", client: computer)])
        let gate = SecretTestGate()
        await computer.holdNextRead(on: gate)
        let older = Task { await model.refresh() }
        await gate.waitUntilEntered()
        await computer.setUsedPercent(82)
        await model.refresh()
        #expect(model.readings.first?.reading.entries.first?.windows.first?.usedPercent == 82)
        await gate.release()
        await older.value
        #expect(model.readings.first?.reading.entries.first?.windows.first?.usedPercent == 82)
    }

    @Test func aComputerWithoutQuotaReadingsIsNeverAsked() async {
        let computer = QuotaComputer()
        await computer.setOffered(false)
        let model = QuotasModel(computers: [.init(id: "a", name: "home-mac", client: computer)])
        await model.refresh()
        #expect(model.noneAvailable)
        #expect(await computer.reads == 0)
    }

    @Test func aFailedReadKeepsTheLastReading() async throws {
        let computer = QuotaComputer()
        let model = QuotasModel(computers: [.init(id: "a", name: "home-mac", client: computer)])
        await model.refresh()
        #expect(model.readings.first?.reading.entries.map(\.provider) == ["claude"])
        await computer.setFailing(true)
        await model.refresh()
        #expect(model.readings.first?.reading.entries.map(\.provider) == ["claude"], "a failed read blanked the page")
        #expect(model.unanswered.map(\.line) == ["home-mac didn't answer. This shows its last reading."])
    }

    /// With another computer's reading on the page, an unread one would otherwise be missing without a word.
    @Test func aComputerThatNeverAnsweredIsNamed() async throws {
        let silent = QuotaComputer()
        await silent.setFailing(true)
        let model = QuotasModel(computers: [.init(id: "a", name: "home-mac", client: QuotaComputer()),
                                            .init(id: "b", name: "Workshop", client: silent)])
        await model.refresh()
        #expect(model.readings.count == 1)
        #expect(model.unanswered.map(\.line) == ["Workshop didn't answer. Accounts that only it knows aren't shown."])
    }

    /// The page reads at once, then reads again after the watch's notices;
    /// without a watch it reads every minute.
    @Test func followingReadsOnNoticesOrEveryMinute() async throws {
        let computer = QuotaComputer()
        let model = QuotasModel(computers: [.init(id: "a", name: "home-mac", client: computer)], noticeGap: .zero)
        let waits = QuotaWaits()
        model.sleep = { await waits.wait($0) }
        let follow = Task { await model.follow() }

        try await until { await computer.watchesOpened == 1 }
        #expect(await computer.reads == 1, "the page didn't read before opening the watch")
        await computer.notify()
        try await until { await computer.reads == 2 }

        await computer.endWatch()
        try await until { await waits.durations == [QuotasModel.refreshInterval] }
        #expect(await computer.reads == 2, "a watch that ended at once was followed by an immediate read loop")
        follow.cancel()
    }

    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out waiting")
    }
}

/// Serves `usage.get` and `usage.watch` from a script.
private actor QuotaComputer: ManagementClient {
    private var offered = true
    private var failing = false
    private var usedPercent = 5
    private var usageReply: Data?
    private var readGate: SecretTestGate?
    private(set) var reads = 0
    private(set) var watchesOpened = 0
    private var continuation: AsyncStream<ManagementWatchEvent>.Continuation?

    func setOffered(_ offered: Bool) { self.offered = offered }
    func setFailing(_ failing: Bool) { self.failing = failing }

    func setUsedPercent(_ percent: Int) { usedPercent = percent }
    func setUsageReply(_ reply: Data) { usageReply = reply }
    func holdNextRead(on gate: SecretTestGate) { readGate = gate }

    func notify() { continuation?.yield(.notice(Data("{}".utf8))) }

    func endWatch() {
        continuation?.yield(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        continuation?.finish()
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.usageGet.rawValue else { throw ManagementCallError(message: "not served") }
        reads += 1
        if failing { throw ManagementCallError(message: "busy") }
        let snapshot = usedPercent
        if let gate = readGate {
            readGate = nil
            await gate.wait()
        }
        if let usageReply { return usageReply }
        return Data(#"[{"provider": "claude", "usage": {"primary": {"usedPercent": \#(snapshot), "windowMinutes": 300}}}]"#.utf8)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        watchesOpened += 1
        let (stream, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        self.continuation = continuation
        return ScriptedQuotaWatch(events: stream)
    }
}

@MainActor
private func quotaSubviews(in view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap { quotaSubviews(in: $0) }
}

private final class ScriptedQuotaWatch: ManagementWatch, @unchecked Sendable {
    let events: AsyncStream<ManagementWatchEvent>
    init(events: AsyncStream<ManagementWatchEvent>) { self.events = events }
    func cancel() async {}
}

private actor QuotaWaits {
    private(set) var durations: [Duration] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    func wait(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { held.append($0) }
    }
}
