import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite struct BudgetMediaTests {
    private static let set = "budget-media-v1.6"

    // MARK: Wire

    @Test func mediaCheckUsesTheTrackersWireShapeAndRoute() {
        let method = FedOperation.spendLimitsMediaCheck.rawValue
        #expect(method == "spend.limits.media_check")
        #expect(BudgetWire.operations.contains(method))
        #expect(BudgetWire.moduleOverrides[method] == "astrocyte")
        #expect(FedManagementClient.moduleOverrides[method] == "astrocyte")
        #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        #expect(FedManagementClient.identityFreeOperations.contains(method))
        #expect(!FedOperation.spendLimitsMediaCheck.isMutation)
    }

    @Test func pinnedSamplesMatchTheirManifestAndDecode() throws {
        let directory = BudgetsTests.fixtures(Self.set)
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
            == "92a1de91adf6f59e3505de8fc1cc5bf83fca94d435b94965ce94f62ed02788a0")
        let rows = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(rows.count == 23)
        for row in rows {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            let data = try Data(contentsOf: directory.appendingPathComponent(String(parts[1])))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == parts[0], "\(parts[1])")
        }

        let status = try Self.status()
        let media = try #require(status.media)
        #expect(media.rules.map(\.ruleId) == ["agent-videos", "project-media", "workspace-images", "speech", "transcription", "music"])
        #expect(media.unreadable == 0 && !media.listUnreadable)
        #expect(media.rules[0].limitNanos == 2_000_000_000 && media.rules[0].spentNanos == 1_880_000_000)

        let check = try Self.check()
        #expect(Set(check.media.keys) == ["image", "video", "speech", "transcription", "music"])
        #expect(check.workspaceId == "example-workspace")
        let video = try #require(check.media["video"]?.value)
        #expect(video.ruleId == "agent-videos" && video.mode == "limit")
        #expect(video.limits?.compactMap(\.value?.remainingNanos) == [120_000_000, 1_120_000_000])
    }

    /// Check the filing against the tracker, then replay the approval
    /// service's actual phone response without rewriting any fields.
    @Test(arguments: ["default-ask", "rule-ask", "allowance-exhausted", "ordinary-limit-only", "scoped-limit"])
    func trackerAndPhoneShowTheSameReservation(_ name: String) async throws {
        let data = try BudgetsTests.sample(Self.set, "\(name).card")
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sample = try #require(SpendingMediaCardTests.Sample(rawValue: name))
        let envelope = try SpendingMediaCardTests.bytes("filing-\(name)")
        let filed = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        #expect(try #require(filed["params"] as? NSDictionary) == request as NSDictionary)
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let record = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(sample, "list-reply"), client: client, store: store)
        let card = try #require(record.spendingMedia)
        let crossedLimit = ["allowance-exhausted", "ordinary-limit-only", "scoped-limit"].contains(name)
        #expect(record.requirePresence == crossedLimit)
        #expect(request.keys.contains("require_presence") == crossedLimit)
        let words = SpendingMediaCardWords(card: card, names: SpendingMediaCardTests.names(), directory: AgentCreatureDirectory())
        let price = try #require(record.facts.first { $0.label == "Cost" })
        let fixed = name == "ordinary-limit-only" || name == "scoped-limit"
        #expect(record.prompt.hasPrefix(fixed ? "Make one 10-second video for $1.12?" :
            "Make one 10-second video? Estimated cost $1.12, $1.68 to reserve."))
        #expect(price.value == (fixed ? "$1.12" : "Estimated $1.12, $1.68 to reserve"))
        #expect(words.costLabel == (fixed ? "Cost" : "Estimated cost"))
        #expect(words.cost == (fixed ? "$1.12" : "$1.12 · $1.68 to reserve"))
        #expect((words.priceWarning != nil) == !fixed)
        #expect(words.attentionHeadline.hasPrefix(fixed ? "Cost: $1.12 · " : "Estimate: $1.12 · To reserve: $1.68 · "))
        if fixed {
            let project = name == "scoped-limit"
            #expect(card.maximumNanos == (project ? 1_120_000_000 : nil))
            #expect(words.crossed.map(\.name) == [project ? "spring-launch · Spending limit" : "Everyone · Spending limit"])
            #expect(words.crossed.map(\.detail) == ["$1.00 a day · $1.00 left"])
        }
        #expect(await client.answers.isEmpty)
    }

    @Test(arguments: ["default-ask", "rule-ask"])
    func recordedAskEveryTimeDistinguishesTheDefaultFromAnExplicitVideoRule(_ example: String) async throws {
        let status = try BudgetWire.decode(BudgetStatus.self, from: BudgetsTests.sample(Self.set, "\(example).status.reply"))
        let media = try #require(status.media)
        let explicit = example == "rule-ask"
        #expect(!media.listUnreadable && media.unreadable == 0)
        #expect(media.rules.map(\.ruleId) == (explicit ? ["video-review"] : []))
        let page = try await Self.hostedTexts(status: status)
        #expect(page.contains("Check a Fonso"))
        #expect(page.contains("Ask every time (default)") == !explicit)
        #expect(page.contains("Everyone · Video") == explicit)

        let check = try BudgetWire.decode(BudgetMediaCheck.self, from: BudgetsTests.sample(Self.set, "\(example).media-check.reply"))
        let lines = Self.lines(check, snapshot: media.rules)
        let kinds = ["image", "video", "speech", "music", "transcription"]
        #expect(Set(check.media.keys) == Set(kinds))
        for kind in kinds {
            let expected = explicit && kind == "video" ? "Everyone · Video · Ask every time" : BudgetMediaPresentation.defaultDecision
            #expect(lines(kind) == [expected], "\(kind) in \(example)")
        }
    }

    @Test func theRequestSendsTheAgentAndOnlyAChosenProject() async throws {
        let client = Client(reply: try BudgetsTests.sample(Self.set, "media-check.reply"))
        _ = try await client.budgetMediaCheck(agentID: "example-agent", projectID: "example-project")
        _ = try await client.budgetMediaCheck(agentID: "example-agent", projectID: nil)
        _ = try await client.budgetMediaCheck(agentID: "example-agent", projectID: "")
        let sent = await client.sent
        #expect(sent.map(\.method) == Array(repeating: FedOperation.spendLimitsMediaCheck.rawValue, count: 3))
        #expect(sent.map(\.params) == [["agent_id": "example-agent", "project_id": "example-project"],
                                       ["agent_id": "example-agent"], ["agent_id": "example-agent"]])
    }

    @Test func aBlankSelectionSendsNothing() async throws {
        let client = Client(reply: try BudgetsTests.sample(Self.set, "media-check.reply"))
        let budgets = try Self.budgets(client)
        let check = BudgetMediaCheckModel(budgets: budgets)
        check.follow()
        check.select(agent: "  ")
        check.select(project: "example-project")
        #expect(check.currentCheckForTesting == nil)
        #expect(await client.sent.isEmpty)
        guard case .idle = check.state else { Issue.record("Expected idle, got \(check.state)"); return }

        let blank = BudgetMediaCheckModel(budgets: budgets, agentID: "", projectID: " ")
        #expect(blank.agentID == nil && blank.projectID == nil)
        blank.follow()
        #expect(blank.currentCheckForTesting == nil)
    }

    // MARK: Status decoding

    @Test func absentEmptyAndMalformedMediaStayDistinctAndKeepTheOtherLimits() throws {
        #expect(try Self.status(dropping: "media").media == nil)
        let empty = try #require(try Self.status(media: [Any]()).media)
        #expect(empty.rules.isEmpty && empty.unreadable == 0 && !empty.listUnreadable)

        let malformed = try Self.status(media: "not a list")
        #expect(malformed.media?.listUnreadable == true)
        #expect(malformed.overall.month.limitNanos == 100_000_000_000)
        #expect(malformed.alfonso["example-agent"] != nil)

        var entries = try Self.mediaEntries()
        entries[1] = ["scope": 7]
        let partial = try #require(try Self.status(media: entries).media)
        #expect(partial.rules.count == 5 && partial.unreadable == 1 && !partial.listUnreadable)
    }

    // MARK: Words

    @Test func rulesReadAsWhoWhatModeAndWhatIsLeft() throws {
        let rules = try #require(try Self.status().media).rules
        let words = BudgetMediaPresentation(names: Self.names())
        let rows = rules.map(words.row)
        #expect(rows.map(\.name) == ["CMO · Video", "spring-launch · All generated media", "A workspace · Images",
                                     "Everyone · Speech", "Everyone · Transcription", "Everyone · Music"])
        #expect(rows.map(\.detail) == ["One-off $2.00 · $0.12 left", "$3.00 a month · $1.12 left", "$6.00 a day · $6.00 left",
                                       "Ask every time", "Ask every time", "Ask every time"])

        let unnamed = BudgetMediaPresentation(names: BudgetNames()).row(rules[0])
        #expect(unnamed.name == "A Fonso · Video")
        #expect(!unnamed.name.contains("example"))
    }

    @Test func aWorkspaceIsNamedOnlyByItsOwnID() throws {
        let rule = try #require(try Self.status().media?.rules.first { $0.scope == "workspace" })
        let names = Self.names()
        #expect(BudgetMediaPresentation(names: names).row(rule).name == "A workspace · Images")
        names.workspaces["example-workspace"] = "Launch team"
        #expect(BudgetMediaPresentation(names: names).row(rule).name == "Launch team · Images")
        // A project's workspace name is never borrowed for another workspace.
        let other = BudgetNames()
        other.staffedProjects["example-project"] = .init(name: "spring-launch", workspace: "Launch team")
        other.workspaces["another-workspace"] = "Studio"
        #expect(BudgetMediaPresentation(names: other).row(rule).name == "A workspace · Images")

        let check = try Self.check()
        let image = try #require(BudgetMediaPresentation.kinds.first)
        func also(_ names: BudgetNames) -> [String] {
            BudgetMediaPresentation(names: names).kind(image, check: check, snapshot: [],
                agentID: "example-agent", projectID: "example-project").lines.filter { $0.hasPrefix("Also applies") }
        }
        #expect(also(names) == ["Also applies: Launch team · Images · $6.00 left"])
        #expect(also(other) == ["Also applies: A workspace · Images · $6.00 left"])
    }

    @Test func overspentLimitsShowNothingLeftAndUnknownValuesStayNeutral() throws {
        let words = BudgetMediaPresentation(names: BudgetNames())
        let over = BudgetMediaRule(ruleId: "r", scope: "overall", id: nil, covers: "image", mode: "limit", period: "day",
            limitNanos: 1_000_000_000, spentNanos: 1_500_000_001, remainingNanos: nil)
        #expect(words.row(over).detail == "$1.00 a day · $0.00 left")
        let odd = BudgetMediaRule(ruleId: "r", scope: "galaxy", id: "g-1", covers: "holograms", mode: "barter", period: "aeon",
            limitNanos: 1, spentNanos: 0, remainingNanos: nil)
        let row = words.row(odd)
        #expect(row.name == "Some Fonsos · Other media")
        #expect(row.detail == BudgetMediaPresentation.unshown)
        // Sub-cent nanos are kept exactly until the money formatter rounds.
        let exact = BudgetMediaRule(ruleId: "r", scope: "overall", id: nil, covers: "media", mode: "limit", period: "month",
            limitNanos: 20_000_000_000, spentNanos: 7_394_999_999, remainingNanos: nil)
        #expect(words.left(exact) == "$12.61 left")
    }

    @Test func theCheckShowsTheNamedRuleAndEveryOtherLimit() throws {
        let check = try Self.check()
        let snapshot = try #require(try Self.status().media).rules
        let names = Self.names()
        names.workspaces["example-workspace"] = "Launch team"
        let words = BudgetMediaPresentation(names: names)
        let rows = BudgetMediaPresentation.kinds.map {
            words.kind($0, check: check, snapshot: snapshot, agentID: "example-agent", projectID: "example-project")
        }
        #expect(rows.map(\.title) == ["Images", "Video", "Speech", "Transcription", "Music"])
        #expect(rows[0].lines == ["spring-launch · All generated media · $3.00 a month · $1.12 left",
                                  "Also applies: Launch team · Images · $6.00 left"])
        #expect(rows[1].lines == ["CMO · Video · One-off $2.00 · $0.12 left",
                                  "Also applies: spring-launch · All generated media · $1.12 left"])
        #expect(rows[2].lines == ["spring-launch · All generated media · $3.00 a month · $1.12 left"])
    }

    @Test func theDefaultIsNamedOnlyWhenTheTrackerSaysSo() throws {
        let snapshot = try #require(try Self.status().media).rules
        let reply = try Self.check(editing: [
            "speech": ["mode": "ask", "default": true, "limits": [Any]()],
            "transcription": ["mode": "ask", "rule_id": "transcription", "limits": [Any]()],
            "music": ["mode": "limit", "limits": [Any]()],
        ], removing: "image")
        let lines = Self.lines(reply, snapshot: snapshot)
        #expect(lines("speech") == [BudgetMediaPresentation.defaultDecision])
        #expect(lines("transcription") == ["Everyone · Transcription · Ask every time"])
        // No rule id and no default flag: not the default, and not guessed.
        #expect(lines("music") == [BudgetMediaPresentation.unshown])
        #expect(lines("image") == [BudgetMediaPresentation.unshown])
    }

    @Test func contradictoryOrUnknownDecisionsStayNeutral() throws {
        let snapshot = try #require(try Self.status().media).rules
        let raw = try #require(JSONSerialization.jsonObject(with: BudgetsTests.sample(Self.set, "media-check.reply")) as? [String: Any])
        let video = try #require((raw["media"] as? [String: Any])?["video"] as? [String: Any])
        let videoLimit = try #require((video["limits"] as? [Any])?.first)
        let reply = try Self.check(editing: [
            // A default that also names a rule.
            "speech": ["mode": "ask", "default": true, "rule_id": "speech", "limits": [Any]()],
            // A mode this phone doesn't know.
            "transcription": ["mode": "barter", "rule_id": "transcription", "limits": [Any]()],
            // A default that doesn't ask.
            "music": ["mode": "limit", "default": true, "limits": [Any]()],
            // A limit decision naming a video rule for images.
            "image": ["mode": "limit", "rule_id": "agent-videos", "limits": [videoLimit]],
        ])
        let lines = Self.lines(reply, snapshot: snapshot)
        #expect(lines("speech") == [BudgetMediaPresentation.unshown])
        #expect(lines("transcription") == [BudgetMediaPresentation.unshown])
        #expect(lines("music") == [BudgetMediaPresentation.unshown])
        #expect(lines("image") == [BudgetMediaPresentation.unshown])
    }

    @Test func limitsForAnotherSelectionAreNeverPresentedAsApplicable() throws {
        let reply = try Self.check()
        let words = BudgetMediaPresentation(names: Self.names())
        let video = try #require(BudgetMediaPresentation.kinds.first { $0.key == "video" })
        // A check without a project cannot have project or workspace limits.
        let row = words.kind(video, check: reply, snapshot: [], agentID: "another-agent", projectID: nil)
        #expect(row.lines.first == BudgetMediaPresentation.unshown)
        #expect(!row.lines.contains { $0.contains("CMO") || $0.contains("spring-launch") || $0.contains("$") })
        let image = try #require(BudgetMediaPresentation.kinds.first { $0.key == "image" })
        let imageRow = words.kind(image, check: reply, snapshot: [], agentID: "example-agent", projectID: nil)
        #expect(imageRow.lines.first == BudgetMediaPresentation.unshown)
        #expect(!imageRow.lines.contains { $0.contains("$") })
    }

    @Test func anAskRuleBorrowsItsNameOnlyWhileItStillMatches() throws {
        func ask(_ id: String, scope: String, owner: String?, covers: String, mode: String = "ask") -> BudgetMediaRule {
            BudgetMediaRule(ruleId: id, scope: scope, id: owner, covers: covers, mode: mode, period: nil,
                limitNanos: nil, spentNanos: nil, remainingNanos: nil)
        }
        let snapshot = [
            ask("mine", scope: "alfonso", owner: "example-agent", covers: "music"),
            ask("someone-else", scope: "alfonso", owner: "another-agent", covers: "music"),
            ask("other-project", scope: "project", owner: "another-project", covers: "media"),
            ask("speech-only", scope: "overall", owner: nil, covers: "speech"),
            ask("now-a-limit", scope: "overall", owner: nil, covers: "music", mode: "limit"),
            ask("workspace", scope: "workspace", owner: "example-workspace", covers: "music"),
        ]
        func line(_ id: String) throws -> String {
            let reply = try Self.check(editing: ["music": ["mode": "ask", "rule_id": id, "limits": [Any]()]])
            return try #require(Self.lines(reply, snapshot: snapshot)("music").first)
        }
        #expect(try line("mine") == "CMO · Music · Ask every time")
        #expect(try line("workspace") == "A workspace · Music · Ask every time")
        for id in ["someone-else", "other-project", "speech-only", "now-a-limit", "missing"] {
            #expect(try line(id) == "A rule · Ask every time", "\(id)")
        }
    }

    // MARK: Stale and reordered replies

    @Test func aLateReplyForAnEarlierSelectionIsDropped() async throws {
        let client = HeldClient()
        let budgets = try Self.budgets(client)
        let check = BudgetMediaCheckModel(budgets: budgets)
        check.select(agent: "first")
        try await client.waitForRequests(1)
        let earlier = try #require(check.currentCheckForTesting)
        check.select(agent: "second")
        try await client.waitForRequests(2)
        let later = try #require(check.currentCheckForTesting)
        try #require(earlier != later)
        try await client.answer(1, with: Self.checkData(workspace: "second-reply"))
        await later.value
        try await client.answer(0, with: Self.checkData(workspace: "first-reply"))
        await earlier.value
        guard case .checked(let reply) = check.state else { Issue.record("Expected a reply, got \(check.state)"); return }
        #expect(reply.workspaceId == "second-reply")
        #expect(await client.agents == ["first", "second"])
    }

    @Test func aSnapshotFromAnotherComputerChecksAgainThere() async throws {
        let first = HeldClient()
        let second = HeldClient()
        let home = BudgetsModel.Computer(key: "home", name: "home-mac", client: first)
        let test = BudgetsModel.Computer(key: "test", name: "Test VM", client: second)
        let budgets = BudgetsModel(computers: [home, test],
            reading: .init(computer: home, status: try Self.status(), events: [], readAt: Date()))
        let check = BudgetMediaCheckModel(budgets: budgets, agentID: "example-agent")
        check.follow()
        try await first.waitForRequests(1)
        let earlier = try #require(check.currentCheckForTesting)
        #expect(check.computerKey == "home")

        // A later read that only the other computer answers moves the snapshot.
        await second.setStatus(try BudgetsTests.sample(Self.set, "status.reply"))
        await budgets.refresh()
        try #require(budgets.reading?.computer.key == "test")
        check.follow()
        try await second.waitForRequests(1)
        #expect(check.computerKey == "test")
        let later = try #require(check.currentCheckForTesting)
        try #require(earlier != later)
        try await first.answer(0, with: Self.checkData(workspace: "from-home"))
        await earlier.value
        guard case .checking = check.state else { Issue.record("A reply from the earlier computer was shown"); return }
        try await second.answer(0, with: Self.checkData(workspace: "from-test"))
        await later.value
        guard case .checked(let reply) = check.state else { Issue.record("Expected a reply, got \(check.state)"); return }
        #expect(reply.workspaceId == "from-test")
        // Another snapshot from the same computer doesn't ask again.
        await budgets.refresh()
        check.follow()
        #expect(check.currentCheckForTesting == later)
        #expect(await second.agents.count == 1)
    }

    @Test func refusalsAndUnreadableRepliesAreNotShownAsRules() async throws {
        let refusing = Client(errorCode: "fed_unknown_operation")
        let check = BudgetMediaCheckModel(budgets: try Self.budgets(refusing), agentID: "example-agent")
        check.follow()
        try await Self.settle { if case .failed = check.state { true } else { false } }
        guard case .failed(let kind) = check.state else { return }
        #expect(kind == .older)

        let garbled = Client(reply: Data(#"{"media": 4}"#.utf8))
        let unreadable = BudgetMediaCheckModel(budgets: try Self.budgets(garbled), agentID: "example-agent")
        unreadable.follow()
        try await Self.settle { if case .unreadable = unreadable.state { true } else { false } }
    }

    // MARK: Pages

    @Test(arguments: ["status-in-period", "status-limits-differ"])
    func theReadingNamesItsSourceWhetherOrNotOtherComputersAgree(_ name: String) async throws {
        let data = try BudgetsTests.sample("budget-fleet-v1.3", "\(name).reply")
        let status = try BudgetWire.decode(BudgetStatus.self, from: data)
        let words = try await Self.hostedTexts(status: status, computer: "Library")
        #expect(words.contains { $0.hasPrefix("These limits apply on Library. Totals include spending that other computers reported for the same day or month.") })
        #expect(words.contains("Limits differ on Workshop Desk.") == (name == "status-limits-differ"))
        #expect(words.contains("Change this setting in Alfonso on Library."))
        #expect(!words.contains { $0.contains("The same limits apply on every computer") })
    }

    /// What another computer has set differently. Only amounts, or a
    /// difference nobody can name, are a warning at the top.
    @Test(arguments: [
        ("same", false, []), ("amounts-differ", true, []), ("older-tracker", true, []), ("unknown-choice", true, []),
        ("at-limit-differs", false, ["At a limit, Workshop Desk stops paid work. Studio asks you first."]),
        ("when-unreachable-differs", false, ["If spending can't be checked, Workshop Desk stops paid work. Studio goes on."]),
        ("time-zone-differs", false,
         ["A day on Workshop Desk starts at another hour. It uses the time zone Europe/London."]),
        ("several-differ", true, [
            "At a limit, Workshop Desk asks you first. Studio stops paid work.",
            "If spending can't be checked, Workshop Desk stops paid work. Studio goes on.",
            "A day on Workshop Desk starts at another hour. It uses the time zone Europe/London.",
        ]),
    ] as [(String, Bool, [String])])
    func anotherComputersSettingsAreSaidBesideIt(name: String, warns: Bool, sentences: [String]) async throws {
        let status = try BudgetWire.decode(
            BudgetStatus.self, from: BudgetsTests.sample("budget-fleet-v1.4", "status-\(name).reply"))
        let words = try await Self.hostedTexts(status: status, computer: "Studio")
        #expect(words.contains("Limits differ on Workshop Desk.") == warns)
        let starts = ["At a limit, Workshop", "If spending can't be checked, Workshop", "A day on Workshop"]
        #expect(words.filter { text in starts.contains { text.hasPrefix($0) } } == sentences)
    }

    @Test func aDifferenceThatCannotBeReadCostsOnlyItself() throws {
        var object = try #require(JSONSerialization.jsonObject(
            with: BudgetsTests.sample("budget-fleet-v1.4", "status-time-zone-differs.reply")) as? [String: Any])
        var result = try #require(object["result"] as? [String: Any])
        var computers = try #require(result["computers"] as? [[String: Any]])
        computers[1]["differs"] = [7, ["what": 1], ["what": "at_limit", "here": NSNull()], ["what": "time_zone", "there": "Nowhere"]] as [Any]
        result["computers"] = computers
        object["result"] = result
        let status = try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(status.computers?.last?.differs?.count == 4)
    }

    @Test func noGeneralLimitsStillLeavesMediaRulesInForce() async throws {
        var object = try Self.payload()
        var overall = try #require(object["overall"] as? [String: [String: Any]])
        var month = try #require(overall["month"])
        month.removeValue(forKey: "limit_nanos")
        overall["month"] = month
        object["overall"] = overall
        let status = try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
        let words = try await Self.hostedTexts(status: status, computer: "Studio")
        #expect(words.contains("No general spending limits are set on Studio. Media rules are separate."))
        #expect(words.contains("One-off $2.00 · $0.12 left"))
        #expect(words.contains("These rules apply on Studio. Media made by Fonsos counts across computers with the same rule and period. Voice messages, dictation and calls don't count."))
    }

    @Test func theSectionSitsJustBeforeAtLimit() async throws {
        let texts = try await Self.hostedTexts(status: Self.status())
        let header = try #require(texts.firstIndex(of: "GENERATED MEDIA"))
        let atLimit = try #require(texts.firstIndex(of: "At a limit: Refuse"))
        let rules = try #require(texts.firstIndex(of: "CMO · Video"))
        #expect(header < rules && rules < atLimit)
        #expect(texts.contains("These rules apply on home-mac. Media made by Fonsos counts across computers with the same rule and period. Voice messages, dictation and calls don't count."))
        #expect(texts.contains("One-off $2.00 · $0.12 left"))
        #expect(texts.contains("Check a Fonso"))
        #expect(texts.contains("They are changed on a computer, not from the phone."))
        #expect(!texts.contains("Ask every time (default)"))
        #expect(!texts.contains { $0.contains("example-") })
    }

    @Test func oneReporterStillCountsAcrossComputersButAnEmptyOrOlderBreakdownDoesNot() async throws {
        var rule = try #require(try Self.mediaEntries().first as? [String: Any])
        let shares = try #require(rule["by_computer"] as? [String: Any])
        let share = try #require(shares.first)
        rule["by_computer"] = [share.key: share.value]
        let one = try await Self.hostedTexts(status: Self.status(media: [rule]))
        #expect(one.contains { $0.contains("counts across computers with the same rule and period") })
        for breakdown in [[:], nil] as [[String: Any]?] {
            rule["by_computer"] = breakdown
            let local = try await Self.hostedTexts(status: Self.status(media: [rule]))
            #expect(local.contains { $0.contains("count only spending on home-mac") })
            #expect(!local.contains { $0.contains("counts across computers") })
        }
        rule["by_computer"] = "unreadable"
        let unknown = try await Self.hostedTexts(status: Self.status(media: [rule]))
        #expect(unknown.contains("One-off $2.00 · $0.12 left"))
        #expect(!unknown.contains { $0.contains("count only spending") || $0.contains("counts across computers") })
    }

    @Test func mixedZonesCountOnlyTheMatchingPeriodAndKeepTheSourceName() async throws {
        let status = try BudgetWire.decode(BudgetStatus.self, from: BudgetsTests.sample("budget-fleet-v1.3", "status-zone-mismatch.reply"))
        let words = try await Self.hostedTexts(status: status, computer: "Studio Desk")
        #expect(words.contains { $0.hasPrefix("These rules apply on Studio Desk. Media made by Fonsos counts across computers") })
        #expect(words.contains("$10.00 a day · $5.00 left"))
        #expect(words.contains("Limits differ on New York Desk."))
        #expect(words.contains("This report doesn’t count for today or this month."))
        #expect(!words.contains("This report is from an earlier period and isn't counted."))
    }

    @Test func aSavedStopPolicyDistinguishesTheRegularLimitFromMediaAlone() async throws {
        var object = try Self.payload()
        object["when_unreachable"] = "stop"
        let status = try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
        let note = "Media allowances alone use the last known totals."
        let saved = try await Self.hostedTexts(status: status)
        #expect(saved.contains(note))
        let defaults = try await Self.hostedTexts(status: Self.status())
        #expect(!defaults.contains(note))
    }

    @Test func budgetScopeAndStopPolicyNameTheServingComputer() async throws {
        var object = try Self.payload()
        object["when_unreachable"] = "stop"
        let status = try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
        let words = try await Self.hostedTexts(status: status, computer: "Workshop")
        #expect(words.contains { $0.contains("If Workshop hasn't synced for 60 seconds") && $0.contains("until Workshop syncs.") })
        var rule = try #require(try Self.mediaEntries().first as? [String: Any])
        rule["by_computer"] = [:] as [String: Any]
        let local = try await Self.hostedTexts(status: Self.status(media: [rule]), computer: "Workshop")
        #expect(local.contains { $0.contains("Media allowances count only spending on Workshop.") })
    }

    @Test func anOlderTrackerOmitsTheSectionAndAnEmptyListShowsTheDefault() async throws {
        let old = try await Self.hostedTexts(status: Self.status(dropping: "media"))
        #expect(!old.contains("GENERATED MEDIA"))
        #expect(!old.contains("Check a Fonso"))
        #expect(!old.contains("Ask every time (default)"))
        #expect(old.contains("At a limit: Refuse"))

        let empty = try await Self.hostedTexts(status: Self.status(media: [Any]()))
        #expect(empty.contains("Ask every time (default)"))
        #expect(empty.contains("Applies when no rule matches."))

        let malformed = try await Self.hostedTexts(status: Self.status(media: ["x": 1]))
        #expect(malformed.contains("The rules for generated media can't be shown on this phone."))
        #expect(!malformed.contains("Ask every time (default)"))
        #expect(malformed.contains("All paid usage"))
        #expect(malformed.contains("At a limit: Refuse"))
    }

    @Test(arguments: [false, true])
    func theCheckPageListsTheFiveKindsAndFitsTheLargestText(withCreature: Bool) async throws {
        let client = Client(reply: try BudgetsTests.sample(Self.set, "media-check.reply"))
        let page = try Self.checkPage(creature: withCreature ? UIImage(systemName: "hare.fill") : nil, client: client)
        let model = page.model
        let hide = try await Self.host(page, category: .accessibilityExtraExtraExtraLarge)
        defer { hide() }
        // The answer is there before the page has drawn it.
        try await Self.settle {
            guard case .checked = model.state else { return false }
            page.view.setNeedsLayout()
            page.view.layoutIfNeeded()
            return Self.texts(page.view).contains("Transcription")
        }
        let texts = Self.texts(page.view)
        #expect(texts.contains("See which media rules apply to this Fonso on home-mac. This check runs no job and saves nothing."))
        let order = ["Images", "Video", "Speech", "Transcription", "Music"].compactMap { texts.firstIndex(of: $0) }
        #expect(order.count == 5 && order == order.sorted())
        #expect(texts.contains("CMO · Video · One-off $2.00 · $0.12 left"))
        #expect(await client.sent.map(\.params) == [["agent_id": "example-agent", "project_id": "example-project"]])
        for label in Self.labels(page.view) where label.window != nil {
            let ideal = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            #expect(ideal.height <= label.bounds.height + 1, "Clipped: \(label.text ?? "")")
        }
    }

    @Test func theProjectPickerIsDisabledWithoutProjects() async throws {
        let budgets = try Self.budgets(Client())
        let names = BudgetNames()
        names.agents["example-agent"] = .init(name: "CMO", creature: nil)
        let page = BudgetMediaCheckPage(model: BudgetMediaCheckModel(budgets: budgets), names: names)
        let hide = try await Self.host(page, category: .large)
        defer { hide() }
        let buttons = Self.buttons(page.view)
        let alfonso = try #require(buttons.first { $0.accessibilityLabel == "Fonso" })
        let project = try #require(buttons.first { $0.accessibilityLabel == "Project" })
        #expect(alfonso.isEnabled && alfonso.menu?.children.map(\.title) == ["CMO"])
        #expect(!project.isEnabled)
        #expect(Self.texts(page.view).contains("Choose a Fonso to see which rule decides each kind of media."))
    }

    // MARK: Navigation

    @Test func theBudgetsLinkPushesTheCheckOverTheSameModelAndNamesAndBackReturns() async throws {
        let environment = AppEnvironment(managementClient: ChatListComputer(),
            transportDescription: "Budgets media fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: [])
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        defer { router.stop() }
        let model = try Self.budgets(Client(reply: try BudgetsTests.sample(Self.set, "media-check.reply")))
        router.useBudgetsModelForTesting(model)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        router.navigation.setViewControllers([UIViewController()], animated: false)
        try await AppearanceProbe().show(router.navigation, in: window)

        router.open(.budgets(BudgetsRoute()))
        let budgets = try #require(router.navigation.topViewController as? BudgetsPage)
        try await Self.settle { budgets.view.window != nil && router.navigation.transitionCoordinator == nil }
        budgets.view.layoutIfNeeded()
        #expect(budgets.model === model)
        // The rows mount as they scroll into view, so look down the page.
        var found: UIButton?
        var offset: CGFloat = 0
        try #require(budgets.scroll.bounds.height > 0)
        while found == nil, offset <= budgets.scroll.contentSize.height {
            budgets.scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            budgets.scroll.layoutIfNeeded()
            found = Self.buttons(budgets.view).first { $0.accessibilityLabel == "Check a Fonso" }
            offset += budgets.scroll.bounds.height / 2
        }
        let link = try #require(found)
        link.sendActions(for: .touchUpInside)

        try await Self.settle { router.navigation.topViewController is BudgetMediaCheckPage }
        try await Self.settle { router.navigation.transitionCoordinator == nil }
        let check = try #require(router.navigation.topViewController as? BudgetMediaCheckPage)
        #expect(check.model.budgets === model)
        #expect(check.names === budgets.names)
        #expect(router.navigation.viewControllers.count == 3)

        check.close?()
        try await Self.settle { router.navigation.topViewController === budgets && router.navigation.transitionCoordinator == nil }
        #expect(router.navigation.viewControllers.count == 2)
    }

    // MARK: Helpers

    /// The media check of the sample Fonso and project, answered by the recorded reply.
    static func checkPage(creature: UIImage?) throws -> BudgetMediaCheckPage {
        try checkPage(creature: creature, client: Client(reply: BudgetsTests.sample(set, "media-check.reply")))
    }

    private static func checkPage(creature: UIImage?, client: Client) throws -> BudgetMediaCheckPage {
        let model = BudgetMediaCheckModel(budgets: try budgets(client), agentID: "example-agent", projectID: "example-project")
        return BudgetMediaCheckPage(model: model, names: names(creature: creature))
    }

    private static func names(creature: UIImage? = nil) -> BudgetNames {
        let names = BudgetNames()
        names.agents["example-agent"] = .init(name: "CMO", creature: creature)
        names.staffedProjects["example-project"] = .init(name: "spring-launch", workspace: "Launch team")
        return names
    }

    private static func payload() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: BudgetsTests.sample(set, "status.reply")) as? [String: Any])
    }

    private static func mediaEntries() throws -> [Any] {
        try #require(payload()["media"] as? [Any])
    }

    private static func status(media: Any? = nil, dropping key: String? = nil) throws -> BudgetStatus {
        var object = try payload()
        if let media { object["media"] = media }
        if let key { object.removeValue(forKey: key) }
        return try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func check(editing kinds: [String: Any] = [:], removing kind: String? = nil) throws -> BudgetMediaCheck {
        var object = try #require(JSONSerialization.jsonObject(with: BudgetsTests.sample(set, "media-check.reply")) as? [String: Any])
        var media = try #require(object["media"] as? [String: Any])
        media.merge(kinds) { _, new in new }
        if let kind { media.removeValue(forKey: kind) }
        object["media"] = media
        return try BudgetWire.decode(BudgetMediaCheck.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func checkData(workspace: String) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: BudgetsTests.sample(set, "media-check.reply")) as? [String: Any])
        object["workspace_id"] = workspace
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func budgets(_ client: any ManagementClient) throws -> BudgetsModel {
        let home = BudgetsModel.Computer(key: "home", name: "home-mac", client: client)
        return BudgetsModel(computers: [home], reading: .init(computer: home, status: try status(), events: [], readAt: Date()))
    }

    private struct TimedOut: Error {}

    /// Polls for up to two seconds, then throws so the test stops there.
    private static func settle(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
        throw TimedOut()
    }

    private static func lines(_ reply: BudgetMediaCheck, snapshot: [BudgetMediaRule]) -> (String) -> [String] {
        let words = BudgetMediaPresentation(names: names())
        return { key in
            guard let kind = BudgetMediaPresentation.kinds.first(where: { $0.key == key }) else { return [] }
            return words.kind(kind, check: reply, snapshot: snapshot, agentID: "example-agent", projectID: "example-project").lines
        }
    }

    private static func host(_ page: UIViewController, category: UIContentSizeCategory) async throws -> @MainActor () -> Void {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 4000)
        window.traitOverrides.preferredContentSizeCategory = category
        let hide: @MainActor () -> Void = {
            window.isHidden = true
            previous?.makeKey()
        }
        do {
            try await AppearanceProbe().show(page, in: window)
        } catch {
            hide()
            throw error
        }
        page.view.layoutIfNeeded()
        return hide
    }

    /// Reads the words of a Budgets page hosted over one snapshot.
    private static func hostedTexts(status: BudgetStatus, computer: String = "home-mac") async throws -> [String] {
        let home = BudgetsModel.Computer(key: "home", name: computer, client: Client())
        let model = BudgetsModel(computers: [home], reading: .init(computer: home, status: status, events: [], readAt: Date()))
        let page = BudgetsPage(model: model, names: names(), sceneState: .foregroundInactive, machineIDs: { [:] })
        let hide = try await host(page, category: .large)
        defer { hide() }
        return texts(page.view)
    }

    private static func labels(_ view: UIView) -> [UILabel] {
        if let label = view as? UILabel { return [label] }
        return view.subviews.flatMap { labels($0) }
    }

    private static func buttons(_ view: UIView) -> [UIButton] {
        (view as? UIButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }

    /// Visible words in reading order.
    private static func texts(_ view: UIView) -> [String] {
        let all = labels(view).compactMap { label -> (CGFloat, CGFloat, String)? in
            // A line with a Fonso's creature in it speaks only its words.
            guard let text = label.accessibilityLabel ?? label.text, label.window != nil else { return nil }
            let frame = label.convert(label.bounds, to: nil)
            return (frame.minY, frame.minX, text)
        }
        return all.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map(\.2)
    }

    private actor Client: ManagementClient {
        struct Sent: Sendable {
            let method: String
            let params: [String: String]
        }

        var sent: [Sent] = []
        let reply: Data?
        let errorCode: String?

        init(reply: Data? = nil, errorCode: String? = nil) {
            self.reply = reply
            self.errorCode = errorCode
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            sent.append(Sent(method: method, params: params.compactMapValues { $0 as? String }))
            guard method == FedOperation.spendLimitsMediaCheck.rawValue, let reply else {
                throw ManagementCallError(message: "Not scripted", code: errorCode)
            }
            return reply
        }
    }

    /// Holds each media check until the test answers it, so replies can
    /// arrive in any order.
    private actor HeldClient: ManagementClient {
        private var waiting: [CheckedContinuation<Data, any Error>?] = []
        private(set) var agents: [String] = []
        private var status: Data?

        func setStatus(_ data: Data) { status = data }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == FedOperation.spendLimitsStatus.rawValue, let status { return status }
            guard method == FedOperation.spendLimitsMediaCheck.rawValue else {
                throw ManagementCallError(message: "Not scripted")
            }
            agents.append(params["agent_id"] as? String ?? "")
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        /// Waits up to two seconds for `count` checks to arrive, then throws.
        func waitForRequests(_ count: Int) async throws {
            for _ in 0..<200 {
                if waiting.count >= count { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Only \(waiting.count) of \(count) checks arrived")
            throw TimedOut()
        }

        func answer(_ index: Int, with data: Data) throws {
            guard waiting.indices.contains(index), let held = waiting[index] else {
                Issue.record("No held check \(index)")
                throw TimedOut()
            }
            waiting[index] = nil
            held.resume(returning: data)
        }
    }
}
