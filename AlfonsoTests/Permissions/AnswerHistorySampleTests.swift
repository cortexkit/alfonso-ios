import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A few full paths from the pinned computer replies through the transport and the shared projection.
@MainActor
struct AnswerHistorySampleTests: AsyncPredicateTestWaits {
    private let says = PermissionSays(now: Date(timeIntervalSince1970: 1_800_000_000))

    private func text(_ reading: HistoryRules.Reading) -> String { says.history(reading).map(\.text).joined(separator: "\n") }

    private func loaded(_ body: Data, languages: [String] = ["en"], fonsos: [HistoryRules.Fonso] = []) throws -> HistoryRules {
        let rules = try HistoryRules(start: .init(languages: languages, device: .iPhone, check: .screenLock))
        _ = try rules.handle(.computers(computers: [.init(key: "studio", name: "Studio", keepsHistory: true)], now: 0))
        _ = try rules.handle(.fonsos(fonsos: fonsos))
        let turn = try rules.handle(.open(about: nil, now: 0))
        let read = try #require(turn.asks.first)
        _ = try rules.handle(.heard(id: read.id, end: .answer(body: body), now: 1))
        return rules
    }

    private func answer(_ key: String, from rules: HistoryRules) throws -> HistoryRules.Answer {
        _ = try rules.handle(.openAnswer(row: key))
        return try #require(try rules.answer(now: 1))
    }

    private func savedAnswers(newerPhrase: Bool = false) throws -> HistoryRules {
        let steps = try AnswerHistorySamples.steps("saved-answers", set: "answer-history-words-v1")
        let step = try #require(steps.first { $0.method == "consent.history" })
        let body = if newerPhrase {
            Data(String(decoding: step.body, as: UTF8.self).replacingOccurrences(of: "history_change_settings_of_several", with: "history_of_a_later_day").utf8)
        } else { step.body }
        return try loaded(FedManagementClient.decodeReply(body: body, method: step.method), languages: ["tr"])
    }

    @Test func aRecordedEntrySpeaksTurkishInTheListAndOnItsPage() throws {
        let rules = try savedAnswers()
        let history = try #require(try rules.page(now: 1))
        let row = try #require(history.rows.first { text($0.title) == "2 kayıtlı gizli bilgiyi kullanmak" })
        #expect(text(row.answer) == "Kısmen izin verildi")
        #expect(says.history(row.title).first?.language == "tr" && says.history(row.answer).first?.language == "tr")
        let answer = try answer(row.key, from: rules)
        #expect(text(answer.title) == text(row.title))
        #expect(answer.details.first?.reading.map(text) == "Yalnızca şuraya gönderilir: example.com")
        #expect(answer.refused.first?.reading.map(text) == "Yalnızca şuraya gönderilir: garden.example.com")
    }

    /// What a card warned of can still be read after it was answered, before its other facts.
    @Test func aWarningStandsFirstInItsEntry() throws {
        let step = try #require(AnswerHistorySamples.steps("warned", set: "answer-history-words-v1.2-pretag").first)
        let rules = try loaded(FedManagementClient.decodeReply(body: step.body, method: step.method))
        let row = try #require(try rules.page(now: 1)?.rows.first)
        let facts = try answer(row.key, from: rules).facts
        #expect(facts.map { $0.label.map(text) } == ["Warning", "Site"])
        #expect(facts.map { $0.filed.map(\.parts) } == [[[.words(text: "You removed this plan before.")]], [[.words(text: "example.com")]]])
    }

    @Test func anEntryWithANewerPhraseKeepsAllItsEnglish() throws {
        let rules = try savedAnswers(newerPhrase: true)
        let history = try #require(try rules.page(now: 1))
        let row = try #require(history.rows.first { text($0.title) == "Change settings of Orchard, Garden" })
        #expect(text(row.answer) == "Allowed")
        #expect(says.history(row.title).first?.language == "en" && says.history(row.answer).first?.language == "en")
    }

    /// What a person switches on or off on another page stands in the history as well, also when one press did both. A kind that the shared
    /// rules don't know yet keeps the words of its computer.
    @Test(arguments: ["history-given-v1", "history-removals-v1"])
    func whatIsGivenAndTakenOnAPageStandsInTheHistory(_ set: String) throws {
        let folder = TestFolders.fixtures.appendingPathComponent(set)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        var count = 0
        for file in files {
            let sample = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            let reply = ((sample?["history"] as? [String: Any])?["reply"] as? [String: Any])?["result"] as? [String: Any]
            guard let reply, let entries = reply["entries"] as? [[String: Any]] else { continue }
            let rules = try loaded(JSONSerialization.data(withJSONObject: reply))
            let rows = try #require(try rules.page(now: 1)).rows, name = file.lastPathComponent
            #expect(rows.count == entries.count, "\(name)")
            // The shared rules write the same words, but not always with the same quotation marks.
            func plain(_ words: String) -> String {
                words.replacing("“", with: "\"").replacing("”", with: "\"").replacing("’", with: "'")
            }
            #expect(Set(rows.map { plain(text($0.title)) }) == Set(entries.compactMap { ($0["summary"] as? String).map(plain) }), "\(name)")
            for row in rows {
                let answer = try answer(row.key, from: rules)
                #expect(!answer.details.isEmpty && !text(answer.answer).isEmpty, "\(name)")
                count += 1
            }
        }
        #expect(count >= 7)
    }

    @Test func recordedPagesReadToTheEndWithTheirCursorsAndFilters() async throws {
        let steps = try AnswerHistorySamples.steps("pages")
        let computer = RecordedHistoryPages(Array(steps.prefix(3))), clock = HistoryTestClock()
        let driver = HistoryDriver(computers: [.init(id: "studio", name: "Studio")], hands: AppHistoryHands(client: { _ in computer }),
                                   now: clock.now, sleep: clock.sleep, languages: ["en"])
        driver.follow([.init(id: "studio", name: "Studio", client: computer)], fingerprint: { nil })
        driver.open()
        try #require(await eventually { driver.page()?.more == .can })
        #expect(driver.page()?.rows.count == 4)
        driver.more()
        try #require(await eventually { driver.page()?.rows.count == 8 })
        driver.more()
        try #require(await eventually { driver.page()?.rows.count == 9 })
        let titles = HistoryFixture.titles(driver)
        #expect(titles.count == 9 && titles.last == "Open your seed orders?")
        #expect(Set(driver.page()?.rows.map(\.key) ?? []).count == 9)
        let requests = await computer.requests
        #expect(requests.map(\.before) == [nil, "h1.1799928000000.8", "h1.1799838000000.3"] as [String?])
        #expect(requests.allSatisfy { $0.method == "consent.history" && $0.answeredBy == "person" && $0.agentID == nil && $0.limit == 50 })
    }

    @Test func theTransportKeepsEveryRecordedMemberAndRefusalCode() async throws {
        let steps = try ["pages", "members", "removed", "deleted", "empty", "refusals"].flatMap { try AnswerHistorySamples.steps($0) }
        for step in steps where step.method == "consent.history" {
            let client = RecordedHistoryReply(step.body)
            let end = await RuleManagement.read(client, method: step.method, params: String(decoding: step.paramsData, as: UTF8.self))
            let sent = await client.params
            #expect(AnswerHistorySamples.sameJSON(sent, step.params), "\(step.story)")
            switch step.story {
            case "a wrong parameter": #expect(end == .refused(code: "elicitation_invalid_request"))
            case "not an app of the person": #expect(end == .refused(code: "elicitation_operator_required"))
            default:
                guard case .answer = end else { Issue.record("no answer to \(step.story)"); continue }
            }
        }
    }

    @Test func aRemoteOrQuickSessionIsNeverPresentedAsALocalFonso() throws {
        let subject: [String: any Sendable] = ["label": "Orchard · Marble", "agentId": "cedar", "headAgentId": "cedar",
                                             "federated": ["peer_name": "Orchard", "remote_claim": ["agent_id": "marble", "kind": "agent"]] as [String: any Sendable]]
        let quick: [String: any Sendable] = ["label": "Quick session", "quickSession": true, "agentId": "cedar"]
        let choice: [String: any Sendable] = ["answer": "Always allowed", "effect": "grant", "standing": true]
        let entries = [subject, quick].enumerated().map { index, subject in
            AnswerHistoryComputer.entry("test-\(index)", at: Int64(9 - index), extra: ["subject": subject, "about": ["cedar"], "choice": choice])
        }
        let rules = try loaded(JSONSerialization.data(withJSONObject: ["entries": entries]), fonsos: [.init(id: "cedar", name: "Cedar", on: "studio")])
        let rows = try #require(try rules.page(now: 1)).rows
        #expect(rows.map { $0.asker.first.map(text) } == ["Orchard · Marble", "Quick session"])
        for row in rows {
            let answer = try answer(row.key, from: rules)
            // Neither of them is Cedar. A standing permission that Cedar holds is still Cedar's.
            #expect(row.fonso == nil && answer.fonso == nil)
            #expect(answer.permissions.map(\.fonso) == ["cedar"])
        }
    }

    @Test func unknownMembersKeepTheEntryAndItsOwnWords() throws {
        let reply = #"""
        {"entries":[{"id":"u1","answeredAtMs":10,"kind":"future_kind","summary":"Served summary","futureMember":{"x":1},
          "choice":{"label":"Do it","answer":"Served answer","effect":"brand_new_effect"},
          "answeredBy":{"kind":"future_answerer","deviceName":"Hallway panel","deviceKind":"panel"},
          "details":[{"label":"Value","value":"kept","code":false,"extra":[]}]}],"names":{},"futureTop":"ignored"}
        """#
        let rules = try loaded(Data(reply.utf8))
        let row = try #require(try rules.page(now: 1)?.rows.first)
        #expect(text(row.title) == "Served summary" && text(row.answer) == "Served answer" && !row.refusal)
        let answer = try answer(row.key, from: rules)
        #expect(answer.details.first?.filed.first?.parts == [.words(text: "kept")])
        #expect(answer.permissions.isEmpty)
    }
}
