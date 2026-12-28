import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct WorkerRunStateTests {
    private let rowNow = Date(timeIntervalSince1970: 60.4)
    private let graphNow = Date(timeIntervalSince1970: 1_800_000_080)

    private func row(_ sample: String) async throws -> AgentWorkEntry {
        let client = WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply(sample)])
        let page = try await client.agentDetails(agentId: "fixture")
        return try #require(page.running?.first { $0.id == "wi_bg_broca" })
    }

    private func node(_ sample: String) throws -> WorkGraphNode {
        try #require(WorkGraphSamples.graph(sample).nodes.first { $0.id == "execution:x_wg_s2b" })
    }

    @Test func waitingWorkersAreNotRunning() async throws {
        for (sample, activity, word, state) in [
            ("run-state-research", WorkerActivity.research, "Waiting for research", WorkGraphPresentation.StepState.waiting),
            ("run-state-answer", .answer, "Waiting for Alfonso", .waitingForAnswer),
        ] {
            let entry = try await row(sample)
            #expect(entry.runState?.state == "waiting")
            #expect(AgentHistoryPresentation.activity(of: entry) == activity)
            #expect(AgentHistoryPresentation.liveLine(entry, ownerName: "Alfonso", now: rowNow) == "\(word) · <1m")
            #expect(activity.color(tint: .neutral) == (activity == .answer ? PaperPalette.amber : PaperPalette.inkSoft))
            let sections = AgentHistoryPresentation.workSections(loaded: [entry], running: nil, kind: "all")
            #expect(sections.running == [entry] && sections.finished.isEmpty)
            #expect(AgentWorkTree([entry], running: true).rows.first?.entry == entry)
            let step = WorkGraphPresentation.step(try node(sample), now: graphNow, ownerName: "Alfonso")
            #expect(step.state == state)
            #expect(step.stateWord == word)
            #expect(step.duration == "1m")
            #expect(step.accessibilityLabel.contains(word))
        }
    }

    @Test func runningAndLegacyWorkersKeepTheirDisplay() async throws {
        let running = try await row("run-state-running")
        #expect(running.runState?.state == "running")
        #expect(AgentHistoryPresentation.activity(of: running) == .running)
        #expect(AgentHistoryPresentation.liveLine(running, ownerName: "Alfonso", now: rowNow) == "Running · 1m")
        let page = try await WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("run-state-running")])
            .agentDetails(agentId: "fixture")
        let legacy = try #require(page.running?.first { $0.id == "wi_bg_native" })
        #expect(legacy.runState == nil)
        #expect(AgentHistoryPresentation.activity(of: legacy) == .running)
        #expect(AgentHistoryPresentation.liveLine(legacy, ownerName: "Alfonso", now: rowNow)
                == AgentHistoryPresentation.duration(of: legacy, now: rowNow).map { "Running · \($0)" })
        let step = WorkGraphPresentation.step(try node("run-state-running"), now: graphNow)
        #expect(step.state == .running && step.stateWord == "Running" && step.duration == "<1m")
        let oldNode = try node("campaign-slices-masons")
        #expect(oldNode.runState == nil)
        #expect(WorkGraphPresentation.step(oldNode, now: graphNow).state == .running)
        #expect(WorkGraphPresentation.step(oldNode, now: graphNow).duration == "<1m")
    }

    @Test func unknownStateFallsBackAndUnknownReasonIsPlainWaiting() async throws {
        for (rawState, reason, activity, word) in [
            ("future_state", "research", WorkerActivity.running, "Running"),
            ("waiting", "future_reason", .waiting, "Waiting"),
            ("waiting", "", .waiting, "Waiting"),
        ] {
            let raw = Data("""
                {"work":[{"id":"w","kind":"mason","title":"Work","status":"running","startedAtMs":300,
                "runState":{"state":"\(rawState)","sinceMs":600,"waitingOn":"\(reason)"}}],"timeline":{"events":[]}}
                """.utf8)
            let entry = try #require(try await WorkTreeSampleClient([raw]).agentDetails(agentId: "fixture").work.first)
            #expect(entry.runState?.state == rawState && entry.runState?.waitingOn == reason)
            #expect(AgentHistoryPresentation.activity(of: entry) == activity)
            #expect(AgentHistoryPresentation.liveLine(entry, ownerName: "Alfonso", now: rowNow)
                    == "\(word) · \(activity == .running ? "1m" : "<1m")")
            let graphData = Data("""
                {"result":{"id":"g","kind":"campaign","title":"Run","state":"running","version":"1",
                "nodes":[{"id":"w","kind":"execution","label":"Worker","state":"running","startedAtMs":300,
                "parents":[],"runState":{"state":"\(rawState)","sinceMs":600,"waitingOn":"\(reason)"}}]}}
                """.utf8)
            let graph = try JSONDecoder().decode(WorkGraph.self, from: FedManagementClient.decodeReply(
                body: graphData, method: FedOperation.workGraph.rawValue))
            let step = WorkGraphPresentation.step(try #require(graph.nodes.first), now: rowNow, ownerName: "Alfonso")
            #expect(step.stateWord == word)
            #expect(step.state == (activity == .running ? .running : .waiting))
        }
    }

    @Test func cumulativePausesAreExcludedAndPausedClocksStayStill() async throws {
        let receipt = Date(timeIntervalSince1970: 1_700_000_100)
        let model = AgentDetailsModel(agentID: "fixture", client: WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("paused-work")]))
        model.clock = { receipt }
        await model.refresh()
        let entry = try #require(model.paused?.first)
        #expect(entry.pausedTotalMs == 1_700_000_099_325)
        #expect(entry.runState?.activity == .paused)
        #expect(AgentHistoryPresentation.duration(of: entry, now: receipt, receivedAt: model.receivedAt[entry.key]) == "<1m")
        #expect(AgentHistoryPresentation.duration(of: entry, now: receipt.addingTimeInterval(3_600),
                                                 receivedAt: model.receivedAt[entry.key]) == "<1m")
        #expect(AgentHistoryPresentation.liveLine(entry, ownerName: "Alfonso", now: receipt).hasPrefix("Paused · "))
        #expect(AgentHistoryPresentation.pausedReason(entry) == "Review the routing switch before continuing")
        let execution = try node("paused-campaign")
        #expect(execution.pausedTotalMs == 76_000)
        let graphReceipt = Date(timeIntervalSince1970: 1_800_000_100)
        let step = WorkGraphPresentation.step(execution, now: graphReceipt, receivedAt: graphReceipt)
        #expect(step.state == .paused && step.statusLine == "Paused · <1m")
        #expect(WorkGraphPresentation.step(execution, now: graphReceipt.addingTimeInterval(86_400),
                                           receivedAt: graphReceipt).duration == "<1m")

        var running = try await row("run-state-running")
        running.pausedTotalMs = 120_000
        #expect(AgentHistoryPresentation.duration(of: running, now: Date(timeIntervalSince1970: 300.4)) == "3m")
        let resumed = WorkGraphNode(id: "resumed", kind: "execution", label: "Resumed", state: .running,
                                   startedAtMs: 300, pausedTotalMs: 120_000)
        #expect(WorkGraphPresentation.step(resumed, now: Date(timeIntervalSince1970: 300.4)).duration == "3m")
    }

    @Test func olderRowsKeepTheirOwnReceiptWhenOtherRowsRefresh() async throws {
        func page(_ id: String, cursor: String? = nil) throws -> Data {
            var result: [String: Any] = [
                "work": [["id": id, "kind": "mason", "title": id, "status": "paused", "startedAtMs": 1_000,
                          "pausedTotalMs": 60_000, "runState": ["state": "paused", "sinceMs": 50_000]]],
                "timeline": ["events": []],
            ]
            result["workCursor"] = cursor
            return try JSONSerialization.data(withJSONObject: result)
        }
        var receipt = Date(timeIntervalSince1970: 100)
        let model = AgentDetailsModel(agentID: "fixture", client: WorkTreeSampleClient([
            try page("first", cursor: "older"), try page("older"), try page("first"),
        ]))
        model.clock = { receipt }
        await model.refresh()
        receipt = Date(timeIntervalSince1970: 200)
        await model.loadMoreWork()
        let older = try #require(model.entry(id: "older"))
        #expect(model.receivedAt[older.key] == receipt)
        receipt = Date(timeIntervalSince1970: 300)
        await model.refresh()
        #expect(model.receivedAt[older.key] == Date(timeIntervalSince1970: 200))
        let first = try #require(model.entry(id: "first"))
        #expect(model.receivedAt[first.key] == receipt)
        #expect(AgentHistoryPresentation.duration(of: older, now: receipt, receivedAt: model.receivedAt[older.key]) == "2m")
    }

    @Test func heldGraphNodesKeepTheirReceiptAfterAFailedPoll() async throws {
        let client = GatedWorkGraphClient()
        let model = WorkGraphModel(workID: "fixture", client: client)
        let receipt = Date(timeIntervalSince1970: 1_800_000_100)
        model.clock = { receipt }
        let first = Task { await model.poll() }
        await client.waitForCalls(1)
        client.reply(0, with: try WorkGraphSamples.replyData("paused-campaign"))
        await first.value
        let key = "execution:x_wg_s2b"
        #expect(model.receivedAt[key] == receipt)
        model.clock = { receipt.addingTimeInterval(3_600) }
        let second = Task { await model.poll() }
        await client.waitForCalls(2)
        client.fail(1, with: ManagementCallError(message: "Offline", isPermanent: false))
        await second.value
        #expect(model.lastPollFailed)
        #expect(model.receivedAt[key] == receipt)
        let held = try #require(model.graph?.nodes.first { $0.id == key })
        #expect(WorkGraphPresentation.step(held, now: receipt.addingTimeInterval(3_600),
                                           receivedAt: model.receivedAt[key]).duration == "<1m")
    }

    @Test func exportsLightAndDarkWorkStatesAt393Points() async throws {
        let nowMs: Int64 = 1_700_000_100_000
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1_000)
        var rows: [[String: Any]] = []
        for sample in ["run-state-running", "run-state-research", "run-state-answer", "paused-work"] {
            let payload = try #require(JSONSerialization.jsonObject(with: WorkTreeTestsHelpers.agentReply(sample)) as? [String: Any])
            let source = try #require(payload[sample == "paused-work" ? "paused" : "running"] as? [[String: Any]])
            var row = try #require(source.first { $0["id"] as? String == "wi_bg_broca" })
            row["id"] = sample
            row["startedAtMs"] = nowMs - 900_000
            row["pausedTotalMs"] = sample == "paused-work" ? 120_000 : 0
            if sample == "paused-work" { row["pausedAtMs"] = nowMs - 60_000 }
            var state = try #require(row["runState"] as? [String: Any])
            state["sinceMs"] = nowMs - 120_000
            row["runState"] = state
            rows.append(row)
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "work": rows, "running": Array(rows.prefix(3)), "paused": [rows[3]],
            "workCounts": ["mason": 4], "runningCounts": ["mason": 3], "pausedCounts": ["mason": 1],
            "timeline": ["events": []],
        ])
        let source = try await AgentDetailsTestPage.source(client: WorkTreeSampleClient([data]))
        let suite = "worker-run-state-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AgentHistoryPreferences(defaults: defaults)
        let folder = URL(fileURLWithPath: "/private/tmp/run-state-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", UIUserInterfaceStyle.dark)] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_100)
            window.overrideUserInterfaceStyle = style
            let host = AgentDetailsPageController(source: source, preferences: preferences, now: { now })
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(700))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            #expect(image.cgImage?.width == 1179)
            let path = folder.appendingPathComponent("work-\(name).png")
            try #require(image.pngData()).write(to: path)
            print("run state render: \(path.path)")
        }
    }
}
