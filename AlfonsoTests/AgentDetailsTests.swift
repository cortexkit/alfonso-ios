import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Prefrontal's `agent.details` samples (tag `agent-details-vectors-v1.20` in the
/// public prefrontal repository),
/// captured from its real request path and copied here byte for byte: an
/// agent's delegated work with and without a registered session, its closed
/// asks across two pages, and the refusal a device that isn't a paired phone
/// gets.
@MainActor
struct AgentDetailsSampleTests {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/agent-details-v1")

    private static let digests = [
        "README.md": "a835ae645c289c1b5ff9987262d315a2a1fc7a902b40833daf003570d17fa38d",
        "SHA256SUMS": "371297044bd72832d4340ceed5b119d6e56696a18c78342f4a914494e1a61614",
        "broca-work.json": "5da388943afef3ed598db7975a7e006eaa66ce82d9e65ae42ad44c277ff46274",
        "closed-asks-first.json": "aafc932d46eddbe5e2409850a97d7c5dd1c2388e9954b4f85a602a239236dc81",
        "closed-asks-next.json": "e2c742a31dbf1ed7bba0b8da24487b2386f5d2fd9ef5e09f727c591ef8349021",
        "consult-work.json": "36a8801eaa18d0652b22215fb3d515d10332f64296bfb57a0051f019537e4504",
        "delegation-tree.json": "5bd2456bbf2a1f2919b18567d577016aca7011ec6bfef08c0e153fa83c4df5b9",
        "no-session-work.json": "72d9e5cd9e5b72c9e0e8adb84cce8a4f086942d8c41bb37e31d947ff3ccbc174",
        "omit-prompt.json": "03e1b00f7e5f7a044e746d9b607e8a46db4b15c645ec5ed1c6b07824fdd99d56",
        "paused-consults-and-campaigns.json": "1544c06e4640c8b3caa7b26a0f8a4cb89e73e98c1f2f0c7ac0660e3c7bdbee59",
        "paused-work.json": "c6132ac2bf436736ad66a752f47bc3b806b38e454f9416a8b4b80591b09b473f",
        "project-report.json": "19fc0e9d105ff7fd0bf95646ab36f6b6e2bc7915c0a7cc55408ab5f52a6470ab",
        "refused-non-operator.json": "819a71ffffa6a65fa237875efe5d2b4dc092393fab35291da4043ec6e36fee71",
        "refused-unknown-kind.json": "b3a4620ac3643174346d257d8f6beb8064a06389be57626bd66e1a9aea221c29",
        "refused-work-filter.json": "521ba990de9d26cdf6fc1b675f071a3f13aab0452f46b8cf8b08ecb4311a137a",
        "reporting-tree.json": "75a4ad077a4f26fdc26818af068075b961990167e0a8830b485833a77043f35a",
        "revived-running-work.json": "211c453e2a52633d5d24b60d858446ade51c4aae3fcdca372c92b927e4c8e876",
        "run-state-answer.json": "57370f8c2415b6acbeb417b4048f334fbe5cdc616f4c0a6f05692552ace99a78",
        "run-state-research.json": "99c3a83283477ae14904bbc030146a0c029349b5e574f79865ceb0e85b8b8d10",
        "run-state-running.json": "75efb6114319ffb2f78495f035f5dae1ca40764b474612d62ca457f366d121ec",
        "running-first-page.json": "04b55912998a46681592ad6d415d96eba704c31057e74aed63f8a2727e2164f4",
        "running-masons-page.json": "4d58319f4de6550500fd85a610a50f13048e1b80368b1bbb12f5b4ba6156be50",
        "running-work.json": "efd681035316ff8bf3a27667e1252bff4e5e71bfdc7089e73837ab4bd7e6717b",
        "sidekick-lane-executions.json": "71605562836d028fae8b2aa3dae05b697662c7aa070469fef4655bb40bff19b2",
        "slice-with-parent-off-page.json": "98fb95ff7f7a39b5a48ca7ef5df25e906eb4dc39c81031eca3f41a8b48859279",
        "spend-limit-no-card.json": "6304f7521563818417dc0482f29490e432d779a9bd51a1b6b2aad4dd41b0bed4",
        "spend-limit-with-card.json": "b2a6604e922d726e8e884ea75cd6fcda0a77bfe3f08e87d3db35a35866adad7b",
        "timeline-first.json": "ae9b19e341d69715e676b4d7f415f1df0c88086dc8d639b86baca44412a4c8eb",
        "timeline-next.json": "68f29330482be416f76ef2864b11e8bea0534006260518e70366530a47959000",
        "workspace-head.json": "967ab84ceb44f404d28590f7ea425a84b8134c8b600ae6bc7b31500fd6affdf5",
        "workspace-report.json": "03fa71eeb75227464980605fcb32ed63a0f5febc40ad9fef08d3f2cc85050167",
    ]

    /// A sample's served result, as the phone's client hands it to the
    /// decoder.
    static func result(_ name: String) throws -> Data {
        let sample = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("\(name).json"))) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try #require(reply["result"]))
    }

    static func page(_ name: String) throws -> AgentDetailsPage {
        try JSONDecoder().decode(AgentDetailsPage.self, from: result(name))
    }

    @Test func aFailedHireHasTheSameReasonInAgentDetails() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try JSONSerialization.data(withJSONObject: [
            "timeline": ["events": []], "purpose": "Triage new GitHub issues for this project.",
            "supervisorAgentId": "agent_00000002", "status": ChatStartSamples.failed,
        ]))
        let page = try await computer.agentDetails(agentId: "agent_5f00000000000002")
        #expect(page.chatStartStatus?.state == .failed)
        #expect(page.chatStartStatus?.text == ChatStartSamples.failedText)
        #expect(page.supervisorAgentId == "agent_00000002")
    }

    @Test func sidekickTitlesUseTheFirstTask() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("sidekick-lane-executions"))
        let page = try await computer.agentDetails(agentId: "agent_aaaaaaaa")
        #expect(page.work.first { $0.id == "sk_lane_single" }?.title == "Comment review: staged changes")
        #expect(page.running?.first { $0.id == "sk_lane_single" }?.title == "Comment review: staged changes")
    }

    static func refusal(_ name: String) throws -> ManagementCallError {
        let sample = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("\(name).json"))) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return ManagementCallError(message: try #require(reply["message"] as? String), isPermanent: true,
                                   code: try #require(reply["code"] as? String))
    }

    @Test func theSamplesMatchThePinnedDigests() throws {
        for (name, pinned) in Self.digests {
            let data = try Data(contentsOf: Self.directory.appendingPathComponent(name))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == pinned, "\(name) changed")
        }
        let held = try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)
        #expect(Set(held) == Set(Self.digests.keys), "the sample folder holds a file the pins don't name")
    }

    /// A project report that includes a start folder still decodes its project and runner head.
    @Test func projectReportWithStartFolderStillDecodes() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("project-report"))
        let page = try await computer.agentDetails(agentId: "agent_00000005")
        #expect(page.project?.id == "project-reef")
        #expect(page.project?.roots == ["/work/hire-app/project"])
        #expect(page.runnerHead != nil)
    }

    /// The first work page counts what is running now per kind, apart from
    /// what is merely unfinished: a queued launch, an unstarted slice and a
    /// verify step are active but not running. The Work tab's count and the
    /// chips' numbers come from the running counts.
    @Test func runningCountsDriveTheBadgeAndTheChips() throws {
        let page = try Self.page("running-work")
        let running = try #require(page.runningCounts)
        #expect(running == ["mason": 2, "sidekick": 1, "spec_campaign": 1])
        #expect(page.running?.count == 4, "the running list and its counts disagree")
        #expect(AgentHistoryPresentation.runningTotal(counts: running, loaded: page.work) == 4)
        #expect(AgentHistoryPresentation.chipCount(kind: "mason", counts: running) == "2")
        #expect(AgentHistoryPresentation.chipCount(kind: "consult", counts: running) == nil,
                "a kind with nothing running showed a number")
        #expect(AgentHistoryPresentation.chipCount(kind: AgentHistoryPreferences.allKinds, counts: running) == nil)
        // Without prefrontal's count, the running rows the phone holds stand in.
        #expect(AgentHistoryPresentation.runningTotal(counts: nil, loaded: page.work)
                == page.work.filter(AgentHistoryPresentation.isRunning).count)
        #expect(AgentHistoryPresentation.chipCount(kind: "mason", counts: nil) == nil)
        #expect(AgentHistoryPresentation.runningTotal(counts: [:], loaded: page.work) == 0,
                "an empty count read as unknown")
    }

    /// Twenty newer, finished sidekicks fill the first page, so three of the
    /// four running items aren't on it; prefrontal's `running` list still puts
    /// every one at the top of the Work tab, once, and the list below leaves
    /// them out.
    @Test func everyRunningItemShowsOnceAtTheTopWhateverThePageHolds() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("running-first-page"))
        let page = try await computer.agentDetails(agentId: "agent_dddddddd")
        let running = try #require(page.running)
        let runningIDs = ["sk_d_live", "wi_bg_d_running_2", "wi_bg_d_running_1", "wi_bg_d_running_0"]
        #expect(running.map(\.id) == runningIDs)
        #expect(running[1].title == "Wire the details page" && running[1].prompt == "Wire the details page")
        #expect(running[1].model == "fixture/worker" && running[1].startedAtMs == 302)
        #expect(page.runningCounts == ["mason": 3, "sidekick": 1])
        #expect(!page.work.contains { $0.id.hasPrefix("wi_bg_d_running") },
                "the sample's page holds a running Mason, so it can't show one missing from the page")

        let sections = AgentHistoryPresentation.workSections(
            loaded: page.work, running: page.running, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.running.map(\.id) == runningIDs)
        #expect(sections.finished.count == 19)
        #expect(!sections.finished.contains { runningIDs.contains($0.id) }, "a running item also showed in the list")
        let everyID = (sections.running + sections.finished).map(\.id)
        #expect(everyID.count == Set(everyID).count, "an item showed twice")
    }

    /// A chosen kind's first page brings its own running list; prefrontal's
    /// running counts stay unfiltered.
    @Test func aKindFilterKeepsItsOwnRunningList() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("running-masons-page"))
        let page = try await computer.agentDetails(agentId: "agent_dddddddd", kinds: ["mason"])
        let masons = ["wi_bg_d_running_2", "wi_bg_d_running_1", "wi_bg_d_running_0"]
        #expect(page.running?.map(\.id) == masons)
        #expect(page.runningCounts == ["mason": 3, "sidekick": 1])
        let sections = AgentHistoryPresentation.workSections(loaded: page.work, running: page.running, kind: "mason")
        #expect(sections.running.map(\.id) == masons)
        #expect(sections.finished.isEmpty, "the page's running Masons also showed in the list")

        // An All list held while the Mason chip's own page is on its way
        // shows only its Masons on top.
        let all = try Self.page("running-first-page")
        let preview = AgentHistoryPresentation.workSections(loaded: [], running: all.running, kind: "mason")
        #expect(preview.running.map(\.id) == masons)
    }

    /// A first page from a prefrontal older than the running list: the loaded rows
    /// that are running go on top and the rest below, as before.
    @Test func aFirstPageWithoutARunningListSplitsTheLoadedRows() throws {
        var fields = try #require(try JSONSerialization.jsonObject(
            with: Self.result("running-first-page")) as? [String: Any])
        fields["running"] = nil
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(page.running == nil, "an absent list decoded as a value")
        let sections = AgentHistoryPresentation.workSections(
            loaded: page.work, running: page.running, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.running.map(\.id) == ["sk_d_live"])
        #expect(sections.finished.map(\.id) == page.work.filter { !AgentHistoryPresentation.isRunning($0) }.map(\.id))
        #expect(sections.finished.count == 19)
    }

    @Test func theSamplesDecodeAsServed() throws {
        let broca = try Self.page("broca-work")
        #expect(broca.work.map(\.kind) == ["mason", "sidekick", "mason", "consult", "spec_campaign"])
        #expect(broca.work[0].session == .init(runner: "broca", session: "alfonso:session-bg_broca", harness: "broca"))
        #expect(broca.work[2].session == nil, "a worker without a registration receipt gained a session")
        #expect(broca.work[1].endedAtMs == 350)
        #expect(broca.work[3].model == nil, "an unknown model decoded as a value")
        #expect(broca.closedAsks.map(\.outcome) == ["answered", "answered", "dismissed", "expired"])
        #expect(broca.closedAsks.map(\.answer) == ["Use the smaller design", "Ship it", nil, nil])
        #expect(broca.workCursor == nil && broca.asksCursor == nil, "a complete page named a next page")

        let first = try Self.page("closed-asks-first")
        #expect(first.closedAsks.map(\.askId) == ["ask_text", "ask_answered"])
        #expect(first.asksCursor != nil && first.workCursor != nil)
        let next = try Self.page("closed-asks-next")
        #expect(next.closedAsks.map(\.askId) == ["ask_dismissed", "ask_expired"])
        #expect(next.asksCursor == nil, "the last page of closed asks named a next page")

        let foreign = try Self.page("no-session-work")
        #expect(foreign.work.map(\.id) == ["wi_bg_foreign"])
        #expect(foreign.work[0].session == nil)
    }

    @Test func everySuccessSampleUsesTheProductionRead() async throws {
        let computer = HistoryComputer()
        for name in ["broca-work", "consult-work", "no-session-work", "closed-asks-first",
                     "closed-asks-next", "timeline-first", "timeline-next", "running-work",
                     "running-first-page", "running-masons-page", "paused-work",
                     "paused-consults-and-campaigns", "omit-prompt"] {
            await computer.serveResult(try Self.result(name))
            let page = try await computer.agentDetails(agentId: "agent_aaaaaaaa")
            #expect(page == (try Self.page(name)), "\(name) did not survive the client decoder")
        }
        let consult = try Self.page("consult-work")
        #expect(consult.work.map(\.kind) == ["consult"])
        #expect(consult.workCounts == ["mason": 2, "sidekick": 1, "consult": 1, "spec_campaign": 1])
        #expect(try Self.page("closed-asks-next").workCounts == consult.workCounts,
                "continuing asks still reads work's first page and includes its counts")
    }

    /// A work list read with `omit: ["prompt"]` carries no brief on its rows, and the
    /// person still sees every row's title and the same sections and counts.
    @Test func workListsWithoutPromptsKeepTheirTitlesAndSections() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("omit-prompt"))
        let page = try await computer.agentDetails(agentId: "agent_aaaaaaaa")
        let full = try Self.page("paused-work")
        #expect(page.work.map(\.id) == full.work.map(\.id))
        #expect(page.running?.map(\.id) == full.running?.map(\.id))
        #expect(page.paused?.map(\.id) == full.paused?.map(\.id))
        #expect(page.workCounts == full.workCounts && page.runningCounts == full.runningCounts
                && page.pausedCounts == full.pausedCounts)
        let rows = page.work + (page.running ?? []) + (page.paused ?? [])
        #expect(rows.count == 9 && rows.allSatisfy { $0.prompt == nil })
        for row in rows {
            #expect(!AgentHistoryPresentation.title(of: row).isEmpty)
            #expect(AgentHistoryPresentation.prompt(of: row) == nil)
        }
        #expect(page.work.map { AgentHistoryPresentation.title(of: $0) } == full.work.map { AgentHistoryPresentation.title(of: $0) })
    }

    @Test func workEntryModelsReadTheVariantSeparately() async throws {
        let computer = HistoryComputer()
        await computer.serveResult(try Self.result("broca-work"))
        let page = try await computer.agentDetails(agentId: "agent_aaaaaaaa")

        let broca = try #require(page.work.first { $0.id == "wi_bg_broca" })
        #expect(broca.model == "fixture/accounts/fireworks/models/deepseek-v3")
        #expect(broca.variant == "high")
        let deepseek = try #require(AgentHistoryPresentation.modelName(broca))
        #expect(deepseek == .init(provider: "Fixture", model: "Deepseek V3", variant: "high"))
        #expect(deepseek.chip == "Deepseek V3 · high")

        let native = try #require(page.work.first { $0.id == "wi_bg_native" })
        #expect(native.model == "fixture/worker")
        #expect(native.variant == nil)
        let worker = try #require(AgentHistoryPresentation.modelName(native))
        #expect(worker == .init(provider: "Fixture", model: "Worker", variant: nil))
        #expect(worker.chip == "Worker")
    }

    @Test func timelineEntriesDecodeTheirStoredFields() throws {
        let page = try Self.page("timeline-first")
        #expect(page.timeline.events.map(\.id) == ["b11.0", "b10.0", "b9.0", "b8.0", "b7.0",
                                                   "b6.0", "b5.0", "b4.0", "b3.0", "b2.0"])
        #expect(page.timeline.nextCursor != nil)
        let events = page.timeline.events
        guard case let .status(status) = events[0].content,
              case let .lane(added) = events[1].content,
              case let .lane(retired) = events[2].content,
              case let .item(reopened) = events[3].content,
              case let .item(removed) = events[4].content,
              case let .item(waitChanged) = events[5].content,
              case let .item(blocked) = events[6].content,
              case let .item(done) = events[7].content,
              case let .item(itemAdded) = events[8].content else {
            Issue.record("a known timeline row decoded as another kind")
            return
        }
        #expect(status.text == "Starting the next release" && status.state == "working")
        #expect(events[0].atMs == 1_699_999_999_800 && events[0].atMs == events[1].atMs)
        #expect(added.change == "added" && added.itemCount == 0 && added.laneId == "ln_0000000000000004")
        #expect(retired.change == "retired" && retired.itemCount == nil && retired.laneTitle == "App delivery")
        #expect(reopened.change == "state" && reopened.from == "done" && reopened.to == "active")
        #expect(reopened.itemId == "it_0000000000000002" && reopened.itemText == "Ship the app")
        #expect(removed.change == "removed" && removed.from == nil && removed.to == nil)
        #expect(waitChanged.from == "blocked" && waitChanged.to == "blocked")
        #expect(waitChanged.wait == .init(on: "external", ref: "external:second review"))
        #expect(blocked.from == "active" && blocked.to == "blocked")
        #expect(blocked.wait == .init(on: "external", ref: "external:first review"))
        #expect(done.to == "done" && done.wait == nil)
        #expect(itemAdded.change == "added" && itemAdded.from == nil && itemAdded.to == nil)
        let next = try Self.page("timeline-next")
        #expect(next.timeline.events.count == 1 && next.timeline.nextCursor == nil)
        guard case let .status(old) = next.timeline.events[0].content else {
            Issue.record("the pre-deploy status was lost")
            return
        }
        #expect(!old.text.isEmpty)
        #expect(next.timeline.events[0].atMs < events.last!.atMs)
    }

    @Test func pausedWorkUsesItsOwnSectionCensusAndLiveSession() async throws {
        let client = WorkTreeSampleClient([try WorkTreeTests.agentReply("paused-work")])
        let page = try await client.agentDetails(agentId: "fixture")
        let entry = try #require(page.paused?.first)
        #expect(entry.status == "paused")
        #expect(entry.pausedAtMs == 700)
        #expect(entry.pausedReason == "Review the routing switch before continuing")
        #expect(entry.session == .init(runner: "broca", session: "alfonso:session-bg_broca", harness: "broca"))
        #expect(page.pausedCounts == ["mason": 1])
        #expect(AgentHistoryPresentation.opening(of: entry, running: true).title == "Open live transcript")
        let sections = AgentHistoryPresentation.workSections(
            loaded: page.work, running: page.running, paused: page.paused, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.paused.map(\.id) == ["wi_bg_broca"])
        #expect(!sections.running.contains { $0.id == entry.id })
        #expect(!sections.finished.contains { $0.id == entry.id })
        #expect(AgentHistoryPresentation.pausedCount(counts: page.pausedCounts, loaded: sections.paused,
                                                    kind: AgentHistoryPreferences.allKinds) == 1)
        #expect(AgentHistoryPresentation.pausedCount(counts: ["mason": 9, "future_kind": 2], loaded: sections.paused,
                                                    kind: AgentHistoryPreferences.allKinds) == 11)
        #expect(AgentHistoryPresentation.pausedCount(counts: ["mason": 9], loaded: sections.paused, kind: "mason") == 9)
        #expect(AgentHistoryPresentation.pausedCount(counts: [:], loaded: sections.paused, kind: "mason") == 0)
        let filtered = AgentHistoryPresentation.workSections(loaded: page.work, running: page.running,
                                                             paused: page.paused, kind: "consult")
        #expect(filtered.paused.isEmpty)
        #expect(filtered.running.allSatisfy { $0.kind == "consult" })
        let fallback = AgentHistoryPresentation.workSections(loaded: [entry], running: nil,
                                                             kind: AgentHistoryPreferences.allKinds)
        #expect(fallback.paused == [entry] && fallback.running.isEmpty && fallback.finished.isEmpty)
    }

    @Test func pausedWordingAndReasonNeverImplyRunning() throws {
        let page = try Self.page("paused-work")
        var entry = try #require(page.paused?.first)
        let now = Date(timeIntervalSince1970: 600.7)
        #expect(AgentHistoryPresentation.status(entry.status) == "Paused")
        #expect(AgentHistoryPresentation.pausedLine(entry, now: now) == "Paused · 10m ago")
        #expect(AgentHistoryPresentation.pausedReason(entry) == "Review the routing switch before continuing")
        #expect(AgentHistoryPresentation.tone(of: entry) == .paused)
        #expect(AgentHistoryPresentation.toneSymbol(.paused) == "pause.fill")
        // Older prefrontal instances omit cumulative pause time and keep the untimed paused display.
        entry.pausedTotalMs = nil
        #expect(AgentHistoryPresentation.duration(of: entry, now: now) == nil)
        #expect(AgentHistoryPresentation.duration(of: entry, now: now.addingTimeInterval(3_600)) == nil)
        entry.pausedAtMs = nil
        entry.pausedReason = ""
        #expect(AgentHistoryPresentation.pausedLine(entry, now: now) == "Paused")
        #expect(AgentHistoryPresentation.pausedReason(entry) == nil)
        let campaign = WorkTreeTests.entry("campaign", kind: "spec_campaign", status: "paused")
        #expect(AgentHistoryPresentation.opening(of: campaign, running: true).title == "Show how it ran")
    }

    @Test func nestedExecutionPauseFieldsAndUnknownStatesSurviveProductionDecoding() async throws {
        let body = Data(#"{"result":{"work":[{"kind":"future_kind","id":"w","title":"Work","status":"future_status","executions":[{"runner":"broca","session":"s","rawSession":"raw","runIds":[],"state":"paused","pausedAtMs":700,"pausedReason":"Owner review"},{"runner":"broca","rawSession":"future","runIds":[],"state":"future_state"}]}],"pausedCounts":{"future_kind":2},"timeline":{"events":[]}}}"#.utf8)
        let reply = try FedManagementClient.decodeReply(body: body, method: FedOperation.agentDetails.rawValue)
        let client = WorkTreeSampleClient([reply])
        let page = try await client.agentDetails(agentId: "fixture")
        let row = try #require(page.work.first)
        #expect(row.kind == "future_kind" && row.status == "future_status")
        #expect(page.pausedCounts == ["future_kind": 2])
        #expect(row.executions?.first?.state == "paused")
        #expect(row.executions?.first?.pausedAtMs == 700)
        #expect(row.executions?.first?.pausedReason == "Owner review")
        #expect(row.executions?.last?.state == "future_state")
    }

    @Test func unknownTimelineKindsChangesAndStatesDoNotFailThePage() throws {
        let data = Data(#"""
        {"work":[{"kind":"future_work","id":"w","title":"future","status":"future_status"}],
         "closedAsks":[],"workCounts":{"future_work":7},"futureField":true,
         "statusHistory":"not decoded",
         "timeline":{"events":[
           {"kind":"future","id":"9.0","atMs":9,"newField":{}},
           {"kind":"lane","change":"future_change","id":"8.0","atMs":8},
           {"kind":"item","change":"future_change","id":"7.0","atMs":7},
           {"kind":"status","id":"6.0","atMs":6,"text":"Hi","state":"future_state","extra":1},
           {"kind":"item","id":"5.0","atMs":5,"laneId":"l","laneTitle":"L","itemId":"i",
            "itemText":"I","change":"state","from":"future_from","to":"future_to"}]}}
        """#.utf8)
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: data)
        #expect(page.work[0].kind == "future_work" && page.work[0].status == "future_status")
        #expect(page.workCounts == ["future_work": 7])
        #expect(page.timeline.events[0].content == .unknown(kind: "future", change: nil))
        #expect(page.timeline.events[1].content == .unknown(kind: "lane", change: "future_change"))
        #expect(page.timeline.events[2].content == .unknown(kind: "item", change: "future_change"))
        #expect(page.timeline.events[3].content == .status(.init(text: "Hi", state: "future_state")))
        guard case let .item(item) = page.timeline.events[4].content else {
            Issue.record("an unknown state hid a known item change")
            return
        }
        #expect(item.from == "future_from" && item.to == "future_to")
    }

    @Test func bothWorkFilterRefusalsSurfaceTheirCode() async throws {
        for name in ["refused-unknown-kind", "refused-work-filter"] {
            let computer = HistoryComputer()
            await computer.refuse(with: try Self.refusal(name))
            do {
                _ = try await computer.agentDetails(agentId: "a", kinds: ["athena"])
                Issue.record("\(name) was swallowed")
            } catch let error as ManagementCallError {
                #expect(error.code == "invalid_request")
            }
            let model = AgentDetailsModel(agentID: "a", client: computer)
            await model.setWorkKinds(["athena"])
            #expect(model.phase != .unavailable && model.lastReadFailed)
            #expect(model.lastReadErrorCode == "invalid_request")
        }
    }

    @Test func theKindSetAndAllCursorsReachTheWire() async throws {
        let computer = HistoryComputer()
        _ = try await computer.agentDetails(agentId: "a", workCursor: "w", asksCursor: "a",
                                           timelineCursor: "t", kinds: ["sidekick", "mason"], limit: 1)
        let params = try #require(await computer.calls.last)
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ckios-x",
                                                     callerDirectory: "/tmp/x", method: "agent.details")
        let object = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        #expect(Set(object.keys) == ["agentId", "limit", "kinds", "workCursor", "asksCursor", "timelineCursor"])
        #expect(object["kinds"] as? [String] == ["mason", "sidekick"])
        #expect(object["workCursor"] as? String == "w" && object["asksCursor"] as? String == "a")
        #expect(object["timelineCursor"] as? String == "t" && object["limit"] as? Int == 1)
    }

    /// A device that isn't a paired phone is refused, and the page then shows
    /// none of the sections rather than a failure it can't fix.
    @Test func theRefusalOfANonPhoneHidesTheSections() async throws {
        let sample = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.directory.appendingPathComponent("refused-non-operator.json")))
            as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        let refusal = ManagementCallError(
            message: try #require(reply["message"] as? String), isPermanent: true,
            code: reply["code"] as? String)
        let computer = HistoryComputer()
        await computer.refuse(with: refusal)
        let model = AgentDetailsModel(agentID: "agent_aaaaaaaa", client: computer)
        await model.refresh()
        #expect(model.phase == .unavailable)
        #expect(!model.lastReadFailed, "a refusal that can't be fixed read as a failed refresh")
    }

    /// The request goes out as prefrontal documents it: the agent and the page
    /// size, a cursor only when continuing a list, and none of the identity
    /// fields other calls carry.
    @Test func theRequestCarriesOnlyItsDocumentedFields() throws {
        let params = try FedManagementClient.wireParams(
            ["agentId": "agent_a", "limit": 20, "workCursor": "c1"], harness: "ck-app",
            sessionID: "ckios-x", callerDirectory: "/tmp/x", method: FedOperation.agentDetails.rawValue)
        let object = try #require(try JSONSerialization.jsonObject(with: params.jsonData()) as? [String: Any])
        #expect(Set(object.keys) == ["agentId", "limit", "workCursor"])
    }
}

/// How an agent's details page reads its history: only while it shows,
/// keeping older pages across refreshes, and never mixing two computers.
@MainActor
struct AgentDetailsModelTests: TwentyYieldTestScheduling {
    @Test func timelinePagesMergeByIDAndRefreshKeepsOlderEntries() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "agent_aaaaaaaa", client: computer)
        await computer.serveResult(try AgentDetailsSampleTests.result("timeline-first"))
        await model.refresh()
        let firstIDs = ["b11.0", "b10.0", "b9.0", "b8.0", "b7.0", "b6.0", "b5.0", "b4.0", "b3.0", "b2.0"]
        #expect(model.timeline.map(\.id) == firstIDs)
        let cursor = try #require(model.timelineCursor)

        // A continuation can overlap held entries; identity, not timestamp,
        // decides whether a row is already present.
        var next = try #require(try JSONSerialization.jsonObject(
            with: AgentDetailsSampleTests.result("timeline-next")) as? [String: Any])
        var timeline = try #require(next["timeline"] as? [String: Any])
        var events = try #require(timeline["events"] as? [[String: Any]])
        let olderID = try #require(events[0]["id"] as? String)
        events.insert(["kind": "status", "id": firstIDs[0], "atMs": 1_699_999_999_800, "text": "Already held"], at: 0)
        timeline["events"] = events
        next["timeline"] = timeline
        await computer.serveResult(try JSONSerialization.data(withJSONObject: next))
        await model.loadMoreTimeline()
        #expect(model.timeline.map(\.id) == firstIDs + [olderID])
        #expect(model.timelineCursor == nil && !model.loadingMoreTimeline)
        #expect(await computer.calls.last?["timelineCursor"] as? String == cursor)
        #expect(await computer.calls.last?["workCursor"] == nil)
        #expect(await computer.calls.last?["asksCursor"] == nil)

        await computer.serveResult(try AgentDetailsSampleTests.result("timeline-first"))
        await model.refresh()
        #expect(model.timeline.map(\.id) == firstIDs + [olderID])
        #expect(model.timelineCursor == nil, "refresh must not move an exhausted continuation back to page one")
        #expect(await computer.calls.last?["timelineCursor"] == nil)
        #expect(model.timeline.first?.content == .status(.init(text: "Starting the next release", state: "working")))
        let count = await computer.calls.count
        await model.loadMoreTimeline()
        #expect(await computer.calls.count == count)
    }

    @Test func changingKindsResetsTheCursorBeforeReadingTheFirstPage() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("old")], workCursor: "old-cursor"))
        await model.setWorkKinds(["mason", "sidekick"])
        await model.loadMoreWork()
        #expect(await computer.calls.last?["kinds"] as? [String] == ["mason", "sidekick"])
        #expect(await computer.calls.last?["workCursor"] as? String == "old-cursor")

        await computer.serveResult(try AgentDetailsSampleTests.result("consult-work"))
        await computer.hold()
        let switchKinds = Task { await model.setWorkKinds(["consult"]) }
        await until { await computer.calls.count == 3 }
        #expect(model.workKinds == ["consult"] && model.work.isEmpty)
        #expect(model.workCursor == nil, "the old filter's cursor stayed usable while its replacement was loading")
        #expect(await computer.calls.last?["workCursor"] == nil)
        #expect(await computer.calls.last?["kinds"] as? [String] == ["consult"])
        await computer.release()
        await switchKinds.value
        #expect(model.work.map(\.id) == ["ct_athena"], "the old filter's rows survived the switch")
        #expect(model.workCursor == nil)
        let calls = await computer.calls.count
        await model.setWorkKinds(Set(["consult"]))
        #expect(await computer.calls.count == calls, "an unchanged set restarted pagination")

        await computer.serve(AgentDetailsPage(work: [try Self.entry("all")], workCursor: "all-cursor"))
        await model.setWorkKinds(nil)
        #expect(model.workKinds == nil && model.work.map(\.id) == ["all"])
        #expect(model.workCursor == "all-cursor")
        let allRequest = try #require(await computer.calls.last)
        #expect(allRequest["kinds"] == nil && allRequest["workCursor"] == nil)
    }

    @Test func aReplyForThePreviousKindSetCannotRefillTheWorkList() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("old")], workCursor: "old-cursor"))
        await model.refresh()
        await computer.hold()
        let oldPage = Task { await model.loadMoreWork() }
        await until { await computer.calls.count == 2 }
        await computer.serveResult(try AgentDetailsSampleTests.result("consult-work"))
        let newFilter = Task { await model.setWorkKinds(["consult"]) }
        await until { await computer.calls.count == 3 }
        await computer.release()
        await oldPage.value
        await newFilter.value
        #expect(model.work.map(\.id) == ["ct_athena"] && model.workCursor == nil)
        #expect(!model.loadingMoreWork)
    }

    /// Choosing a chip shows the entries already held of that kind at once,
    /// marked as still reading, and the kind's own first page then replaces
    /// them, so an entry of that kind prefrontal no longer serves doesn't linger.
    @Test func aChosenKindShowsItsHeldEntriesUntilItsFirstPageArrives() async throws {
        func entry(_ kind: String, _ id: String) throws -> AgentWorkEntry {
            try JSONDecoder().decode(AgentWorkEntry.self, from: JSONSerialization.data(
                withJSONObject: ["kind": kind, "id": id, "title": id, "status": "done"]))
        }
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try entry("sidekick", "s1"), try entry("consult", "c-held"),
                                                     try entry("mason", "m1")]))
        await model.refresh()
        #expect(!model.switchingWorkKinds)

        await computer.serve(AgentDetailsPage(work: [try entry("consult", "c-new")]))
        await computer.hold()
        let choose = Task { await model.setWorkKinds(["consult"]) }
        await until { await computer.calls.count == 2 }
        #expect(model.work.map(\.id) == ["c-held"], "the held Athena entry didn't show while its page loaded")
        #expect(model.switchingWorkKinds)
        await computer.release()
        await choose.value
        #expect(model.work.map(\.id) == ["c-new"], "the held preview stayed beside the kind's own first page")
        #expect(!model.switchingWorkKinds)
    }

    /// A failed first page for a chosen kind ends the "still reading" state,
    /// so the tab doesn't spin forever.
    @Test func aFailedFirstPageEndsTheReadingState() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("m1")]))
        await model.refresh()
        await computer.refuse(with: ManagementCallError(message: "offline"))
        await model.setWorkKinds(["consult"])
        #expect(!model.switchingWorkKinds && model.lastReadFailed)
    }

    @Test func workCountsStayWhenLaterWorkPagesOmitThem() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        let counts = ["mason": 2, "sidekick": 1, "consult": 1, "spec_campaign": 1]
        await computer.serveResult(try AgentDetailsSampleTests.result("closed-asks-first"))
        await model.refresh()
        #expect(model.workCounts == counts)
        let next = try AgentDetailsSampleTests.page("closed-asks-next")
        await computer.serve(AgentDetailsPage(work: next.work))
        await model.loadMoreWork()
        #expect(model.workCounts == counts, "a later page's missing counts erased the census")
        await computer.serve(AgentDetailsPage(workCounts: ["mason": 3, "future_kind": 8]))
        await model.refresh()
        #expect(model.workCounts == ["mason": 3, "future_kind": 8], "a new first-page census was ignored")
        await computer.serve(AgentDetailsPage(workCounts: [:]))
        await model.refresh()
        #expect(model.workCounts.isEmpty, "an explicit empty census was mistaken for an omitted one")
    }

    /// Each first page replaces the running list held, a later work page
    /// leaves it alone, and work that finished leaves the top for the list.
    @Test func theNewestFirstPageDecidesWhatRunsAndOlderPagesDoNot() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "agent_dddddddd", client: computer)
        await computer.serveResult(try AgentDetailsSampleTests.result("running-first-page"))
        await model.refresh()
        let runningIDs = ["sk_d_live", "wi_bg_d_running_2", "wi_bg_d_running_1", "wi_bg_d_running_0"]
        #expect(model.running?.map(\.id) == runningIDs)
        #expect(model.workCursor != nil)

        // The older page holds a running Mason too; the list below must not
        // repeat it, and the page must not replace what runs.
        await computer.serve(AgentDetailsPage(work: [try Self.entry("wi_bg_d_running_0", startedAtMs: 300),
                                                     try Self.entry("old", status: "done", endedAtMs: 200)]))
        await model.loadMoreWork()
        #expect(model.running?.map(\.id) == runningIDs, "an older work page changed the running list")
        let sections = AgentHistoryPresentation.workSections(
            loaded: model.work, running: model.running, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.running.map(\.id) == runningIDs)
        #expect(!sections.finished.contains { runningIDs.contains($0.id) })
        #expect(sections.finished.last?.id == "old")

        // The Mason finished: the next read moves it from the top to the list.
        await computer.serve(AgentDetailsPage(
            work: [try Self.entry("wi_bg_d_running_0", status: "done", startedAtMs: 300, endedAtMs: 4_000)],
            running: [try Self.entry("wi_bg_d_running_1", startedAtMs: 301)]))
        await model.refresh()
        #expect(model.running?.map(\.id) == ["wi_bg_d_running_1"])
        let after = AgentHistoryPresentation.workSections(
            loaded: model.work, running: model.running, kind: AgentHistoryPreferences.allKinds)
        #expect(after.running.map(\.id) == ["wi_bg_d_running_1"])
        #expect(after.finished.first { $0.id == "wi_bg_d_running_0" }?.status == "done",
                "the finished Mason didn't join the list")

        // Choosing a kind shows the held running items of that kind at once,
        // then the kind's own first page replaces them.
        await computer.serveResult(try AgentDetailsSampleTests.result("running-masons-page"))
        await computer.hold()
        let choose = Task { await model.setWorkKinds(["mason"]) }
        await until { await computer.calls.count == 4 }
        #expect(model.running?.map(\.id) == ["wi_bg_d_running_1"])
        await computer.release()
        await choose.value
        #expect(model.running?.map(\.id) == ["wi_bg_d_running_2", "wi_bg_d_running_1", "wi_bg_d_running_0"])

        model.setClient(HistoryComputer())
        #expect(model.running == nil, "the running list of the computer the agent left stayed")
    }

    /// A prefrontal that sends no running list leaves the model without one, so
    /// the tab keeps splitting the loaded rows.
    @Test func aCoreWithoutTheRunningListHoldsNone() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1"), try Self.entry("w0", status: "done",
                                                                                         endedAtMs: 2_000)]))
        await model.refresh()
        #expect(model.running == nil)
        let sections = AgentHistoryPresentation.workSections(
            loaded: model.work, running: model.running, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.running.map(\.id) == ["w1"] && sections.finished.map(\.id) == ["w0"])
    }

    @Test func pausedListsAndCountsPersistOnlyUntilTheNextFirstPage() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "fixture", client: computer)
        var first = try #require(JSONSerialization.jsonObject(
            with: AgentDetailsSampleTests.result("paused-work")) as? [String: Any])
        first["workCursor"] = "older"
        await computer.serveResult(try JSONSerialization.data(withJSONObject: first))
        await model.refresh()
        #expect(model.paused?.map(\.id) == ["wi_bg_broca"])
        #expect(model.pausedCounts == ["mason": 1])
        #expect(model.entry(id: "wi_bg_broca")?.pausedReason == "Review the routing switch before continuing")
        await computer.serveResult(Data(#"{"work":[],"timeline":{"events":[]}}"#.utf8))
        await model.loadMoreWork()
        #expect(model.paused?.map(\.id) == ["wi_bg_broca"])
        #expect(model.pausedCounts == ["mason": 1])
        await computer.serveResult(Data(#"{"work":[],"paused":[],"pausedCounts":{},"timeline":{"events":[]}}"#.utf8))
        await computer.hold()
        let choose = Task { await model.setWorkKinds(["consult"]) }
        await until { await computer.calls.count == 3 }
        #expect(model.paused?.isEmpty == true, "the preview retained a paused row of another kind")
        await computer.release()
        await choose.value
        #expect(model.paused?.isEmpty == true && model.pausedCounts == [:])

        first["work"] = []
        await computer.serveResult(try JSONSerialization.data(withJSONObject: first))
        await model.refresh()
        #expect(model.entry(id: "wi_bg_broca")?.status == "paused", "off-page paused work was not addressable")
        model.setClient(HistoryComputer())
        #expect(model.paused == nil && model.pausedCounts == nil)
    }

    private static func entry(_ id: String, title: String? = nil, status: String = "running",
                              startedAtMs: Int64? = 1_000, endedAtMs: Int64? = nil) throws -> AgentWorkEntry {
        var fields: [String: Any] = ["kind": "mason", "id": id, "title": title ?? id, "status": status]
        if let startedAtMs { fields["startedAtMs"] = startedAtMs }
        if let endedAtMs { fields["endedAtMs"] = endedAtMs }
        return try JSONDecoder().decode(AgentWorkEntry.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// Waits, up to two seconds, for `condition` to hold.
    private func until(_ condition: () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aComputerWithoutTheReadIsNeverCalled() async {
        let computer = HistoryComputer()
        await computer.setOffered(false)
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await model.refresh()
        #expect(model.phase == .unavailable)
        #expect(await computer.calls.isEmpty, "a computer that doesn't offer the read was called")
    }

    /// Reads start when the page shows and the app is active, repeat while
    /// both hold, and stop as soon as either doesn't.
    @Test func readsRunOnlyWhileThePageShowsAndTheAppIsActive() async throws {
        let computer = HistoryComputer()
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1")]))
        let model = AgentDetailsModel(agentID: "a", client: computer)
        let waits = HeldWaits()
        model.sleep = { await waits.wait($0) }

        await drain()
        #expect(await computer.calls.isEmpty, "a page off screen read its history")

        model.setInView(true)
        await until { await waits.durations.count == 1 }
        #expect(await computer.calls.count == 1)
        #expect(model.phase == .read && model.work.map(\.id) == ["w1"])
        #expect(await waits.durations == [AgentDetailsModel.refreshInterval])

        await waits.release()
        await until { await waits.durations.count == 2 }
        #expect(await computer.calls.count == 2, "a page that stayed on screen didn't refresh")

        model.setSceneActive(false)
        await waits.release()
        await drain()
        #expect(await computer.calls.count == 2, "a page in the background kept reading")

        model.setSceneActive(true)
        await until { await waits.durations.count == 3 }
        #expect(await computer.calls.count == 3, "coming back to the app didn't read at once")

        model.setInView(false)
        await waits.release()
        await drain()
        #expect(await computer.calls.count == 3, "a page that left the screen kept reading")
    }

    /// Older pages the reader loaded stay through a refresh: the newest page
    /// goes on top, replacing the entries it carries, and the older cursor
    /// still continues past the oldest entry shown.
    @Test func aRefreshKeepsTheOlderPagesTheReaderLoaded() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w3"), try Self.entry("w2")], workCursor: "after-w2"))
        await model.refresh()
        #expect(model.work.map(\.id) == ["w3", "w2"] && model.workCursor == "after-w2")

        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1", status: "settled", endedAtMs: 2_000)]))
        await model.loadMoreWork()
        #expect(model.work.map(\.id) == ["w3", "w2", "w1"])
        #expect(model.workCursor == nil, "the last page left a cursor")
        let continued = await computer.calls.last?["workCursor"] as? String
        #expect(continued == "after-w2", "loading more didn't continue from the cursor")

        await computer.serve(AgentDetailsPage(
            work: [try Self.entry("w4"), try Self.entry("w3", status: "settled", endedAtMs: 3_000)],
            workCursor: "after-w3"))
        await model.refresh()
        #expect(model.work.map(\.id) == ["w4", "w3", "w2", "w1"], "a refresh dropped the older pages")
        #expect(model.work[1].status == "settled", "the newest page didn't replace the entry it carries")
        #expect(model.workCursor == nil, "a refresh moved the cursor of a list read to its end")
    }

    /// More than a page has happened since the last read: entries between the
    /// two would be missing without a sign.
    @Test func aNewestPageThatDoesNotReachTheHeldOnesReplacesThem() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w2")], workCursor: "after-w2"))
        await model.refresh()
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1")]))
        await model.loadMoreWork()
        #expect(model.work.map(\.id) == ["w2", "w1"])

        await computer.serve(AgentDetailsPage(work: [try Self.entry("w9"), try Self.entry("w8")], workCursor: "after-w8"))
        await model.refresh()
        #expect(model.work.map(\.id) == ["w9", "w8"])
        #expect(model.workCursor == "after-w8", "the entries in between can't be reached")
    }

    /// After an update the computer refuses the cursors it gave before.
    @Test func aRefusedCursorStartsTheListOverOnceAndReadsOn() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w3")], workCursor: "old"))
        await model.refresh()
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w2")], workCursor: "older"))
        await model.loadMoreWork()

        let refusal = ManagementCallError(message: "refused", isPermanent: true, code: "invalid_request")
        await computer.serve([
            .failure(refusal),
            .success(AgentDetailsPage(work: [try Self.entry("w3")], workCursor: "new")),
            .success(AgentDetailsPage(work: [try Self.entry("w2"), try Self.entry("w1")])),
        ])
        await model.loadMoreWork()
        #expect(model.work.map(\.id) == ["w3", "w2", "w1"])
        #expect(!model.lastReadFailed && !model.loadingMoreWork && model.workCursor == nil)
        let cursors = await computer.calls.suffix(3).map { $0["workCursor"] as? String }
        #expect(cursors == ["older", nil, "new"])
    }

    @Test func aCursorThatIsRefusedAgainIsAFailure() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w3")], workCursor: "old"))
        await model.refresh()
        let refusal = ManagementCallError(message: "refused", isPermanent: true, code: "invalid_request")
        await computer.serve([
            .failure(refusal),
            .success(AgentDetailsPage(work: [try Self.entry("w3")], workCursor: "new")),
            .failure(refusal),
        ])
        await model.loadMoreWork()
        #expect(model.lastReadFailed && !model.loadingMoreWork)
        #expect(model.work.map(\.id) == ["w3"])
        #expect(await computer.calls.count == 4)
    }

    /// Without older pages loaded, a refresh's page is the whole list, so an
    /// entry that left the newest page goes too.
    @Test func withoutOlderPagesARefreshIsTheWholeList() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w2"), try Self.entry("w1")]))
        await model.refresh()
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w3"), try Self.entry("w2")], workCursor: "after-w2"))
        await model.refresh()
        #expect(model.work.map(\.id) == ["w3", "w2"])
        #expect(model.workCursor == "after-w2")
    }

    @Test func aFailedRefreshKeepsWhatWasRead() async throws {
        let computer = HistoryComputer()
        let model = AgentDetailsModel(agentID: "a", client: computer)
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1")]))
        await model.refresh()
        await computer.refuse(with: ManagementCallError(message: "busy", isPermanent: false, code: "unavailable"))
        await model.refresh()
        #expect(model.phase == .read)
        #expect(model.lastReadFailed)
        #expect(model.work.map(\.id) == ["w1"], "a failed refresh blanked the history")
        await computer.serve(AgentDetailsPage(work: [try Self.entry("w1")]))
        await model.refresh()
        #expect(!model.lastReadFailed, "a good read left the failure note")
    }

    /// The agent moved to another computer while a read was out: the old
    /// computer's reply is dropped, and the page starts again from the new
    /// computer.
    @Test func aReplyFromTheComputerTheAgentLeftIsDropped() async throws {
        let old = HistoryComputer()
        await old.serve(AgentDetailsPage(work: [try Self.entry("old-work")]))
        let model = AgentDetailsModel(agentID: "a", client: old)
        await model.refresh()
        #expect(model.work.map(\.id) == ["old-work"])
        await old.hold()
        let read = Task { await model.refresh() }
        while await old.calls.count < 2 { await Task.yield() }

        let new = HistoryComputer()
        await new.serve(AgentDetailsPage(work: [try Self.entry("new-work")]))
        model.setClient(new)
        #expect(model.work.isEmpty, "the history read from the computer the agent left stayed on the page")
        await old.release()
        await read.value
        #expect(model.work.isEmpty, "the computer the agent left filled the page")
        #expect(model.phase == .unread)

        await model.refresh()
        #expect(model.work.map(\.id) == ["new-work"])
    }
}

/// The page's wording, checked without drawing it.
struct AgentHistoryPresentationTests {
    private static func entry(kind: String = "mason", id: String = "wi_1", title: String,
                              status: String = "running", startedAtMs: Int64? = nil,
                              endedAtMs: Int64? = nil) throws -> AgentWorkEntry {
        var fields: [String: Any] = ["kind": kind, "id": id, "title": title, "status": status]
        if let startedAtMs { fields["startedAtMs"] = startedAtMs }
        if let endedAtMs { fields["endedAtMs"] = endedAtMs }
        return try JSONDecoder().decode(AgentWorkEntry.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// The tabs count what's live: running work, and the asks and approval
    /// cards waiting on the reader. A tab with none shows no number.
    @Test func tabsCountRunningWorkAndOpenAsks() {
        #expect(AgentHistoryPresentation.counts(running: 0, open: 0).isEmpty)
        #expect(AgentHistoryPresentation.counts(running: 2, open: 0) == [.work: "2"])
        #expect(AgentHistoryPresentation.counts(running: 1, open: 3) == [.work: "1", .asks: "3"])
    }

    @Test func kindsReadAsTheirProductNames() {
        #expect(AgentHistoryPresentation.kindName("mason") == "Mason")
        #expect(AgentHistoryPresentation.kindName("consult") == "Athena")
        #expect(AgentHistoryPresentation.kindName("spec_campaign") == "Spec campaign")
        #expect(AgentHistoryPresentation.kindName("new_kind") == "New kind")
    }

    /// A title shows as given, even one that looks like a work id; only a
    /// blank title shows the kind.
    @Test func aBlankTitleShowsTheKind() throws {
        #expect(AgentHistoryPresentation.title(of: try Self.entry(title: "  ")) == "Mason")
        #expect(AgentHistoryPresentation.title(of: try Self.entry(title: "Fix the bell")) == "Fix the bell")
        #expect(AgentHistoryPresentation.title(of: try Self.entry(title: "wi_1")) == "wi_1")
    }

    @Test func durationsReadShortly() throws {
        #expect(AgentHistoryPresentation.duration(milliseconds: 30_000) == "<1m")
        #expect(AgentHistoryPresentation.duration(milliseconds: 43 * 60_000) == "43m")
        #expect(AgentHistoryPresentation.duration(milliseconds: 125 * 60_000) == "2h 5m")
        #expect(AgentHistoryPresentation.duration(milliseconds: 120 * 60_000) == "2h")
        #expect(AgentHistoryPresentation.duration(milliseconds: (3 * 24 + 4) * 3_600_000) == "3d 4h")

        let now = Date(timeIntervalSince1970: 10_000)
        let running = try Self.entry(title: "x", startedAtMs: 10_000_000 - 43 * 60_000)
        #expect(AgentHistoryPresentation.duration(of: running, now: now) == "43m")
        let ended = try Self.entry(title: "x", status: "settled", startedAtMs: 0, endedAtMs: 90 * 60_000)
        #expect(AgentHistoryPresentation.duration(of: ended, now: now) == "1h 30m")
        let undated = try Self.entry(title: "x", status: "settled", startedAtMs: 0)
        #expect(AgentHistoryPresentation.duration(of: undated, now: now) == nil,
                "work that isn't running and has no end showed a duration")
    }

    /// Filter chips list the kinds present: the known ones in a fixed order,
    /// then any others alphabetically, so chips already shown keep their order
    /// among themselves as older pages add kinds.
    @Test func kindsComeInAFixedOrder() throws {
        let entries = try ["sidekick", "new_kind", "mason", "sidekick", "consult"].map {
            try Self.entry(kind: $0, id: UUID().uuidString, title: "x")
        }
        #expect(AgentHistoryPresentation.kinds(in: entries) == ["mason", "sidekick", "consult", "new_kind"])
        #expect(AgentHistoryPresentation.filterName("consult") == "Athena")
        #expect(AgentHistoryPresentation.filterName(AgentHistoryPreferences.allKinds) == "All")
    }

    @Test func resultsReadByTone() throws {
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "running")) == .running)
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "done", endedAtMs: 5)) == .succeeded)
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "failed", endedAtMs: 5)) == .failed)
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "cancelled", endedAtMs: 5)) == .stopped)
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "classify")) == .other)
        // A running status with an end time isn't running any more.
        #expect(AgentHistoryPresentation.tone(of: try Self.entry(title: "x", status: "running", endedAtMs: 5)) == .other)
    }

    @Test func modelsReadInWords() {
        let opus = AgentHistoryPresentation.modelName(id: "anthropic/claude-opus-5-5", variant: "high")
        #expect(opus == .init(provider: "Anthropic", model: "Claude Opus 5.5", variant: "high"))
        #expect(opus.chip == "Opus 5.5 · high")
        let sol = AgentHistoryPresentation.modelName(id: "openai/gpt-6.1-sol")
        #expect(sol == .init(provider: "OpenAI", model: "GPT-6.1 Sol", variant: nil))
        #expect(sol.chip == "GPT-6.1 Sol")
        #expect(AgentHistoryPresentation.modelName(id: "meta/muse-spark-1.3-contributor").model == "Muse Spark 1.3 Contributor")
        #expect(AgentHistoryPresentation.modelName(id: "kimi-k2") == .init(provider: nil, model: "Kimi K2", variant: nil))

        let llama = AgentHistoryPresentation.modelName(id: "cloudflare/@cf/meta/llama-3.1-8b-instruct", variant: "high")
        #expect(llama == .init(provider: "Cloudflare", model: "Llama 3.1 8b Instruct", variant: "high"))
        let deepseek = AgentHistoryPresentation.modelName(id: "fireworks/accounts/fireworks/models/deepseek-v3")
        #expect(deepseek == .init(provider: "Fireworks", model: "Deepseek V3", variant: nil))
        let kimi = WorkSessionDetails.Model(provider: nil, model: "kimi-k2", variant: "high")
        #expect(AgentHistoryPresentation.modelName(kimi) == .init(provider: nil, model: "Kimi K2", variant: "high"))
    }

    /// Finished work groups under Today, Yesterday and dates, newest day
    /// first, keeping prefrontal's order within a day; undated work goes last.
    @Test func finishedWorkGroupsByDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_792_756_800) // 23 Oct 2026, 12:00 UTC
        let hour: Int64 = 3_600_000
        let nowMs: Int64 = 1_792_756_800_000
        let entries = try [
            Self.entry(id: "a", title: "a", status: "done", startedAtMs: nowMs - 2 * hour, endedAtMs: nowMs - hour),
            Self.entry(id: "b", title: "b", status: "done", startedAtMs: nowMs - 3 * hour, endedAtMs: nowMs - 2 * hour),
            Self.entry(id: "c", title: "c", status: "done", startedAtMs: nowMs - 30 * hour, endedAtMs: nowMs - 26 * hour),
            Self.entry(id: "d", title: "d", status: "done", startedAtMs: nowMs - 80 * hour, endedAtMs: nowMs - 79 * hour),
            Self.entry(id: "e", title: "e", status: "done"),
        ]
        let days = AgentHistoryPresentation.days(entries, now: now, calendar: calendar)
        // d finished 79 hours before noon on the 23rd: 05:00 on the 20th.
        #expect(days.map(\.heading) == ["Today", "Yesterday", "Oct 20", "Earlier"])
        #expect(days.map { $0.entries.map(\.id) } == [["a", "b"], ["c"], ["d"], ["e"]])
    }

    @Test func scoresAndPostsRead() throws {
        #expect(AgentHistoryPresentation.score(88) == "88")
        #expect(AgentHistoryPresentation.score(87.5) == "87.5")
        #expect(AgentHistoryPresentation.status("running") == "Running")
        #expect(AgentHistoryPresentation.outcome("expired") == "Expired")
        func post(_ fields: [String: Any]) throws -> AgentTimelineEntry {
            let fields = fields.merging(["id": "1.0", "kind": "status"]) { given, _ in given }
            return try JSONDecoder().decode(AgentTimelineEntry.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        #expect(AgentHistoryPresentation.text(of: try post(["text": "Shipping 292", "atMs": 1])) == "Shipping 292")
        #expect(AgentHistoryPresentation.text(of: try post(["text": "", "state": "working", "atMs": 1])) == "Working")
        #expect(AgentHistoryPresentation.text(of: try post(["text": "", "atMs": 1])) == nil)
    }
}

/// The Timeline tab's rows and the Work tab's chips, read from prefrontal's samples.
@MainActor
struct AgentTimelinePresentationTests {
    typealias Row = AgentHistoryPresentation.TimelineRow

    /// Every entry in prefrontal's first timeline sample, as the tab draws it.
    @Test func theTimelineSampleReadsAsTheBoardDescribesIt() throws {
        let page = try JSONDecoder().decode(
            AgentDetailsPage.self, from: try AgentDetailsSampleTests.result("timeline-first"))
        let rows = page.timeline.events.map(AgentHistoryPresentation.row(for:))
        let expected: [Row?] = [
            .status(text: "Starting the next release"),
            .lane(title: "Next release", change: "Put on the board"),
            .lane(title: "App delivery", change: "Taken off the board"),
            .item(text: "Ship the app", change: "Reopened · App delivery", bead: .active, removed: false),
            .item(text: "Review the app", change: "Removed · App delivery", bead: .unknown, removed: true),
            .item(text: "Review the app", change: "Waiting on second review · App delivery",
                  bead: .waitingElsewhere, removed: false),
            .item(text: "Review the app", change: "Waiting on first review · App delivery",
                  bead: .waitingElsewhere, removed: false),
            .item(text: "Ship the app", change: "Done · App delivery", bead: .done, removed: false),
            .item(text: "Review the app", change: "Added · App delivery", bead: .pending, removed: false),
            .lane(title: "App delivery", change: "Put on the board"),
        ]
        #expect(rows == expected)
    }

    @Test func aRetiredLaneSaysHowManyItemsItHad() throws {
        let lane = try Self.decode(["kind": "lane", "change": "retired", "laneId": "l",
                                    "laneTitle": "Release", "itemCount": 3])
        #expect(AgentHistoryPresentation.row(for: lane) == .lane(title: "Release", change: "Taken off the board · 3 items"))
        let one = try Self.decode(["kind": "lane", "change": "retired", "laneId": "l",
                                   "laneTitle": "Release", "itemCount": 1])
        #expect(AgentHistoryPresentation.row(for: one) == .lane(title: "Release", change: "Taken off the board · 1 item"))
    }

    @Test func aWaitReadsInTheBoardsOwnWords() {
        typealias Wait = AgentTimelineEntry.Wait
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "external", ref: "external:GitHub reply")) == "GitHub reply")
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "CI", ref: "external:CI run 10000000001"))
                == "CI run 10000000001")
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "user", ref: "ask:ask_1")) == "you")
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "ci", ref: "work:wi_1")) == "CI")
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "agent_0123", ref: "peer:x")) == "another Fonso")
        #expect(AgentHistoryPresentation.waitLabel(Wait(on: "ALF", ref: "peer:ALF")) == "ALF")
    }

    /// A wait on the reader draws the amber bead the board uses for it.
    @Test func aWaitOnTheReaderDrawsAmber() throws {
        let entry = try Self.decode(["kind": "item", "change": "state", "laneId": "l", "laneTitle": "L",
                                     "itemId": "i", "itemText": "Pick a name", "from": "active", "to": "blocked",
                                     "wait": ["on": "user", "ref": "ask:ask_1"]])
        #expect(AgentHistoryPresentation.row(for: entry)
                == .item(text: "Pick a name", change: "Waiting on you · L", bead: .waitingOnYou, removed: false))
    }

    @Test func anEntryThisBuildCantNameIsLeftOut() throws {
        let entry = try Self.decode(["kind": "lane", "change": "renamed", "laneId": "l", "laneTitle": "L"])
        #expect(AgentHistoryPresentation.row(for: entry) == nil)
    }

    /// A served reply goes through the live client's reply step unchanged, so
    /// a count keyed by a multi-word kind still names that kind. Camelizing
    /// it showed a "SpecCampaign" chip that matched no entry, and prefrontal
    /// refuses that name as a filter.
    @Test func theClientKeepsCountKeysAsServed() throws {
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            AgentDetailsSampleTests.directory.appendingPathComponent("closed-asks-first.json"))) as? [String: Any])
        let reply = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        let decoded = try JSONDecoder().decode(AgentDetailsPage.self, from: FedManagementClient.decodeReply(
            body: reply, method: FedOperation.agentDetails.rawValue))
        let counts = try #require(decoded.workCounts)
        #expect(counts["spec_campaign"] == 1)
        #expect(counts["specCampaign"] == nil)
    }

    /// Chips come from prefrontal's all-time counts, not from the newest page, so
    /// Athena keeps its chip when sidekicks fill the page.
    @Test func chipsFollowCoresCountsInAFixedOrder() {
        #expect(AgentHistoryPresentation.chipKinds(counts: ["sidekick": 19, "consult": 5, "zz_new": 1, "mason": 3])
                == ["mason", "sidekick", "consult", "zz_new"])
        #expect(AgentHistoryPresentation.chipKinds(counts: [:]).isEmpty)
    }

    /// The Work tab's chips come from prefrontal's counts
    /// and a chosen chip makes prefrontal read that kind; the Timeline tab draws
    /// every row through `row(for:)` and offers older history.
    @Test func theTabsAreWiredToCoresCountsAndTheTimeline() throws {
        let home = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Alfonso/Home")
        let source = try String(contentsOf: home.appendingPathComponent("AgentDetailsPageController.swift"), encoding: .utf8)
        let rows = try UserFacingCopyTests.sourceWithCatalogCopy(at: home.appendingPathComponent("AgentDetailsRows.swift"))
        #expect(source.contains("let kinds = AgentHistoryPresentation.chipKinds(counts: history.workCounts)"))
        #expect(!source.contains("let kinds = AgentHistoryPresentation.kinds(in: history.work)"),
                "the chips went back to the kinds on the newest page")
        #expect(source.contains("await history.setWorkKinds(choice == AgentHistoryPreferences.allKinds ? nil : [choice])"))
        #expect(rows.contains("History.row(for: entry).map"))
        #expect(rows.contains("older(.timeline, \"Show older history\""))
        #expect(source.contains("Task { await history.loadMoreTimeline() }"))
    }

    static func decode(_ fields: [String: Any]) throws -> AgentTimelineEntry {
        let fields = fields.merging(["id": "9.0", "atMs": 1]) { given, _ in given }
        return try JSONDecoder().decode(AgentTimelineEntry.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}

/// The chosen tab and work filter hold for every agent and survive a
/// relaunch.
@MainActor
struct AgentHistoryPreferencesTests {
    @Test func theChosenTabAndFilterAreKept() throws {
        let suite = "agent-history-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AgentHistoryPreferences(defaults: defaults)
        #expect(first.tab == .work && first.workFilter == AgentHistoryPreferences.allKinds)
        first.tab = .asks
        first.workFilter = "mason"
        let relaunched = AgentHistoryPreferences(defaults: defaults)
        #expect(relaunched.tab == .asks)
        #expect(relaunched.workFilter == "mason")
    }
}

/// The home screen tells the details page whether the reader can see it, so
/// the page reads only then.
@MainActor
struct HomeDetailsInViewTests {
    final class RecordingDetails: UIViewController, HomeDetailsPage {
        var isInView = false
    }

    @MainActor
    final class Pages: HomePageProviding {
        var details: [String: RecordingDetails] = [:]
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { HomeChatMountTests.Page() }
        func detailsController(for agentID: String) -> UIViewController {
            if let page = details[agentID] { return page }
            let page = RecordingDetails()
            details[agentID] = page
            return page
        }
    }

    @Test func theDetailsPageIsInViewOnlyWhileTheReaderCanSeeIt() throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let items = ["a", "b", "c"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }
        home.setFleet(items, focusedID: "a", mainAgentID: "a")
        // The details page waits for the dock to rest; a swipe starting on the
        // pager builds it at once, as it would for a reader.
        home.scrollViewWillBeginDragging(home.pager)
        home.view.layoutIfNeeded()
        let detailsA = try #require(pages.details["a"])
        #expect(!detailsA.isInView, "a details page beside the board counted as in view")

        home.pager.contentOffset = CGPoint(x: -home.pager.bounds.width, y: 0)
        #expect(detailsA.isInView)

        home.setCovered(true)
        #expect(!detailsA.isInView, "a details page under a drawer counted as in view")
        home.setCovered(false)
        #expect(detailsA.isInView)

        home.show(.rooms)
        #expect(!detailsA.isInView, "a details page under Rooms counted as in view")
        home.show(.alfonsos)
        #expect(detailsA.isInView)

        home.dock.focus(index: 2, animated: false, notify: true)
        let detailsC = try #require(pages.details["c"])
        #expect(!detailsA.isInView, "the details page the dock left kept reading")
        #expect(detailsC.isInView, "the details page the dock moved to didn't read")

        home.pager.contentOffset = .zero
        #expect(!detailsC.isInView, "a details page behind the board counted as in view")
    }
}

/// Serves `agent.details` from a scripted page, records each request, and can
/// refuse, hold a call, or not offer the read at all.
private actor HistoryComputer: ManagementClient {
    private var page = AgentDetailsPage()
    private var result: Data?
    private var refusal: ManagementCallError?
    private var script: [Result<AgentDetailsPage, ManagementCallError>] = []
    private var offered = true
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var calls: [[String: any Sendable]] = []

    func serve(_ page: AgentDetailsPage) {
        self.page = page
        result = nil
        refusal = nil
    }

    func serveResult(_ data: Data) {
        result = data
        refusal = nil
    }

    /// Answers the next calls one after the other, then as before.
    func serve(_ replies: [Result<AgentDetailsPage, ManagementCallError>]) { script = replies }

    func refuse(with error: ManagementCallError) { refusal = error }
    func setOffered(_ offered: Bool) { self.offered = offered }
    func hold() { holding = true }

    func release() {
        holding = false
        let waiting = held
        held.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.agentDetails.rawValue else {
            throw ManagementCallError(message: "not served: \(method)")
        }
        calls.append(params)
        if !script.isEmpty { return try JSONEncoder().encode(EncodablePage(script.removeFirst().get())) }
        // The reply is fixed when the call arrives, so a held call answers
        // with what the computer served then.
        let reply = page
        let result = result
        let refused = refusal
        if holding { await withCheckedContinuation { held.append($0) } }
        if let refused { throw refused }
        return try result ?? JSONEncoder().encode(EncodablePage(reply))
    }
}

/// Encodes a page back into the shape prefrontal serves.
private struct EncodablePage: Encodable {
    let page: AgentDetailsPage
    init(_ page: AgentDetailsPage) { self.page = page }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(page.work.map(EncodableWork.init), forKey: .work)
        try container.encode(page.closedAsks.map(EncodableAsk.init), forKey: .closedAsks)
        try container.encode(EmptyTimeline(), forKey: .timeline)
        try container.encodeIfPresent(page.workCounts, forKey: .workCounts)
        try container.encodeIfPresent(page.running?.map(EncodableWork.init), forKey: .running)
        try container.encodeIfPresent(page.workCursor, forKey: .workCursor)
        try container.encodeIfPresent(page.asksCursor, forKey: .asksCursor)
    }

    private enum Keys: String, CodingKey { case work, closedAsks, timeline, workCounts, running, workCursor, asksCursor }

    private struct EmptyTimeline: Encodable { let events: [String] = [] }

    private struct EncodableWork: Encodable {
        let entry: AgentWorkEntry
        init(_ entry: AgentWorkEntry) { self.entry = entry }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            try c.encode(entry.kind, forKey: .kind)
            try c.encode(entry.id, forKey: .id)
            try c.encode(entry.title, forKey: .title)
            try c.encode(entry.status, forKey: .status)
            try c.encodeIfPresent(entry.model, forKey: .model)
            try c.encodeIfPresent(entry.startedAtMs, forKey: .startedAtMs)
            try c.encodeIfPresent(entry.endedAtMs, forKey: .endedAtMs)
            try c.encodeIfPresent(entry.score, forKey: .score)
        }
        enum K: String, CodingKey { case kind, id, title, status, model, startedAtMs, endedAtMs, score }
    }

    private struct EncodableAsk: Encodable {
        let ask: AgentClosedAsk
        init(_ ask: AgentClosedAsk) { self.ask = ask }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            try c.encode(ask.askId, forKey: .askId)
            try c.encode(ask.question, forKey: .question)
            try c.encode(ask.outcome, forKey: .outcome)
            try c.encodeIfPresent(ask.answer, forKey: .answer)
            try c.encode(ask.closedAtMs, forKey: .closedAtMs)
        }
        enum K: String, CodingKey { case askId, question, outcome, answer, closedAtMs }
    }

}

/// Holds each refresh wait until the test releases it, and records how long
/// each asked to wait.
private actor HeldWaits {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []

    func wait(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        let held = waiting
        waiting.removeAll()
        for continuation in held { continuation.resume() }
    }
}
