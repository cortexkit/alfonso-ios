import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The history that Approvals recorded, read and worded as the page does it.
@MainActor
struct AnswerHistorySampleTests: AsyncPredicateTestWaits {
    private typealias Step = AnswerHistorySampleStep

    private static func steps(_ file: String) throws -> [Step] {
        try AnswerHistorySamples.steps(file)
    }

    private static func step(_ file: String, story: String) throws -> Step {
        try #require(try Self.steps(file).first { $0.story == story })
    }

    /// Decodes a recorded page with the exact `method` and `params` it was recorded with.
    private static func page(_ step: Step) async throws -> AnswerHistoryPage {
        let client = RecordedHistoryReply(step.body)
        let data = try await client.call(method: step.method, params: step.params)
        let method = await client.method, sent = await client.params
        #expect(method == step.method && AnswerHistorySamples.sameJSON(sent, step.params))
        return try AnswerHistoryReader.page(from: data)
    }

    /// One line for each entry: who asked, for what, and what was answered from where.
    private static func rows(_ page: AnswerHistoryPage) -> [String] {
        rows(page.entries, names: AnswerHistoryNames(computers: ["studio": "Studio"], agents: page.names, ownFingerprint: nil, ownKind: "iPhone"))
    }

    private static func rows(_ entries: [AnswerHistoryEntry], names: AnswerHistoryNames) -> [String] {
        entries.map { entry in
            [AnswerHistoryWords.asker(entry, names: names), entry.summary, AnswerHistoryWords.answer(entry),
             AnswerHistoryWords.place(.init(computerID: "studio", entry: entry), names: names)]
                .map { $0 ?? "–" }.joined(separator: " | ")
        }
    }

    private static func model(_ client: any ManagementClient, name: String = "Studio") -> AnswerHistoryModel {
        let id = (client as? RecordedHistoryPages)?.computerID ?? "studio"
        return AnswerHistoryModel(computers: [PermissionsComputer(id: id, name: name, client: client)], fleet: PermissionsFleetContext(),
                                  ownKind: "iPhone", sleep: { _ in try await Task.sleep(for: .seconds(60)) }, readFingerprint: { "own" })
    }

    private static func historyWithWords(newerPhrase: Bool = false) async throws -> AnswerHistoryModel {
        var steps = try AnswerHistorySamples.steps("saved-answers", set: "answer-history-words-v1")
        if newerPhrase {
            steps = steps.map { step in
                let body = String(decoding: step.body, as: UTF8.self).replacingOccurrences(of: "history_change_settings_of_several", with: "history_of_a_later_day")
                return .init(story: step.story, route: step.route, method: step.method, paramsData: step.paramsData, clockMs: step.clockMs, body: Data(body.utf8))
            }
        }
        let history = model(RecordedHistoryPages(steps))
        await history.refresh()
        return history
    }

    @Test func aRecordedEntrySpeaksTurkishInTheListAndOnItsPage() async throws {
        let history = try await Self.historyWithWords()
        let list = AnswerHistoryList(history, now: .distantPast, languages: ["tr-TR"], creature: { _ in nil })
        let row = try #require(list.days.flatMap(\.rows).first { $0.located.entry.id == "el_orchard_11" })
        #expect(row.title == "2 kayıtlı gizli bilgiyi kullanmak" && row.answer == "Kısmen izin verildi")
        #expect(row.titleLanguage == "tr" && row.answerLanguage == "tr" && row.tone == .grant)
        #expect(row.located.entry.summary == "Use 2 saved secrets")
        let page = AnswerHistoryText(row.located, names: history.names, languages: ["tr"])
        #expect(page.title.text == row.title && page.prompt == nil)
        #expect(page.details.first?.label.text == "orchard" && page.details.first?.label.language == nil)
        #expect(page.details.first?.value.text == "Yalnızca şuraya gönderilir: example.com")
        #expect(page.refused.first?.value.text == "Yalnızca şuraya gönderilir: garden.example.com")
    }

    @Test func anEntryWithANewerPhraseKeepsAllItsEnglish() async throws {
        let history = try await Self.historyWithWords(newerPhrase: true)
        let list = AnswerHistoryList(history, now: .distantPast, languages: ["tr"], creature: { _ in nil })
        let row = try #require(list.days.flatMap(\.rows).first { $0.located.entry.id == "el_orchard_14" })
        #expect(row.title == "Change settings of Orchard, Garden" && row.answer == "Allowed")
        #expect(row.titleLanguage == "en" && row.answerLanguage == "en")
    }

    // MARK: Story inventory

    /// Every story of all six files, from the sample set's README.
    @Test func everyStoryOfEveryFileIsListed() throws {
        #expect(try Self.steps("pages").map(\.story) == ["first page", "next page", "last page", "answered by a Fonso", "one agent"])
        #expect(try Self.steps("members").map(\.story) == ["rarer members", "found by a Fonso it was for"])
        #expect(try Self.steps("removed").map(\.story) == [
            "a declined question", "removed on this computer", "removed on all computers", "a removed \"Don't allow\"", "the removals",
        ])
        #expect(try Self.steps("deleted").map(\.story) == ["a declined check", "deleted", "the list after deleting"])
        #expect(try Self.steps("empty").map(\.story) == ["nothing answered yet"])
        #expect(try Self.steps("refusals").map(\.story) == Array(repeating: "a wrong parameter", count: 6)
                + Array(repeating: "not an app of the person", count: 4))
    }

    // MARK: given.json

    /// A permission given without a question, and a "Don't allow" taken back.
    /// Nobody asked for either, so a row says only whom it's about. The Catalog
    /// doesn't know on which device the person was, so nothing is said of it.
    @Test func givenPermissionsAndLiftedDenialsAreWorded() async throws {
        let step = try #require(try AnswerHistorySamples.steps("given", set: "answer-history-v1")
            .first { $0.method == "consent.history" })
        let page = try await Self.page(step)
        #expect(Self.rows(page) == [
            "– | Took back a \"Don't allow\" on all computers · Every Fonso · Garden Mail | Allowed again | Zoe's phone",
            "For Marble | Gmail: read. For Marble, on Studio. | Always allowed | Zoe's phone",
            "For Cedar | Took back 2 \"Don't allow\" rules on all computers · Cedar · Gmail | Allowed again | Zoe's phone",
            "For Cedar | Took back a \"Don't allow\" on all computers · Cedar · Gmail | Allowed again | Zoe's phone",
            "For Marble | mail-1: read. For Marble, on Studio. | Always allowed | Zoe's phone",
            "For Cedar and Marble | 2 permissions for 2 Fonsos, on Studio. | Always allowed | –",
            "For Cedar | Gmail: read. For Cedar, on Studio. | Always allowed | Alfonso on Studio",
        ])
        #expect(page.entries.map { AnswerHistoryWords.tone($0) } == [.neutral, .grant, .neutral, .neutral, .grant, .grant, .grant])
    }

    // MARK: Permissions that something else took away

    /// Switching a plugin off, removing a tool server or keeping fewer choices of an ability takes permissions away, each press as one entry
    /// however many they were.
    @Test(arguments: [
        ("plugin-off", "Cedar | Revoked · Cedar may use Mail | Revoked | –", 4),
        ("ability-reduced", "Alder | Revoked · Calendar: Work and Home | Revoked | Another device", 4),
        ("denial-removed", "Cedar | Removed a \"Don't allow\" · Mail to example.test | Removed | –", 4),
        ("without-by", "Birch | Revoked · Birch may use Maps | Revoked | –", 4),
        ("server-removed", "For Cedar, Birch, and Alder | Revoked · Cedar may use Map tool 1 · and 69 more | Revoked | –", 68),
    ])
    func removalsBySomethingElseAreWorded(file: String, row: String, facts: Int) throws {
        let url = SignedSample.fixtures.appendingPathComponent("history-removals-v1/\(file).json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let history = try #require(sample["history"] as? [String: Any])
        let page = try AnswerHistoryReader.page(from: FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: #require(history["reply"])), method: FedOperation.consentHistory.rawValue))
        let names = AnswerHistoryNames(computers: ["studio": "Studio"], agents: ["agent-cedar": "Cedar", "agent-birch": "Birch", "agent-alder": "Alder"],
                                       ownFingerprint: nil, ownKind: "iPhone")
        #expect(Self.rows(page.entries, names: names) == [row])
        #expect(page.entries.map(\.details.count) == [facts])
        #expect(page.entries.map { AnswerHistoryWords.tone($0) } == [.neutral])
    }

    /// A permission that was revoked says "Revoked"; only a "Don't allow" that was taken away says "Removed".
    @Test func aRevokedPermissionAndARemovedDenialAreToldApart() async throws {
        let step = try #require(try AnswerHistorySamples.steps("removed", set: "answer-history-v1")
            .first { $0.story == "the removals" })
        #expect(try await Self.rows(Self.page(step)).map { $0.components(separatedBy: " | ").dropFirst().prefix(2).joined(separator: " | ") } == [
            "Removed a \"Don't allow\" · Sending email to example.test | Removed",
            "Revoked · use weather-key on api.weather.example/v1 | Revoked",
            "Revoked · Send email from this account | Revoked",
        ])
    }

    // MARK: pages.json

    @Test func thePagesReadToTheirEnd() async throws {
        let steps = try Self.steps("pages")
        var rows: [String] = [], next: [String?] = []
        for step in steps.prefix(3) {
            let page = try await Self.page(step)
            rows += Self.rows(page)
            next.append(page.nextBefore)
        }
        #expect(rows == [
            "Credential Vault, for Cedar | Secret weather-key, sent only to api.weather.example/v1. For Cedar, on 2 computers. | Not allowed | Zoe's phone",
            "Quick session | Run: rm -r old-plans | Not allowed | Zoe's phone",
            "Marble | Change /Users/zoe/garden/plan.md | Always allowed | Alfonso on Studio",
            "Laptop · Marble | Change the planting board | Allowed once | Alfonso on Studio",
            "Cedar | Use 2 saved secrets | Allowed in part | Zoe's phone",
            "Cedar | Send email with Gmail | Allowed once | Zoe's phone",
            "Birch | Open the garden forum? | Not allowed | Alfonso on Studio",
            "Cedar’s worker “Water the beds” | Run a command outside the sandbox | Allowed once | Zoe's phone",
            "Cedar | Open your seed orders? | Allowed once | Zoe's phone",
        ])
        #expect(next == ["h1.1799928000000.8", "h1.1799838000000.3", nil])
        #expect(steps[1].params["before"] as? String == next[0] && steps[2].params["before"] as? String == next[1])
    }

    /// The three pages through the real model, as a person scrolling reads them:
    /// newest first, in the order served, each entry once, stopping at the end.
    @Test func theThreePagesRunThroughTheModelNewestFirstWithoutRepeats() async throws {
        let steps = try Self.steps("pages")
        let client = RecordedHistoryPages(Array(steps.prefix(3)))
        let model = Self.model(client)
        await model.refresh()
        #expect(model.answers.map(\.entry.id) == ["el_11", "acc_10", "acc_9", "el_8"])
        #expect(!model.isLoading && !model.isEmpty)

        model.readOn()
        #expect(await eventually { model.answers.count == 8 })
        #expect(model.answers.map(\.entry.id) == ["el_11", "acc_10", "acc_9", "el_8", "el_7", "el_5", "el_4", "el_3"])

        model.readOn()
        #expect(await eventually { model.answers.count == 9 })
        #expect(model.answers.map(\.entry.id) == ["el_11", "acc_10", "acc_9", "el_8", "el_7", "el_5", "el_4", "el_3", "el_1"])
        model.readOn()
        try? await Task.sleep(for: .milliseconds(50))
        let ids = model.answers.map(\.entry.id)
        #expect(ids.count == 9 && Set(ids).count == 9)
        #expect(model.answers.map(\.entry.summary).last == "Open your seed orders?")
        let requests = await client.requests
        #expect(requests.map(\.before) == [nil, "h1.1799928000000.8", "h1.1799838000000.3"] as [String?])
        #expect(requests.allSatisfy { $0.method == FedOperation.consentHistory.rawValue && $0.answeredBy == "person" && $0.agentID == nil })
        #expect(requests.allSatisfy { $0.limit == AnswerHistoryTimeline.pageSize })
        let first = try #require(model.answers.first?.entry)
        #expect(AnswerHistoryWords.asker(first, names: model.names) == "Credential Vault, for Cedar")
        #expect(!model.isEmpty && model.absences.isEmpty && model.unreachable == nil)
    }

    @Test func aFonsosAnswersSayWhose() async throws {
        let step = try Self.step("pages", story: "answered by a Fonso")
        let fonsoPage = try await Self.page(step)
        #expect(Self.rows(fonsoPage) == [
            "Cedar’s worker “Water the beds” | Change /Users/zoe/taxes | Not allowed | by Cedar",
            "Cedar’s worker “Water the beds” | Read /Users/zoe/garden/beds.csv | Allowed once | by Cedar",
        ])
        // The Fonso filter through the real model asks `answered_by: fonso` and reads both.
        let client = RecordedHistoryPages([step])
        let model = Self.model(client)
        await model.choose(.fonsos)
        #expect(model.answers.map(\.entry.id) == ["acc_6", "acc_2"] && !model.isLoading)
        #expect(Self.rows(model.answers.map(\.entry), names: model.names) == [
            "Cedar’s worker “Water the beds” | Change /Users/zoe/taxes | Not allowed | by Cedar",
            "Cedar’s worker “Water the beds” | Read /Users/zoe/garden/beds.csv | Allowed once | by Cedar",
        ])
        #expect(await client.requests.map(\.answeredBy) == ["fonso"])
    }

    /// `one agent`, asked of the model as well as read from its recorded page.
    @Test func oneAgentRunsThroughTheModel() async throws {
        let step = try Self.step("pages", story: "one agent")
        #expect(step.route == "computer" && step.params["agent_id"] as? String == "agent-marble")
        let page = try await Self.page(step)
        #expect(Self.rows(page) == ["Marble | Change /Users/zoe/garden/plan.md | Always allowed | Alfonso on Studio"])

        let client = RecordedHistoryPages([step])
        let model = Self.model(client)
        await model.choose(fonsoID: "agent-marble")
        #expect(model.answers.map(\.entry.id) == ["acc_9"])
        #expect(Self.rows(model.answers.map(\.entry), names: model.names) == ["Marble | Change /Users/zoe/garden/plan.md | Always allowed | Alfonso on Studio"])
    }

    /// Typed `answerHistory` sends the filters and cursor a step records, for
    /// every recorded `consent.history` step whose parameters it can express.
    @Test func typedHistoryCallsSendTheRecordedParameters() async throws {
        var count = 0
        for file in ["pages", "members", "removed", "deleted", "empty"] {
            for step in try Self.steps(file) where step.method == FedOperation.consentHistory.rawValue {
                if step.params["limit"] != nil, PermissionsReplyParser.integer(step.params["limit"]) == nil { continue }
                let client = RecordedHistoryReply(step.body)
                let expectedLimit = step.params["limit"] as? Int ?? AnswerHistoryTimeline.pageSize
                let page = try await client.answerHistory(
                    answeredBy: step.params["answered_by"] as? String, agentID: step.params["agent_id"] as? String,
                    before: step.params["before"] as? String, limit: expectedLimit)
                let method = await client.method, sent = await client.params
                let expected = step.params.merging(["limit": expectedLimit]) { _, new in new }
                let paramsMatch = method == step.method && AnswerHistorySamples.sameJSON(sent, expected)
                #expect(paramsMatch, "\(file): \(step.story)")
                #expect(!page.entries.isEmpty || step.story == "nothing answered yet")
                count += 1
            }
        }
        #expect(count == 10, "pages 5 + members 2 + removed 1 + deleted 1 + empty 1")
    }

    @Test func whatWasAllowedInPartSaysBothParts() async throws {
        let step = try Self.step("pages", story: "next page")
        let entry = try #require(try await Self.page(step).entries.first)
        #expect(entry.details.map(\.label) == ["weather-key", "How long"] && entry.refused.map(\.label) == ["seed-shop-key"])
        #expect(entry.choice?.standing == true && entry.answeredBy.verified == nil)
        let last = try await Self.page(Self.step("pages", story: "last page"))
        #expect(last.entries.first?.answeredBy.verified == true)
    }

    /// Quick sessions, a Fonso on another computer, code facts, device kinds and
    /// standing permissions as recorded on the three pages.
    @Test func membersOfThePagesDecode() async throws {
        let first = try await Self.page(Self.step("pages", story: "first page"))
        let names = AnswerHistoryNames(computers: ["studio": "Studio"], agents: first.names, ownKind: "iPhone")
        let vault = try #require(first.entries.first { $0.id == "el_11" })
        #expect(vault.about == ["agent-cedar"] && AnswerHistoryWords.asker(vault, names: names) == "Credential Vault, for Cedar")
        #expect(vault.answeredBy.deviceKind == "phone")

        let quick = try #require(first.entries.first { $0.kind == "tool_permission" && $0.subject?.quickSession == true })
        #expect(quick.subject?.label == "Quick session" && quick.subject?.agentID == nil && quick.subject?.headAgentID == nil)
        #expect(AnswerHistoryWords.asker(quick, names: names) == "Quick session" && AnswerHistoryWords.fonso(quick, names: names) == nil)
        #expect(quick.shownFonsoID == nil)
        #expect(quick.facts.first { $0.label == "Command" }?.code == true)
        #expect(quick.facts.filter { $0.label != "Command" }.allSatisfy { !$0.code })

        let task = try #require(first.entries.first { $0.summary == "Change /Users/zoe/garden/plan.md" })
        #expect(task.choice?.standing == true && task.answeredBy.deviceKind == nil)

        let federated = try #require(first.entries.first { $0.subject?.federated == true })
        #expect(federated.subject?.label == "Laptop · Marble" && AnswerHistoryWords.asker(federated, names: names) == "Laptop · Marble")
        #expect(AnswerHistoryWords.fonso(federated, names: names) == nil && federated.shownFonsoID == nil)
        #expect(federated.catalogPackageID == nil)

        let worker = try #require(try await Self.page(Self.step("pages", story: "next page")).entries.first { $0.kind == "sandbox_escape" })
        #expect(worker.details.first { $0.label == "Command" }?.code == true)
        #expect(worker.details.filter { $0.label != "Command" }.allSatisfy { !$0.code })
    }

    // MARK: members.json

    @Test func rarerMembersDecode() async throws {
        let page = try await Self.page(Self.step("members", story: "rarer members"))
        #expect(page.entries.map(\.summary) == [
            "2 permissions for 2 Fonsos, on 2 computers.", "Send an email", "Install Garden Planner", "Publish the garden plan?", "Open the weather page?",
        ])
        #expect(page.nextBefore == nil)
        let names = AnswerHistoryNames(computers: ["studio": "Studio"], agents: page.names, ownKind: "iPhone")

        let two = page.entries[0]
        #expect(two.about == ["agent-cedar", "agent-marble"] && AnswerHistoryWords.asker(two, names: names) == "Credential Vault, for Cedar and Marble")
        #expect(two.shownFonsoID == "agent-cedar" && two.details.count == 3)

        let mail = page.entries[1]
        #expect(mail.catalogPackageID == "@example/plugin-mail" && mail.target?.kind == "app" && mail.target?.label == "Mail")
        #expect(mail.picked.isEmpty)

        let install = page.entries[2]
        #expect(install.picked == ["Garden beds", "Garden Club"] && install.catalogPackageID == nil)

        let publish = page.entries[3]
        #expect(publish.shortened && publish.facts.count == 12 && publish.facts.allSatisfy { $0.value.hasSuffix("…") })

        let weather = page.entries[4]
        #expect(weather.answeredBy.deviceRemoved && weather.answeredBy.deviceKind == "phone")
        #expect(AnswerHistoryWords.place(.init(computerID: "studio", entry: weather), names: names) == "Zoe's old phone (removed)")
    }

    @Test func foundByAFonsoItWasForRunsThroughTheModel() async throws {
        let step = try Self.step("members", story: "found by a Fonso it was for")
        let page = try await Self.page(step)
        let names = AnswerHistoryNames(computers: ["studio": "Studio"], agents: page.names, ownKind: "iPhone")
        let entry = try #require(page.entries.first)
        #expect(page.entries.count == 1 && AnswerHistoryWords.asker(entry, names: names) == "Credential Vault, for Cedar and Marble")

        let client = RecordedHistoryPages([step])
        let model = Self.model(client)
        await model.choose(fonsoID: "agent-marble")
        #expect(model.answers.map(\.entry.id) == [entry.id])
        #expect(AnswerHistoryWords.asker(model.answers[0].entry, names: model.names) == "Credential Vault, for Cedar and Marble")
    }

    // MARK: removed.json

    @Test func removalStoriesReplayTheirOutcomesAndEntries() async throws {
        let steps = try Self.steps("removed")
        var revokeCount = 0
        for step in steps where step.method == FedOperation.permissionsRevoke.rawValue {
            revokeCount += 1
            let client = RecordedHistoryReply(step.body)
            let data = try await client.call(method: step.method, params: step.params)
            let method = await client.method, sent = await client.params
            #expect(method == "permissions.revoke" && AnswerHistorySamples.sameJSON(sent, step.params))
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let items = try #require(object["results"] as? [Any])
            #expect(items.count == 1)
            let itemData = try JSONSerialization.data(withJSONObject: try #require(items.first))
            let outcome = try PermissionsReplyParser.revokeOutcome(from: itemData)
            switch step.story {
            case "a declined question":
                #expect(outcome == .refused(code: "operator_confirmation_declined") && !outcome.isPending)
            case "removed on this computer", "a removed \"Don't allow\"":
                #expect(outcome == .revoked)
            case "removed on all computers":
                #expect(outcome == PermissionRevokeOutcome.pending(message: nil) && outcome.isPending)
            default:
                Issue.record("unexpected revoke story \(step.story)")
            }
        }

        #expect(revokeCount == 4)
        let removals = try #require(steps.first { $0.story == "the removals" })
        #expect(removals.method == "consent.history")
        let page = try await Self.page(removals)
        #expect(page.entries.map(\.kind) == ["permission_removed", "permission_removed", "permission_removed"])
        #expect(page.entries.map(\.summary) == [
            "Removed a \"Don't allow\" · Sending email to example.test",
            "Revoked · use weather-key on api.weather.example/v1",
            "Revoked · Send email from this account",
        ])
        // Three successful revokes left three entries; the declined one left none.
        #expect(page.entries.map(\.answeredAtMs) == [steps[3].clockMs, steps[2].clockMs, steps[1].clockMs])
        #expect(page.entries.map(\.answeredBy.verified) == [true, nil, nil] as [Bool?])
        for entry in page.entries {
            #expect(entry.title == entry.summary && entry.prompt == nil && entry.facts.isEmpty && entry.details.count == 4)
            let answer = entry.id == page.entries.first?.id ? "Removed" : "Revoked"
            #expect(entry.choice?.answer == answer && entry.choice?.effect == "remove" && entry.choice?.standing == false)
            #expect(AnswerHistoryWords.answer(entry) == answer && AnswerHistoryWords.tone(entry) == .neutral && !AnswerHistoryWords.isRefusal(entry))
        }
        #expect(Self.rows(page) == [
            "Laptop · Marble | Removed a \"Don't allow\" · Sending email to example.test | Removed | Zoe's phone",
            "Cedar | Revoked · use weather-key on api.weather.example/v1 | Revoked | Zoe's phone",
            "Cedar | Revoked · Send email from this account | Revoked | Zoe's phone",
        ])
    }

    @Test func removalsRunThroughTheModelAndIntoRows() async throws {
        let step = try Self.step("removed", story: "the removals")
        let client = RecordedHistoryPages([step])
        let model = Self.model(client)
        await model.refresh()
        #expect(model.answers.count == 3 && !model.isEmpty)
        let list = AnswerHistoryList(model, now: Date(timeIntervalSince1970: 1_800_000_000), creature: { _ in nil })
        let rows = list.days.flatMap(\.rows)
        #expect(rows.map(\.title) == model.answers.map(\.entry.summary))
        #expect(rows.map(\.answer) == ["Removed", "Revoked", "Revoked"])
        #expect(rows.allSatisfy { $0.tone == .neutral && $0.opens && $0.place == "Zoe's phone" })
        #expect(rows.map(\.asker) == ["Laptop · Marble", "Cedar", "Cedar"])
    }

    // MARK: deleted.json and empty.json

    @Test func deletingStoriesReplay() async throws {
        let steps = try Self.steps("deleted")
        #expect(steps[0].method == FedOperation.consentHistoryDelete.rawValue && steps[0].params.isEmpty)
        // Without userPresence the computer refuses before deleting; with it, it deletes.
        await #expect { try await RecordedHistoryReply(steps[0].body).call(method: steps[0].method, params: steps[0].params) } throws: {
            $0.managementCode == "elicitation_presence_required"
        }
        let done = RecordedHistoryReply(steps[1].body)
        #expect(try await done.deleteAnswerHistory() == .deleted)
        let doneParams = await done.params
        #expect(AnswerHistorySamples.sameJSON(doneParams, steps[1].params))
        await #expect { try await RecordedHistoryReply(steps[0].body).deleteAnswerHistory() } throws: {
            (($0 as? ManagementTrackedCallError)?.underlying ?? $0).managementCode == "elicitation_presence_required"
        }
        #expect(steps[1].replyBodyHasDeletedCount(), "the recorded reply says 11 entries were deleted")

        let after = try await Self.page(steps[2])
        let entry = try #require(after.entries.first)
        #expect(after.entries.count == 1 && after.nextBefore == nil && entry.kind == "history_deleted")
        #expect(entry.summary == "History deleted" && entry.title == "History deleted" && entry.prompt == nil)
        #expect(AnswerHistoryWords.asker(entry, names: .init(agents: [:])) == nil)
        #expect(AnswerHistoryWords.answer(entry) == "Deleted" && entry.choice?.effect == "delete")
        #expect(AnswerHistoryWords.tone(entry) == .neutral && !AnswerHistoryWords.isRefusal(entry))
        #expect(AnswerHistoryWords.place(.init(computerID: "studio", entry: entry), names: .init(computers: ["studio": "Studio"], ownKind: "iPhone")) == "Zoe's phone")
        #expect(entry.shownFonsoID == nil && !entry.opensPage)
        #expect(Self.rows(after) == ["– | History deleted | Deleted | Zoe's phone"])

        let client = RecordedHistoryPages([steps[2]])
        let model = Self.model(client)
        await model.refresh()
        #expect(model.answers.count == 1 && !model.isEmpty)
        let row = try #require(AnswerHistoryList(model, now: Date(timeIntervalSince1970: 1_800_003_000), creature: { _ in nil }).days.first?.rows.first)
        #expect(row.title == "History deleted" && row.asker == nil && row.answer == "Deleted" && row.tone == .neutral)
        #expect(row.place == "Zoe's phone" && row.creature == nil && !row.opens)
    }

    @Test func nothingAnsweredYetIsAnEmptyListInTheModel() async throws {
        let step = try Self.step("empty", story: "nothing answered yet")
        #expect(try await Self.page(step) == .init(entries: [], nextBefore: nil, names: [:]))
        let client = RecordedHistoryPages([step])
        let model = Self.model(client)
        await model.refresh()
        #expect(model.answers.isEmpty && model.isEmpty && !model.isLoading && model.absences.isEmpty && model.unreachable == nil)
    }

    // MARK: Refusals, parameters and unknown members

    @Test func refusalsAreToldByTheirCode() async throws {
        let all = try Self.steps("refusals")
        #expect(all.count == 10)
        for step in all {
            #expect(step.method == "consent.history")
            let code = step.story == "a wrong parameter" ? "elicitation_invalid_request" : "elicitation_operator_required"
            await #expect("\(step.story): \(step.route) \(step.params)") { try await Self.page(step) } throws: {
                $0.managementCode == code
            }
        }
        let routes = all.filter { $0.story == "not an app of the person" }.map(\.route)
        #expect(routes == ["simulator", "module", "orchestrator", "local_program"])
    }

    @Test func typedHistoryCallsPassEveryTypedRefusalParameterThrough() async throws {
        for step in try Self.steps("refusals") where step.story == "a wrong parameter" {
            if let limit = step.params["limit"], !(limit is Int) {
                // `"limit": "50"` is a string here, so only the raw call above sends it.
                #expect(step.params["limit"] as? String == "50")
                continue
            }
            let client = RecordedHistoryReply(step.body)
            let limit = step.params["limit"] as? Int ?? AnswerHistoryTimeline.pageSize
            await #expect { try await client.answerHistory(
                answeredBy: step.params["answered_by"] as? String, agentID: step.params["agent_id"] as? String,
                before: step.params["before"] as? String, limit: limit) } throws: {
                $0.managementCode == "elicitation_invalid_request"
            }
            let sent = await client.params
            let expected = step.params.merging(["limit": limit]) { _, new in new }
            #expect(AnswerHistorySamples.sameJSON(sent, expected), "\(step.params)")
        }
    }

    /// An id in place of a name never shows, also when nobody knows the Fonso any more.
    @Test func anIdIsNoName() async throws {
        let page = try await Self.page(Self.step("pages", story: "one agent"))
        let nobody = AnswerHistoryPage(entries: page.entries, nextBefore: nil, names: [:])
        #expect(Self.rows(nobody).allSatisfy { $0.hasPrefix("A Fonso | ") } && !nobody.entries.isEmpty)
    }

    /// A list of permissions is filed by the vault, so its row says for whom.
    @Test(arguments: [(["cedar"], "Credential Vault, for Cedar"), (["cedar", "marble"], "Credential Vault, for Cedar and Marble"),
                      (["cedar", "marble", "gone"], "Credential Vault, for Cedar, Marble, and a Fonso"),
                      (["cedar", "marble", "a", "b", "c"], "Credential Vault, for Cedar, Marble, and 3 more")])
    func aRowSaysWhomItWasAbout(about: [String], asker: String) throws {
        let row: [String: Any] = ["id": "el_1", "answeredAtMs": 1, "summary": "Allow this access?", "subject": ["label": "Credential Vault"],
                                  "about": about]
        let entry = try #require(AnswerHistoryReader.entry(row))
        let names = AnswerHistoryNames(agents: ["cedar": "Cedar", "marble": "Marble"])
        #expect(AnswerHistoryWords.asker(entry, names: names) == asker && entry.shownFonsoID == "cedar")
    }

    /// A federated label is never traded for one of our Fonsos' names, even when an id or `about` points at one.
    @Test func federatedAndQuickSessionNeverUseOurFonsos() throws {
        let names = AnswerHistoryNames(agents: ["cedar": "Cedar", "marble": "Marble"])
        let federatedRow: [String: Any] = [
            "id": "f1", "answeredAtMs": 1, "kind": "consent", "summary": "Move a card", "subject": [
                "label": "Laptop · Marble", "agentId": "cedar", "headAgentId": "cedar",
                "federated": ["peer_name": "Laptop", "remote_claim": ["agent_id": "marble", "kind": "agent"]],
            ],
            "about": ["cedar"], "choice": ["label": "Allow once", "answer": "Allowed once", "effect": "grant", "standing": true],
        ]
        let federated = try #require(AnswerHistoryReader.entry(federatedRow))
        #expect(federated.subject?.federated == true)
        #expect(AnswerHistoryWords.asker(federated, names: names) == "Laptop · Marble")
        #expect(AnswerHistoryWords.fonso(federated, names: names) == nil && federated.shownFonsoID == nil)

        let quickRow: [String: Any] = [
            "id": "q1", "answeredAtMs": 2, "kind": "tool_permission", "summary": "Run: ls", "title": "Session permission",
            "subject": ["label": "Quick session", "quickSession": true, "aNewMember": "ignored"],
            "choice": ["label": "Don't allow", "answer": "Not allowed", "effect": "decline"],
        ]
        let quick = try #require(AnswerHistoryReader.entry(quickRow))
        #expect(AnswerHistoryWords.asker(quick, names: names) == "Quick session" && AnswerHistoryWords.fonso(quick, names: names) == nil)
        #expect(quick.shownFonsoID == nil)
    }

    /// Unknown kinds, effects, device kinds and extra members keep the entry and its own words.
    @Test func unknownValuesKeepTheirEntryAndWords() throws {
        let reply = #"""
        {"entries": [{"id": "u1", "answeredAtMs": 10, "kind": "future_kind", "summary": "Served summary", "futureMember": {"x": 1},
                       "choice": {"label": "Do it", "answer": "Served answer", "effect": "brand_new_effect", "unknown": true},
                       "answeredBy": {"kind": "future_answerer", "deviceName": "Hallway panel", "deviceKind": "panel", "extra": 3},
                       "target": {"id": "plain-name", "kind": "future_target", "unknown": 1},
                       "details": [{"label": "Value", "value": "kept", "code": false, "extra": []}]}],
          "names": {}, "futureTop": "ignored"}
        """#
        let page = try AnswerHistoryReader.page(from: Data(reply.utf8))
        let entry = try #require(page.entries.first)
        #expect(page.entries.count == 1 && entry.kind == "future_kind" && entry.title == "Served summary")
        #expect(AnswerHistoryWords.answer(entry) == "Served answer" && !AnswerHistoryWords.isRefusal(entry))
        #expect(AnswerHistoryWords.tone(entry) == .neutral)
        #expect(entry.answeredBy.kind == .other && entry.answeredBy.deviceKind == "panel" && entry.answeredBy.deviceName == "Hallway panel")
        #expect(entry.catalogPackageID == nil && entry.details.first?.value == "kept" && entry.details.first?.code == false)
        #expect(entry.opensPage)
    }
}

private extension AnswerHistorySampleStep {
    func replyBodyHasDeletedCount() -> Bool {
        guard let outer = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let result = outer["result"] as? [String: Any] else { return false }
        return result["deleted"] as? Int == 11
    }
}
