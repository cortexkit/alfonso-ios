import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Replays served consent bytes through the production reply decoder and
/// records every call, so a test can prove what was (or wasn't) sent.
actor SpendingMediaConsentClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }
    private var replies: [String: [Data]] = [:]
    private(set) var calls: [Call] = []
    private var holdsAnswers = false
    private var held: CheckedContinuation<Void, Never>?
    /// Answers refused by the store's own dispatch check before they left.
    private(set) var vetoes = 0
    var isHoldingAnswer: Bool { held != nil }

    /// Holds every answer just before the store's dispatch check runs, until
    /// `release()`, so a test can change the card while a write waits to leave.
    func holdAnswers() { holdsAnswers = true }

    func release() {
        holdsAnswers = false
        held?.resume()
        held = nil
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if method == FedOperation.consentAnswer.rawValue, holdsAnswers {
            await withCheckedContinuation { held = $0 }
        }
        guard dispatchAllowed?() != false else {
            vetoes += 1
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    func enqueue(_ operation: FedOperation, _ body: Data) {
        replies[operation.rawValue, default: []].append(body)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        guard replies[method]?.isEmpty == false, let body = replies[method]?.removeFirst() else {
            throw FedFailure.moduleError(code: "unscripted", message: "Not scripted")
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    var answers: [Call] { calls.filter { $0.method == FedOperation.consentAnswer.rawValue } }
}

/// Cingulate's served Spending Tracker media cards, read as the phone reads
/// them: the typed facts, the words built from them, and the answers a tap
/// may send.
@MainActor @Suite(.serialized)
struct SpendingMediaCardTests {
    enum Sample: String, CaseIterable, Sendable {
        case defaultAsk = "default-ask"
        case ruleAsk = "rule-ask"
        case allowance = "allowance-exhausted"
        case limitOnly = "ordinary-limit-only"
        case scopedLimit = "scoped-limit"

        var fixedPrice: Bool { self == .limitOnly || self == .scopedLimit }
        var recordedCheck: Bool { self == .allowance || self == .limitOnly || self == .scopedLimit }
    }

    static let set = "consent-requester-astrocyte-media-v1.3"
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/\(set)")
    /// The route whose recordings the phone replays.
    static let route = "phone"
    nonisolated static let filedAt = Date(timeIntervalSince1970: 10)

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("\(name).json"))
    }

    static func bytes(_ sample: Sample, _ name: String) throws -> Data {
        try bytes("\(sample.rawValue)-\(route)-\(name)")
    }

    /// The served card object inside a get reply, to change one field of.
    static func served(_ sample: Sample) throws -> [String: Any] {
        let reply = try #require(JSONSerialization.jsonObject(with: bytes(sample, "get-reply")) as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    /// A list reply holding `card`, under a revision no other reply in the
    /// run shares, so the store reads it as new.
    static func listReply(_ card: [String: Any]) throws -> Data {
        revision += 1
        return try JSONSerialization.data(withJSONObject: ["result": ["records": [card], "revision": "pending-v1:\(revision):test"]])
    }
    private static var revision = 100

    static func names() -> BudgetNames {
        let names = BudgetNames()
        names.agents["example-agent"] = .init(name: "CMO", creature: UIImage(systemName: "person.circle"))
        names.staffedProjects["example-project"] = .init(name: "spring-launch")
        return names
    }

    static func pending(_ body: Data, client: SpendingMediaConsentClient,
                        store: ElicitationStore) async throws -> ElicitationRecord {
        await client.enqueue(.consentListPending, body)
        try #require(await store.refresh())
        #expect(store.unreadable.isEmpty)
        try #require(store.pending.count == 1)
        return try #require(store.pending.first)
    }

    @Test func samplesMatchTheirPinnedManifest() throws {
        let manifest = try Data(contentsOf: Self.directory.appendingPathComponent("SHA256SUMS"))
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(digest(manifest) == "5e0d3a167b9ac3c713dd9d2d97c84cc9526dec6baef341e046f9ae582a8790e8")
        var listed = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            #expect(listed.insert(name).inserted)
            #expect(digest(try Data(contentsOf: Self.directory.appendingPathComponent(name))) == String(parts[0]), "\(name) changed")
        }
        let actual = try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)
        #expect(Set(actual) == listed.union(["SHA256SUMS"]))
        #expect(listed.count == 202)
    }

    // MARK: Typed facts

    static func expected(_ sample: Sample) -> (reason: SpendingMediaCard.Reason, maximum: UInt64?,
                                               rule: SpendingMediaCard.Rule?, allowances: Int, limits: Int) {
        switch sample {
        case .defaultAsk:
            return (.defaultAsk, 1_680_000_000, nil, 0, 0)
        case .ruleAsk:
            return (.ruleAsk, 1_680_000_000, .init(ruleID: "ask-videos", scope: "project", id: "example-project",
                covers: "video", mode: "ask", period: nil, limitNanos: nil, spentNanos: nil, remainingNanos: nil), 0, 0)
        case .allowance:
            return (.allowance, 1_680_000_000, .init(ruleID: "agent-videos", scope: "alfonso", id: "example-agent",
                covers: "video", mode: "limit", period: "once", limitNanos: 2_000_000_000, spentNanos: 1_880_000_000,
                remainingNanos: nil), 2, 1)
        case .limitOnly:
            return (.limit, nil, nil, 0, 1)
        case .scopedLimit:
            return (.limit, 1_120_000_000, nil, 0, 1)
        }
    }

    @Test(arguments: Sample.allCases)
    func listGetAndWatchServeTheSameTypedCard(_ sample: Sample) async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { Self.filedAt })
        let card = try await Self.pending(Self.bytes(sample, "list-reply"), client: client, store: store)
        await client.enqueue(.consentGet, try Self.bytes(sample, "get-reply"))
        #expect(try await client.elicitation(id: card.elicitationID) == card)
        let watch = try #require(JSONSerialization.jsonObject(with: Self.bytes(sample, "watch")) as? [String: Any])
        #expect(watch["type"] as? String == "changed")
        #expect(try ElicitationRecord(wire: #require(watch["card"])) == card)

        let media = try #require(card.spendingMedia)
        let expected = Self.expected(sample)
        #expect(card.spendingMediaMarked)
        #expect(!card.inputsUnreadable)
        #expect(try ApprovalPageTests.Phone(card, at: 10_000).page?.what?.spending == nil)
        #expect(card.requirePresence == sample.recordedCheck)
        #expect(card.options.map(\.id) == ["allow_once", "deny"])
        #expect(media.agentID == "example-agent")
        #expect(media.projectID == "example-project")
        #expect(media.workspaceID == (sample == .allowance || sample == .scopedLimit ? "example-workspace" : nil))
        #expect(media.kind == "video")
        #expect(media.output == "one 10-second video")
        #expect(media.provider == "example-provider")
        #expect(media.model == "example-model")
        #expect(media.estimateNanos == 1_120_000_000)
        #expect(media.maximumNanos == expected.maximum)
        #expect(media.reservationNanos == expected.maximum ?? 1_120_000_000)
        #expect(media.reason == expected.reason)
        #expect(media.rule == expected.rule)
        #expect(media.allowances.count == expected.allowances)
        #expect(media.limits.count == expected.limits)
        if sample == .allowance {
            #expect(media.allowances.map(\.ruleID) == ["agent-videos", "project-media"])
            #expect(media.allowances.map(\.remainingNanos) == [120_000_000, 1_120_000_000])
            #expect(media.limits == [.init(scope: "overall", id: nil, period: "day", limitNanos: 2_000_000_000, spentNanos: 1_880_000_000,
                                           remainingNanos: 120_000_000, resetsAtMs: 1_767_398_400_000)])
        }
    }

    /// The typed facts are part of the card's equality: a re-served card
    /// with one different filed amount is a changed card, and the phone may no
    /// longer answer the one the person saw.
    @Test func aChangedFiledAmountMakesTheShownCardStale() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { Self.filedAt })
        let shown = try await Self.pending(Self.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        var changed = try Self.served(.defaultAsk)
        var scope = try #require(changed["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        media["max_cost_nanos"] = 1_680_000_001
        scope["media"] = media
        changed["scope"] = scope
        let fresh = try await Self.pending(Self.listReply(changed), client: client, store: store)
        #expect(fresh.id == shown.id)
        #expect(fresh != shown)
        #expect(fresh.spendingMedia?.maximumNanos == 1_680_000_001)
        #expect(!store.canAnswer(shown))
        let phone = try ApprovalPageTests.Phone(shown, at: 10_000)
        let oldPage = try #require(phone.page)
        phone.tell(.came(.init(computer: "studio", card: try #require(fresh.served?.json), age: phone.age)))
        let freshPage = try #require(phone.page)
        #expect(freshPage.version != oldPage.version)
        let before = phone.asked.count
        phone.tellObsolete(.tap(.init(version: oldPage.version, choices: oldPage.choices, option: "allow_once")))
        #expect(phone.asked.count == before)
    }

    // MARK: Words

    @Test(arguments: Sample.allCases)
    func wordsComeFromTheTypedFactsAndDisplayNames(_ sample: Sample) throws {
        let card = try #require(try ElicitationRecord(wire: Self.served(sample)).spendingMedia)
        let words = SpendingMediaCardWords(card: card, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(words.title == "CMO wants to make one 10-second video")
        #expect(words.model == "example-model · example-provider")
        #expect(words.cost == (sample.fixedPrice ? "$1.12" : "$1.12 · $1.68 to reserve"))
        #expect(words.costLabel == (sample.fixedPrice ? "Cost" : "Estimated cost"))
        #expect(SpendingMediaCardWords.footnote == "Approve once covers this request only.")
        #expect(words.priceWarning == (sample.fixedPrice ? nil : "The provider may charge more than the reserved amount."))
        #expect(words.project == "spring-launch")
        let askedBy = switch sample {
        case .defaultAsk: "No allowance set · Ask every time (default)"
        case .ruleAsk: "spring-launch · Video · Ask every time"
        case .allowance: "CMO · Video · One-off $2.00 · $0.12 left"
        case .limitOnly, .scopedLimit: "Spending limit"
        }
        #expect(words.askedBy == askedBy)
        #expect(words.facts.map(\.label) == ["Model", sample.fixedPrice ? "Cost" : "Estimated cost", "Project", "Asked by"])
        // The amount to reserve is not a cap on what the provider charges.
        let money = [words.cost, SpendingMediaCardWords.footnote, words.priceWarning ?? "", words.attentionHeadline] + words.facts.map(\.value)
        for phrase in ["at most", "up to", "estimate only", "provider, model and estimate"] {
            #expect(!money.contains { $0.contains(phrase) }, "\(phrase) shown")
        }
        let crossed = words.crossed.map { "\($0.name) / \($0.detail)" }
        switch sample {
        case .defaultAsk, .ruleAsk:
            #expect(crossed.isEmpty)
            #expect(words.crossedLine == nil)
        case .allowance:
            #expect(crossed == ["CMO · Video / One-off $2.00 · $0.12 left",
                                "spring-launch · All generated media / $3.00 a month · $1.12 left",
                                "Everyone · Spending limit / $2.00 a day · $0.12 left"])
            #expect(words.crossedLine == "This request exceeds two allowances and a spending limit.")
        case .limitOnly, .scopedLimit:
            let who = sample == .scopedLimit ? "spring-launch" : "Everyone"
            #expect(crossed == ["\(who) · Spending limit / $1.00 a day · $1.00 left"])
            #expect(words.crossedLine == "This request exceeds a spending limit.")
        }
    }

    @Test(arguments: Sample.allCases)
    func unknownNamesReadAsNeutralWordsNeverIDs(_ sample: Sample) throws {
        let card = try #require(try ElicitationRecord(wire: Self.served(sample)).spendingMedia)
        let words = SpendingMediaCardWords(card: card, names: BudgetNames(), directory: AgentCreatureDirectory())
        #expect(words.title == "A Fonso wants to make one 10-second video")
        #expect(words.project == "A project")
        let shown = [words.title, words.askedBy, words.crossedLine ?? ""] + words.facts.map(\.value)
            + words.crossed.flatMap { [$0.name, $0.detail] }
        for id in ["example-agent", "example-project", "example-workspace", "ask-videos", "agent-videos", "project-media", "reserved:"] {
            #expect(!shown.contains { $0.contains(id) }, "\(id) shown")
        }
    }

    /// The recorded allowance card's media scope with one change, read again.
    private static func allowanceCard(_ change: (inout [String: Any], inout [String: Any]) throws -> Void) throws -> ElicitationRecord {
        var served = try Self.served(.allowance)
        var scope = try #require(served["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        try change(&scope, &media)
        scope["media"] = media
        served["scope"] = scope
        return try ElicitationRecord(wire: served)
    }

    static let signInID = "apikey:openrouter:work"

    /// A crossed ordinary limit as Astrocyte files one: every limit but the
    /// overall one names whose it is.
    static func limit(_ scope: String, id: String?, extra: [String: Any] = [:]) -> [String: Any] {
        var limit: [String: Any] = ["scope": scope, "period": "day", "limit_nanos": 2_000_000_000,
                                    "remaining_nanos": 320_000_000, "spent_nanos": 1_680_000_000]
        limit["id"] = id
        return limit.merging(extra) { _, new in new }
    }

    static var scopedLimits: [[String: Any]] {
        [limit("overall", id: nil), limit("alfonso", id: "example-agent"),
         limit("project", id: "example-project"), limit("sign_in", id: signInID)]
    }

    @Test func scopedLimitsKeepTheirIDsAndNameTheirOwners() throws {
        let record = try Self.allowanceCard { _, media in media["limits"] = Self.scopedLimits }
        let card = try #require(record.spendingMedia)
        #expect(card.limits.map(\.scope) == ["overall", "alfonso", "project", "sign_in"])
        #expect(card.limits.map(\.id) == [nil, "example-agent", "example-project", Self.signInID])

        // A limit's id is part of the card: another sign-in is another card.
        var limits = Self.scopedLimits
        limits[3]["id"] = "apikey:openrouter:home"
        let other = try Self.allowanceCard { _, media in media["limits"] = limits }
        #expect(other.spendingMedia != nil)
        #expect(other != record)

        for names in [Self.names(), BudgetNames()] {
            let words = SpendingMediaCardWords(card: card, names: names, directory: AgentCreatureDirectory())
            let known = !names.agents.isEmpty
            #expect(words.crossed.suffix(4).map(\.name) == [
                "Everyone · Spending limit", known ? "CMO · Spending limit" : "A Fonso · Spending limit",
                known ? "spring-launch · Spending limit" : "A project · Spending limit", "A sign-in · Spending limit",
            ])
            #expect(words.crossedLine == "This request exceeds two allowances and four spending limits.")
            let shown = [words.title, words.askedBy, words.crossedLine ?? ""] + words.facts.map(\.value)
                + words.crossed.flatMap { [$0.name, $0.detail] }
            for id in ["example-agent", "example-project", "example-workspace", "apikey", "openrouter", "agent-videos"] {
                #expect(!shown.contains { $0.contains(id) }, "\(id) shown")
            }
        }
    }

    /// A limit field this build doesn't know is kept as part of the card, so a
    /// change to it is a changed card; another spelling of a known field is not
    /// such a field.
    @Test func limitExtensionsAreKeptAndCountTowardTheCard() throws {
        let first = try Self.allowanceCard { _, media in
            media["limits"] = [Self.limit("overall", id: nil, extra: ["window": ["tz": "UTC"]])]
        }
        let second = try Self.allowanceCard { _, media in
            media["limits"] = [Self.limit("overall", id: nil, extra: ["window": ["tz": "Europe/Istanbul"]])]
        }
        #expect(first.spendingMedia?.limits.first?.extensions == #"{"window":{"tz":"UTC"}}"#)
        #expect(second.spendingMedia != nil)
        #expect(first != second)
        let alias = try Self.allowanceCard { _, media in
            media["limits"] = [Self.limit("overall", id: nil, extra: ["remainingNanos": 1])]
        }
        #expect(alias.spendingMedia == nil && alias.inputsUnreadable)
    }

    /// What is left is the limit less what was spent, and never below zero.
    @Test func anOverspentLimitHasNothingLeft() throws {
        let record = try Self.allowanceCard { _, media in
            media["limits"] = [Self.limit("overall", id: nil, extra: ["spent_nanos": 2_500_000_000, "remaining_nanos": 0])]
        }
        let card = try #require(record.spendingMedia)
        let words = SpendingMediaCardWords(card: card, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(words.crossed.last.map { "\($0.name) / \($0.detail)" } == "Everyone · Spending limit / $2.00 a day · $0.00 left")
    }

    /// A workspace allowance is named by its own id, which must match the
    /// request's filed `workspace_id`. Without one (a project with no
    /// workspace) a workspace allowance can't be read, and is never matched
    /// to the project's current workspace.
    @Test(arguments: [true, false])
    func aWorkspaceAllowanceNeedsTheFiledWorkspace(_ filedWorkspace: Bool) throws {
        let record = try Self.allowanceCard { scope, media in
            if !filedWorkspace { scope["workspace_id"] = nil }
            var allowances = try #require(media["allowances"] as? [[String: Any]])
            allowances[1]["scope"] = "workspace"
            allowances[1]["id"] = "example-workspace"
            media["allowances"] = allowances
        }
        guard filedWorkspace else {
            #expect(record.spendingMedia == nil && record.inputsUnreadable)
            return
        }
        let card = try #require(record.spendingMedia)
        let names = Self.names()
        names.workspaces["example-workspace"] = "Marketing"
        let words = SpendingMediaCardWords(card: card, names: names, directory: AgentCreatureDirectory())
        #expect(words.crossed[1].name == "Marketing · All generated media")
    }

    /// A project with no workspace and no workspace rule is an ordinary,
    /// readable request.
    @Test(arguments: [Sample.defaultAsk, .ruleAsk, .limitOnly])
    func aProjectWithoutAWorkspaceIsReadable(_ sample: Sample) throws {
        let served = try Self.served(sample)
        let scope = try #require(served["scope"] as? [String: Any])
        #expect(scope["project_id"] as? String == "example-project")
        #expect(scope["workspace_id"] == nil)
        let card = try #require(try ElicitationRecord(wire: served).spendingMedia)
        #expect(card.workspaceID == nil)
    }

    /// A rule that asks can come with crossed allowances and limits: each is
    /// listed once, and the rule still reads as the reason. With no allowance
    /// set, a crossed limit is still listed under the default.
    @Test func anAskRuleKeepsItsReasonBesideAllowancesAndLimits() throws {
        func edited(_ sample: Sample, _ change: (inout [String: Any]) throws -> Void) throws -> SpendingMediaCard {
            var served = try Self.served(sample)
            var scope = try #require(served["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            try change(&media)
            scope["media"] = media
            served["scope"] = scope
            return try #require(try ElicitationRecord(wire: served).spendingMedia)
        }
        let filed = try #require(Self.served(.allowance)["scope"] as? [String: Any])
        let allowance = try #require(((filed["media"] as? [String: Any])?["allowances"] as? [Any])?.first)
        let card = try edited(.ruleAsk) { media in
            media["allowances"] = [allowance]
            media["limits"] = [Self.limit("alfonso", id: "example-agent")]
        }
        #expect(card.reason == .ruleAsk)
        let words = SpendingMediaCardWords(card: card, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(words.askedBy == "spring-launch · Video · Ask every time")
        #expect(words.crossed.map(\.name) == ["CMO · Video", "CMO · Spending limit"])
        #expect(words.crossedLine == "This request exceeds an allowance and a spending limit.")

        let plain = try edited(.defaultAsk) { $0["limits"] = [Self.limit("overall", id: nil)] }
        let plainWords = SpendingMediaCardWords(card: plain, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(plainWords.askedBy == "No allowance set · Ask every time (default)")
        #expect(plainWords.crossedLine == "This request exceeds a spending limit.")
    }

    @Test func dollarsAreExactToTheNanodollar() {
        #expect(SpendingMediaCard.dollars(0) == "$0.00")
        #expect(SpendingMediaCard.dollars(1) == "$0.000000001")
        #expect(SpendingMediaCard.dollars(125_000) == "$0.000125")
        #expect(SpendingMediaCard.dollars(10_000_000) == "$0.01")
        #expect(SpendingMediaCard.dollars(1_120_000_000) == "$1.12")
        #expect(SpendingMediaCard.dollars(1_680_000_001) == "$1.680000001")
        #expect(SpendingMediaCard.dollars(1_234_500_000_000) == "$1,234.50")
        #expect(SpendingMediaCard.dollars(UInt64.max) == "$18,446,744,073.709551615")
    }

    @Test func aSubCentCeilingIsNeverRoundedDown() throws {
        var served = try Self.served(.defaultAsk)
        var scope = try #require(served["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        media["est_cost_nanos"] = 4_000_000
        media["max_cost_nanos"] = 4_999_999
        scope["media"] = media
        served["scope"] = scope
        let card = try #require(try ElicitationRecord(wire: served).spendingMedia)
        let words = SpendingMediaCardWords(card: card, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(words.cost == "$0.004 · $0.004999999 to reserve")
    }

    /// A filed maximum equal to the estimate reserves nothing more: the cost
    /// reads as fixed.
    @Test func aMaximumEqualToTheEstimateReadsAsAFixedCost() throws {
        var served = try Self.served(.defaultAsk)
        var scope = try #require(served["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        media["max_cost_nanos"] = 1_120_000_000
        scope["media"] = media
        served["scope"] = scope
        let card = try #require(try ElicitationRecord(wire: served).spendingMedia)
        let words = SpendingMediaCardWords(card: card, names: Self.names(), directory: AgentCreatureDirectory())
        #expect(words.costLabel == "Cost" && words.cost == "$1.12")
        #expect(words.priceWarning == nil)
        #expect(words.attentionHeadline == "Cost: $1.12 · CMO: one 10-second video")
    }

    // MARK: Served parts checked before the generic decoder drops them

    /// Parts a consent card can carry that the media card never draws. The
    /// generic decoder drops some of them for consent cards (`warnings`,
    /// `comparison`) or when malformed (a preview without text, an option's
    /// numeric detail), so they are checked on the card as served.
    nonisolated static let undrawn: [(String, @Sendable (inout [String: Any]) -> Void)] = [
        ("warnings", { $0["warnings"] = ["This provider keeps uploads for 30 days."] }),
        ("empty warnings", { $0["warnings"] = [String]() }),
        ("preview", { $0["preview"] = ["label": "Prompt", "text": "A sunset"] }),
        ("preview without its text", { $0["preview"] = ["label": "Prompt"] }),
        ("comparison", { $0["comparison"] = ["against": "Last request", "rows": [["label": "Cost", "change": "higher"]]] }),
        ("explanation", { $0["explanation"] = ["label": "Why", "text": "Launch video"] }),
        ("option detail as a number", { card in
            var options = card["options"] as? [[String: Any]] ?? []
            options[0]["detail"] = 7
            card["options"] = options
        }),
        ("a lasting permission behind the yes", { card in
            var options = card["options"] as? [[String: Any]] ?? []
            options[0]["grant"] = ["resource": "spend"]
            card["options"] = options
        }),
        ("a text to read first", { $0["transientPreview"] = ["label": "Prompt", "bytes": 12, "complete": true] }),
        ("typed input", { $0["inputs"] = [["kind": "text", "label": "Code"]] }),
        ("input already supplied", { $0["input_supplied"] = true }),
    ]

    @Test(arguments: undrawn.indices)
    func servedPartsTheCardWouldDropMakeItUnreadable(_ index: Int) throws {
        let (name, change) = Self.undrawn[index]
        var served = try Self.served(.defaultAsk)
        change(&served)
        let card = try ElicitationRecord(wire: served)
        #expect(card.spendingMedia == nil, "\(name) was dropped behind an approvable card")
        #expect(card.spendingMediaMarked && card.inputsUnreadable, "\(name)")
        #expect(card.prompt == (try #require(Self.served(.defaultAsk)["prompt"] as? String)))
        #expect(!card.facts.isEmpty)
    }

    /// The parts the media card does accept as served: an empty `inputs`
    /// list and `input_supplied: false` are the ordinary card with no field.
    @Test func anEmptyInputListIsStillTheOrdinaryCard() throws {
        var served = try Self.served(.defaultAsk)
        served["inputs"] = [Any]()
        served["input_supplied"] = false
        #expect(try ElicitationRecord(wire: served).spendingMedia != nil)
    }

    /// A card with a deadline must state it as whole milliseconds. One with
    /// no `expiresAtMs` has no deadline and stays readable.
    @Test(arguments: ["valid", "absent", "text", "fraction", "boolean", "null", "negative", "past Int64"])
    func aDeadlineMustBeAWholeNumberOfMilliseconds(_ variant: String) throws {
        var served = try Self.served(.defaultAsk)
        #expect(served["expiresAtMs"] as? Int == 86_410_000)
        switch variant {
        case "valid": served["expiresAtMs"] = 86_500_000
        case "absent": served["expiresAtMs"] = nil
        case "text": served["expiresAtMs"] = "86410000"
        case "fraction": served["expiresAtMs"] = 86_410_000.5
        case "boolean": served["expiresAtMs"] = true
        case "null": served["expiresAtMs"] = NSNull()
        case "negative": served["expiresAtMs"] = -1
        default: served["expiresAtMs"] = NSNumber(value: UInt64(Int64.max) + 1)
        }
        // Through the reply's bytes, as the phone reads it.
        let bytes = try JSONSerialization.data(withJSONObject: served)
        let card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: bytes))
        #expect(card.spendingMediaMarked)
        switch variant {
        case "valid":
            #expect(card.spendingMedia != nil && card.expiresAtMs == 86_500_000)
        case "absent":
            #expect(card.spendingMedia != nil && card.expiresAtMs == nil)
        default:
            #expect(card.spendingMedia == nil && card.inputsUnreadable, "a \(variant) deadline left the card approvable")
        }
    }

    /// A marked scope that also carries an ordinary limit's fields is
    /// unreadable, and never shows the ordinary spending card's rows.
    @Test func aMarkedScopeNeverShowsTheOrdinarySpendingRows() throws {
        var served = try Self.served(.defaultAsk)
        var scope = try #require(served["scope"] as? [String: Any])
        scope["limit"] = "alfonso"
        served["scope"] = scope
        let card = try ElicitationRecord(wire: served)
        #expect(card.spendingMediaMarked && card.spendingMedia == nil)
        #expect(try ApprovalPageTests.Phone(card, at: 10_000).page?.what?.spending == nil)
        // The same fields on an unmarked card are the ordinary card's.
        scope["spend_kind"] = nil
        served["scope"] = scope
        let ordinary = try ElicitationRecord(wire: served)
        #expect(try ApprovalPageTests.Phone(ordinary, at: 10_000).page?.what?.spending != nil)
    }

    // MARK: The bell

    /// The bell's row for a readable media card names the Alfonso and the
    /// same cost the card shows, even on an older request that said "up to".
    /// A card that can only be declined lists only its decline,
    /// and one with nothing to offer lists nothing.
    @Test(arguments: [false, true])
    func theBellRowShowsTheTypedTitleAndCost(olderPrompt: Bool) throws {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "example-agent", name: "CMO", harness: "claude", session: "s1", creature: nil)])
        var served = try Self.served(.defaultAsk)
        if olderPrompt { served["prompt"] = "Make one 10-second video for up to $1.68?" }
        let variable = try ElicitationRecord(wire: served)
        var fixedCard = try Self.served(.limitOnly)
        fixedCard["elicitationId"] = "el-media-fixed"
        let fixed = try ElicitationRecord(wire: fixedCard)
        let declineOnly = try ElicitationRecord(wire: Self.damaged(.defaultAsk, id: "decline-only", deny: true))
        let unanswerable = try ElicitationRecord(wire: Self.damaged(.defaultAsk, id: "no-answer", deny: false))
        if olderPrompt {
            #expect(variable.prompt.contains("up to"))
        } else {
            #expect(variable.prompt.contains("Estimated cost $1.12, $1.68 to reserve."))
        }

        let items = AgentPagePresentation.attentionApprovals(consents: [variable, fixed, declineOnly, unanswerable],
                                                             unreadable: [], directory: directory)
        func item(_ record: ElicitationRecord) throws -> AgentPagePresentation.NeedsYouItem {
            try #require(items.first { $0.source == .consent(cardKey: record.id) })
        }
        let first = try item(variable)
        #expect(first.question == "Estimate: $1.12 · To reserve: $1.68 · CMO: one 10-second video")
        #expect(first.approvalQuestion == nil)
        #expect(first.options == ["Approve once", "Deny"])
        let second = try item(fixed)
        #expect(second.question == "Cost: $1.12 · CMO: one 10-second video")
        #expect(second.options == ["Approve once", "Deny"])
        for row in [first, second] {
            #expect(!row.question.contains("up to") && !row.question.contains("at most"))
        }
        // Cards that can't be read keep their served prompt and offer no grant.
        let third = try item(declineOnly)
        #expect(declineOnly.spendingMediaSafeDecline != nil && !declineOnly.spendingMediaUnanswerable)
        #expect(third.question == declineOnly.prompt)
        #expect(third.options == ["Don't allow"])
        let fourth = try item(unanswerable)
        #expect(unanswerable.spendingMediaUnanswerable)
        #expect(fourth.question == unanswerable.prompt)
        #expect(fourth.options.isEmpty)
    }

    /// A recorded card made unreadable by served warnings the media card
    /// wouldn't draw, under its own id: with its exact decline, or with the
    /// decline under another id, so nothing can be answered here.
    static func damaged(_ sample: Sample, id: String, deny: Bool) throws -> [String: Any] {
        var card = try served(sample)
        card["warnings"] = ["This provider keeps uploads for 30 days."]
        card["elicitationId"] = id
        if !deny {
            card["options"] = [["id": "allow_once", "effect": "grant", "label": "Allow once"],
                               ["id": "no", "effect": "decline", "label": "Don't allow"]]
        }
        return card
    }

    // MARK: Ordinary cards keep their behaviour

    @Test(arguments: ["alfonso-limit", "overall-limit"])
    func limitCardsKeepTheirOrdinaryChoices(_ name: String) throws {
        let reply = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: Self.directory
            .appendingPathComponent("\(name)-\(Self.route)-get-reply.json"))) as? [String: Any])
        let card = try ElicitationRecord(wire: #require(reply["result"]))
        #expect(card.spendingMedia == nil)
        #expect(!card.spendingMediaMarked)
        #expect(!card.inputsUnreadable)
        #expect(card.requirePresence)
        #expect(card.options.map(\.label) == ["Allow once", "Don't allow"])
        #expect(card.options.map(card.shownLabel) == ["Allow once", "Don't allow"])
        let phone = try ApprovalPageTests.Phone(card, at: 10_000)
        try #require(phone.page?.what?.spending != nil)
        #expect(phone.page?.options.map(\.id) == ["allow_once", "deny"])
    }

    /// A card the tracker didn't mark as media (an older filing, or another
    /// module's card with the same scope) is an ordinary consent card.
    @Test(arguments: ["unmarked", "other requester"])
    func unmarkedCardsStayOrdinary(_ variant: String) throws {
        var served = try Self.served(.defaultAsk)
        if variant == "unmarked" {
            var scope = try #require(served["scope"] as? [String: Any])
            scope["spend_kind"] = nil
            served["scope"] = scope
        } else {
            served["requesterLabel"] = "reserved:other"
        }
        let card = try ElicitationRecord(wire: served)
        #expect(card.spendingMedia == nil)
        #expect(!card.spendingMediaMarked)
        #expect(!card.inputsUnreadable)
        #expect(card.options.map(card.shownLabel) == ["Allow once", "Don't allow"])
        #expect(ElicitationCardPresentation.defaultLine(card) == "If you don't answer: Don't allow")
    }
}
