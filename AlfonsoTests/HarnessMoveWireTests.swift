import Foundation
import Testing
import UIKit
@testable import Alfonso

enum HarnessMoveSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/harness-switch-app-v1", isDirectory: true)
    static let agentID = "switch-app-head"

    struct Sample {
        let method: String
        let params: Data
        let replies: [Data]
    }

    static func sample(_ name: String, in folder: URL = directory) throws -> Sample {
        let raw = try Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        let root = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let request = try #require(root["request"] as? [String: Any])
        let replies = try #require(root["replies"] as? [[String: Any]])
        return Sample(method: try #require(request["method"] as? String),
                      params: try data(try #require(request["params"])), replies: try replies.map(data))
    }

    static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func reply(_ data: Data, method: String) throws -> Data {
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = object["code"] == nil ? try self.data(["result": object]) : data
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    static func record(_ name: String, in folder: URL = directory) throws -> HarnessMoveRecord {
        let sample = try sample(name, in: folder)
        let body = try reply(try #require(sample.replies.first), method: sample.method)
        return try #require(try HarnessMoveWire.status(body))
    }

    static func statusNames(in folder: URL = directory) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().compactMap {
            guard $0.hasPrefix("status-"), $0.hasSuffix(".json") else { return nil }
            return String($0.dropLast(5))
        }
    }
}

struct HarnessMoveWireTests {
    /// The chat line shows a deadline or wrap-up count when available. A
    /// waiting hold keeps the move's running tone and says why it is waiting.
    @Test func chatLineFollowsTheDesktopRule() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func line(_ record: HarnessMoveRecord) -> SummarizerProgress? {
            HarnessMoveWords.chatLine(record, name: "Lark", now: now)
        }
        let until = Date(timeIntervalSince1970: 1_700_000_060).formatted(date: .omitted, time: .shortened)
        #expect(line(try HarnessMoveSamples.record("status-wrap-up-waiting"))
            == .init(tone: .waiting, title: "Moving to Model Runner: Summarizing its history waits until \(until)"))
        #expect(line(try HarnessMoveSamples.record("status-hold-waiting"))
            == .init(tone: .running, title: "Moving to Model Runner: Waiting to pause the chat"))
        #expect(line(try HarnessMoveSamples.record("status-stuck-timed-out"))
            == .init(tone: .paused, title: "The move to Claude Code didn't finish. Lark is paused until it does."))
        #expect(line(try HarnessMoveSamples.record("status-unknown-step"))
            == .init(tone: .running, title: "Moving to Model Runner: One more step"))
        #expect(line(try HarnessMoveSamples.record("status-done")) == nil)
        #expect(line(try HarnessMoveSamples.record("status-aborted-cancelled")) == nil)
        // A move that stopped while summarizing names that step. The reply's `stopped.message`
        // is the computer's prose and is never shown.
        let stalled = try HarnessMoveSamples.record("status-aborted-wrap-up-stalled")
        #expect(line(stalled) == nil)
        #expect(HarnessMoveWords.stoppedReason(stalled, name: "Lark") == "It stopped while summarizing its history.")

        // The recorded wrap-up, running, and waiting without a time.
        let sample = try HarnessMoveSamples.sample("status-wrap-up-waiting")
        let first = try #require(sample.replies.first)
        let object = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        func wrapUp(_ state: String) throws -> HarnessMoveRecord {
            var move = try #require(object["switch"] as? [String: Any])
            var steps = try #require(move["steps"] as? [[String: Any]])
            let index = try #require(steps.firstIndex { $0["name"] as? String == "wrap_up" })
            steps[index]["state"] = state
            steps[index].removeValue(forKey: "untilMs")
            move["steps"] = steps
            return try #require(try HarnessMoveWire.status(HarnessMoveSamples.data(["switch": move])))
        }
        #expect(line(try wrapUp("running"))
            == .init(tone: .running, title: "Moving to Model Runner: Summarizing its history · 8 of 20"))
        #expect(line(try wrapUp("waiting"))
            == .init(tone: .waiting, title: "Moving to Model Runner: Summarizing its history · 8 of 20"))
    }

    @Test func waitingHoldUsesTheSameApprovedReasonsInChatAndDetails() async throws {
        let cases = [
            "send_queued": "Waiting for message delivery",
            "tool_call_in_flight": "Waiting for a tool call",
            "session_moving": "Waiting for the transfer to another computer",
            "compaction_wait": "Waiting for the history summary",
            "turn_in_flight": "Waiting for a change to the chat",
            "run_active": "Waiting for a run to finish",
            "command_pending": "Waiting for a command",
        ]
        for (code, words) in cases {
            let move = try record("status-hold-waiting", blocker: ["code": code, "text": "Do not show this."])
            #expect(move.steps.first?.blockerCode == code, "\(code)")
            await expectWaitingHold(move, words: words)
        }
    }

    @Test func waitingHoldFallsBackWithoutARecognizedBlocker() async throws {
        let blockers: [Any?] = [nil, NSNull(), "send_queued", ["send_queued"], ["text": "Waiting for a turn"],
                                ["code": NSNull()], ["code": 42], ["code": "future_blocker"]]
        for blocker in blockers {
            let move = try record("status-hold-waiting", blocker: blocker)
            await expectWaitingHold(move, words: "Waiting to pause the chat")
        }
    }

    @Test func blockersDoNotChangeARunningHoldOrAWaitingWrapUp() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let blocker = ["code": "send_queued"]
        let hold = try record("status-hold-running", blocker: blocker)
        #expect(hold == (try HarnessMoveSamples.record("status-hold-running")))
        #expect(HarnessMoveWords.chatLine(hold, name: "Lark", now: now)
            == .init(tone: .running, title: "Moving to Model Runner: Pausing Lark"))
        let holdLabels = await detailsLabels(hold, now: now)
        #expect(holdLabels.contains("Pausing Lark"))

        let wrapUp = try record("status-wrap-up-waiting", blocker: blocker)
        #expect(wrapUp == (try HarnessMoveSamples.record("status-wrap-up-waiting")))
        let until = Date(timeIntervalSince1970: 1_700_000_060).formatted(date: .omitted, time: .shortened)
        #expect(HarnessMoveWords.chatLine(wrapUp, name: "Lark", now: now)
            == .init(tone: .waiting, title: "Moving to Model Runner: Summarizing its history waits until \(until)"))
        let wrapUpLabels = await detailsLabels(wrapUp, now: now)
        #expect(wrapUpLabels.contains("Summarizing its history"))
        #expect(wrapUpLabels.contains("Waits until \(until) · 8 of 20"))
    }

    private func record(_ sampleName: String, blocker: Any?) throws -> HarnessMoveRecord {
        let sample = try HarnessMoveSamples.sample(sampleName)
        let first = try #require(sample.replies.first)
        let body = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        var move = try #require(body["switch"] as? [String: Any])
        let current = try #require(move["step"] as? String)
        var steps = try #require(move["steps"] as? [[String: Any]])
        let index = try #require(steps.firstIndex { $0["name"] as? String == current })
        steps[index]["blocker"] = blocker
        move["steps"] = steps
        return try #require(try HarnessMoveWire.status(HarnessMoveSamples.data(["switch": move])))
    }

    private func expectWaitingHold(_ move: HarnessMoveRecord, words: String) async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(HarnessMoveWords.chatLine(move, name: "Lark", now: now)
            == .init(tone: .running, title: "Moving to Model Runner: \(words)"))
        let labels = await detailsLabels(move, now: now)
        #expect(Array(labels.prefix(2)) == ["Moving to Model Runner", words])
    }

    private func detailsLabels(_ move: HarnessMoveRecord, now: Date) async -> [String] {
        let rows = await AgentDetailsRowPreparer().prepareHarnessMove(.init(move: move), name: "Lark", width: 390,
                                                                      textSize: UIContentSizeCategory.large.rawValue,
                                                                      scale: 3, now: now)
        return rows.flatMap(\.pieces).compactMap { piece in
            guard case .label(let text, _, _, _, _, _) = piece.content else { return nil }
            return text
        }
    }

    @Test func recordedStartAndCancelUseExactRequestBodies() async throws {
        let start = try HarnessMoveSamples.sample("start")
        let target = try JSONDecoder().decode(HarnessMoveTarget.self, from: start.params)
        let startClient = HarnessMoveRecordedCall(sample: start)
        let reply = try await startClient.startHarnessMove(agentID: HarnessMoveSamples.agentID, to: target, noticeShown: false)
        #expect(reply.switchId == "00000000000000000000000000000001")

        for sample in ["cancel-before-point-of-no-return", "cancel-chain-started", "cancel-switch-not-cancellable"] {
            let client = HarnessMoveRecordedCall(sample: try HarnessMoveSamples.sample(sample))
            if sample == "cancel-switch-not-cancellable" {
                do {
                    _ = try await client.cancelHarnessMove(switchID: reply.switchId)
                    Issue.record("The recorded cancel should be refused")
                } catch { #expect(error.managementCode == "switch_not_cancellable") }
            } else {
                let move = try #require(try await client.cancelHarnessMove(switchID: reply.switchId))
                #expect(!move.cancellable)
                #expect(move.state == (sample == "cancel-chain-started" ? "running" : "aborted"))
            }
        }
    }

    @Test func statusAndWatchDecodeEveryRecordedStepAndKeepUnknownWords() async throws {
        let names = try HarnessMoveSamples.statusNames()
        #expect(names.count == 22)
        #expect(names.contains("status-code-history"))
        #expect(names.contains("status-hold-blocked"))
        // The recorded blocker names an in-flight tool call; the person reads the
        // approved hold reason rather than the server's text or tool name.
        await expectWaitingHold(try HarnessMoveSamples.record("status-hold-blocked"), words: "Waiting for a tool call")
        for name in names {
            let sample = try HarnessMoveSamples.sample(name)
            let read = HarnessMoveRecordedCall(sample: sample)
            let record = try #require(try await read.harnessMoveStatus(agentID: HarnessMoveSamples.agentID))
            #expect(record.agentId == HarnessMoveSamples.agentID)
            #expect(!record.steps.isEmpty)
            if name == "status-unknown-step" { #expect(record.step == "future_step") }
        }
        let sample = try HarnessMoveSamples.sample("switch-status-watch")
        let request = HarnessMoveWire.watchRequest(agentID: HarnessMoveSamples.agentID)
        #expect(request.method == sample.method)
        #expect(try HarnessMoveSamples.data(request.params) == sample.params)
        let moves = try sample.replies.map(HarnessMoveWire.status)
        #expect(moves.count == 4)
        #expect(moves.first == .some(nil))
        #expect(moves.compactMap { $0?.step } == ["hold", "wrap_up", "wrap_up"])
        let waiting = try #require(moves.last.flatMap { $0 }?.steps.first { $0.name == "wrap_up" })
        #expect(waiting.state == "waiting")
        #expect(waiting.untilMs == 1_700_000_060_000)
        #expect(waiting.progress?.wrapup?.doneMessages == 8)
        #expect(waiting.progress?.wrapup?.totalMessages == 20)
    }

    @Test func fleetWatchClearsSwitchWithoutClearingResidence() throws {
        let sample = try HarnessMoveSamples.sample("fleet-status")
        let full = try HarnessMoveSamples.reply(try #require(sample.replies.first), method: sample.method)
        let fullReply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: full)
        #expect(fullReply.agents?.first?.harnessMove?.to.harness == "claude-code")
        let watch = try HarnessMoveSamples.sample("fleet-status-watch")
        var reducer = FleetStatusWatch()
        let opened = try #require(try reducer.apply(watch.replies[0])?.first)
        let closed = try #require(try reducer.apply(watch.replies[1])?.first)
        #expect(opened.harnessMove?.state == "running")
        #expect(closed.harnessMove == nil)
        #expect(opened.residence == closed.residence)
    }

    @Test func stoppedWordsUseTheCodeAndKnownFailedStepOnly() throws {
        for name in ["status-aborted-cancelled", "cancel-before-point-of-no-return"] {
            #expect(try HarnessMoveWords.stoppedReason(HarnessMoveSamples.record(name), name: "Lark") == "You stopped the move.")
        }
        let failed = try HarnessMoveSamples.record("status-aborted-check-failed")
        #expect(HarnessMoveWords.stoppedReason(failed, name: "Lark") == "It stopped while checking its memory can move.")
        let fixture = try HarnessMoveSamples.sample("status-unknown-step")
        let body = try #require(JSONSerialization.jsonObject(with: fixture.replies[0]) as? [String: Any])
        var raw = try #require(body["switch"] as? [String: Any])
        var steps = try #require(raw["steps"] as? [[String: Any]])
        let index = try #require(steps.firstIndex { $0["name"] as? String == "future_step" })
        steps[index]["state"] = "failed"
        steps[index]["message"] = "This server wording must not appear."
        raw["steps"] = steps
        raw["state"] = "aborted"
        raw["stopped"] = ["code": "future_code", "message": "Never show this either."]
        let move = try #require(try HarnessMoveWire.status(HarnessMoveSamples.data(["switch": raw])))
        #expect(HarnessMoveWords.stoppedReason(move, name: "Lark") == nil)
        let step = try #require(move.steps.first { $0.name == move.step })
        #expect(HarnessMoveWords.step(step, name: "Lark", harness: move.to.harness) == "One more step")
    }

    @Test func stalledCheckShowsTheAbortedOutcome() throws {
        let move = try HarnessMoveSamples.record("status-aborted-check-stalled")
        #expect(move.state == "aborted")
        #expect(HarnessMoveWords.stopped(name: "Lark") == "The move stopped. Lark carries on as before.")
        #expect(HarnessMoveWords.stoppedReason(move, name: "Lark") == "It stopped while checking its memory can move.")
    }

    /// Prefrontal's switch copies the Alfonso's code history (undo history and
    /// checkpoints) right after the history import. The person knows it as
    /// undo history, and the desktop says the same words.
    @Test func codeHistoryStepHasItsOwnWords() throws {
        let running = try HarnessMoveSamples.record("status-code-history")
        let step = try #require(running.steps.first { $0.name == "code_history" })
        #expect(HarnessMoveWords.step(step, name: "Lark", harness: "broca") == "Copying its undo history")
        let fixture = try HarnessMoveSamples.sample("status-code-history")
        let body = try #require(JSONSerialization.jsonObject(with: fixture.replies[0]) as? [String: Any])
        var raw = try #require(body["switch"] as? [String: Any])
        var steps = try #require(raw["steps"] as? [[String: Any]])
        let index = try #require(steps.firstIndex { $0["name"] as? String == "code_history" })
        steps[index]["state"] = "failed"
        raw["steps"] = steps
        let move = try #require(try HarnessMoveWire.status(HarnessMoveSamples.data(["switch": raw])))
        #expect(HarnessMoveWords.stoppedReason(move, name: "Lark") == "It stopped while copying its undo history.")
    }
}

/// Prefrontal's `agent.switch_targets` samples (tag `harness-switch-targets-v1`),
/// copied byte for byte with their `SHA256SUMS` and pinned in project.yml.
enum HarnessMoveTargetSamples {
    static let directory = HarnessMoveSamples.directory.deletingLastPathComponent()
        .appendingPathComponent("harness-switch-targets-v1", isDirectory: true)
    static let names = ["targets-agent-moving", "targets-antigravity-offered", "targets-model-runner",
                        "targets-move-unavailable", "targets-thalamus-opencode2"]
    static let order = ["opencode2", "claude-code", "antigravity", "broca"]

    static func sample(_ name: String) throws -> HarnessMoveSamples.Sample {
        try HarnessMoveSamples.sample(name, in: directory)
    }

    static func options(_ name: String) throws -> [HarnessMoveOption] {
        let sample = try sample(name)
        return try HarnessMoveWire.options(HarnessMoveSamples.reply(try #require(sample.replies.first), method: sample.method))
    }

    private static let openCode = HarnessMoveWords.Destination(harness: "opencode2", runner: "thalamus-harness", title: "OpenCode 2")
    private static let claudeCode = HarnessMoveWords.Destination(harness: "claude-code", runner: "thalamus-harness", title: "Claude Code")
    private static let antigravity = HarnessMoveWords.Destination(harness: "antigravity", runner: "thalamus-harness", title: "Antigravity")
    private static let modelRunner = HarnessMoveWords.Destination(harness: "broca", runner: "broca", title: "Model Runner")

    private static func offered(_ destination: HarnessMoveWords.Destination) -> HarnessMoveWords.TargetRow {
        .init(destination: destination, offered: true, current: false, note: nil)
    }

    private static func refused(_ destination: HarnessMoveWords.Destination, _ note: String,
                                current: Bool = false) -> HarnessMoveWords.TargetRow {
        .init(destination: destination, offered: false, current: current, note: note)
    }

    /// What the sheet shows for each sample, for a Fonso named Lark.
    static let rows: [String: [HarnessMoveWords.TargetRow]] = [
        "targets-thalamus-opencode2": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode), refused(antigravity, "Moving there isn’t supported yet."), offered(modelRunner),
        ],
        "targets-antigravity-offered": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode), offered(antigravity), offered(modelRunner),
        ],
        "targets-model-runner": [
            refused(openCode, "Moving there isn’t supported yet."),
            refused(claudeCode, "Moving there isn’t supported yet."),
            refused(antigravity, "Moving there isn’t supported yet."),
            refused(modelRunner, "Lark already runs on Model Runner.", current: true),
        ],
        "targets-agent-moving": [openCode, claudeCode, antigravity, modelRunner].map {
            Self.refused($0, "Not available right now.")
        },
        "targets-move-unavailable": [
            refused(openCode, "Lark already runs on OpenCode 2.", current: true),
            offered(claudeCode),
            refused(antigravity, "Moving there isn’t supported yet."),
            refused(modelRunner, "Not available on Studio right now. Model Runner isn’t ready for it."),
        ],
    ]
}

struct HarnessMoveConfirmationTests {
    /// Every move carries the whole history, as Desktop says it; only the last
    /// sentence differs, by whether a runner can export a chat off the
    /// destination yet.
    @Test func everyPairSaysTheWholeHistoryMovesAndOnlyTheEndingDiffers() {
        let start = "Lark pauses while its whole history moves to a new chat on "
        let middle = ". Its memory goes with it. Then it carries on there. Messages you send meanwhile wait and arrive afterwards. "
        let cases: [(HarnessMoveWords.Destination, String)] = [
            (.init(.claudeCode), "A second move brings it back."),
            (.init(.modelRunner), "It can\u{2019}t move off Model Runner yet."),
            (.init(harness: "antigravity", runner: "thalamus-harness", title: "Antigravity"), "It can\u{2019}t move off Antigravity yet."),
        ]
        for (destination, ending) in cases {
            let words = HarnessMoveWords.confirmation(name: "Lark", harness: destination, model: "Model X")
            #expect(words.title == "Move Lark to \(destination.title)?")
            #expect(words.body == start + destination.title + " with Model X" + middle + ending)
            #expect(words.move == "Move to \(destination.title)")
            #expect(!words.body.contains("summarized"))
        }
    }
}

struct HarnessMoveTargetsTests {
    @Test func everySampleReplaysThroughTheClientInTheComputersOrder() async throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: HarnessMoveTargetSamples.directory.path)
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
        #expect(held == HarnessMoveTargetSamples.names)
        let method = FedOperation.agentSwitchTargets.rawValue
        #expect(FedManagementClient.identityFreeOperations.contains(method))
        #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        let reasons: [String: [String?]] = [
            "targets-thalamus-opencode2": ["same_harness", nil, "harness_unsupported", nil],
            "targets-antigravity-offered": ["same_harness", nil, nil, nil],
            "targets-model-runner": ["harness_unsupported", "harness_unsupported", "harness_unsupported", "same_harness"],
            "targets-agent-moving": ["agent_moving", "agent_moving", "agent_moving", "agent_moving"],
            "targets-move-unavailable": ["same_harness", nil, "harness_unsupported", "move_unavailable"],
        ]
        for name in HarnessMoveTargetSamples.names {
            let sample = try HarnessMoveTargetSamples.sample(name)
            #expect(sample.method == method)
            // The recorded call checks the request body against the sample's.
            let options = try await HarnessMoveRecordedCall(sample: sample).harnessMoveOptions(agentID: HarnessMoveSamples.agentID)
            #expect(options.map(\.harness) == HarnessMoveTargetSamples.order, "\(name)")
            #expect(options.map(\.runnerModule) == ["thalamus-harness", "thalamus-harness", "thalamus-harness", "broca"], "\(name)")
            #expect(options.map(\.title) == ["OpenCode 2", "Claude Code", "Antigravity", "Model Runner"], "\(name)")
            #expect(options.map(\.reason) == reasons[name], "\(name)")
            #expect(options.map(\.offered) == options.map { $0.reason == nil }, "\(name)")
        }
    }

    @Test func eachSampleShowsItsReasonInPlainWords() throws {
        for name in HarnessMoveTargetSamples.names {
            let rows = HarnessMoveWords.targetRows(try HarnessMoveTargetSamples.options(name), from: .openCode, name: "Lark", computer: "Studio")
            #expect(rows == HarnessMoveTargetSamples.rows[name], "\(name)")
            #expect(rows.filter(\.current).count <= 1, "\(name)")
            for note in rows.compactMap(\.note) { #expect(!note.contains("_"), "\(name): \(note)") }
        }
    }

    /// A harness or refusal this build doesn't know keeps the computer's names
    /// and order, and a refusal with no words of its own reads "Not available right now.".
    @Test func unknownHarnessesAndReasonsStayListedWithNeutralWords() throws {
        let sample = try HarnessMoveTargetSamples.sample("targets-thalamus-opencode2")
        var reply = try #require(JSONSerialization.jsonObject(with: sample.replies[0]) as? [String: Any])
        var targets = try #require(reply["targets"] as? [[String: Any]])
        targets.append(["harness": "future-harness", "runnerModule": "future-runner", "title": "Future", "offered": true])
        for (index, reason) in ["future_refusal", "model_not_served", "invalid_params"].enumerated() {
            targets.append(["harness": "later-\(index)", "runnerModule": "later-runner", "title": "Later \(index)",
                            "offered": false, "reason": reason])
        }
        targets.append(["harness": "silent", "runnerModule": "later-runner", "title": "Silent", "offered": false])
        reply["targets"] = targets
        let options = try HarnessMoveWire.options(HarnessMoveSamples.reply(HarnessMoveSamples.data(reply), method: sample.method))
        #expect(options.map(\.harness) == HarnessMoveTargetSamples.order + ["future-harness", "later-0", "later-1", "later-2", "silent"])
        let base = HarnessMoveTargetSamples.order.count
        #expect(options[base].runnerModule == "future-runner")
        #expect(options[base + 1].reason == "future_refusal")
        let rows = HarnessMoveWords.targetRows(options, from: .openCode, name: "Lark", computer: "Studio")
        #expect(rows[base] == .init(destination: .init(harness: "future-harness", runner: "future-runner", title: "Future"),
                                 offered: true, current: false, note: nil))
        #expect(rows.dropFirst(base + 1).map(\.note) == Array<String?>(repeating: HarnessMoveWords.notAvailableYet, count: 4))
        #expect(rows.dropFirst(base + 1).allSatisfy { !$0.offered && !$0.current })
        #expect(HarnessMoveWords.notAvailableYet == "Not available right now.")
    }

    /// A `move_unavailable` row names the known modules its detail lists, each
    /// once, and leaves out ids this build has no name for; an unreadable
    /// detail keeps the row with the plain line.
    @Test func moveUnavailableNamesTheKnownMissingModules() throws {
        let sample = try HarnessMoveTargetSamples.sample("targets-move-unavailable")
        func line(_ detail: Any) throws -> String? {
            var reply = try #require(JSONSerialization.jsonObject(with: sample.replies[0]) as? [String: Any])
            var targets = try #require(reply["targets"] as? [[String: Any]])
            let index = try #require(targets.firstIndex { $0["reason"] as? String == "move_unavailable" })
            targets[index]["detail"] = detail
            reply["targets"] = targets
            let options = try HarnessMoveWire.options(HarnessMoveSamples.reply(HarnessMoveSamples.data(reply), method: sample.method))
            return HarnessMoveWords.targetRows(options, from: .openCode, name: "Lark", computer: "Studio")[index].note
        }
        let missing: [[String: Any]] = [["module": "broca", "operation": "a"], ["module": "magic-context", "operation": "b"],
                                        ["module": "broca", "operation": "c"], ["module": "not-a-module", "operation": "d"],
                                        ["module": "entorhinal", "operation": "e"]]
        let names = ["broca", "magic-context", "entorhinal"].compactMap(ModuleNames.knownName(for:))
        #expect(names.count == 3)
        #expect(try line(["missing": missing]) == "Not available on Studio right now. \(names[0]), \(names[1]) and \(names[2]) aren’t ready for it.")
        #expect(try line(["missing": [["module": "not-a-module"]]]) == "Not available on Studio right now.")
        #expect(try line(["missing": "unreadable"]) == "Not available on Studio right now.")
        #expect(try line(NSNull()) == "Not available on Studio right now.")
    }

    @Test func moveRefusalsNameTheComputer() {
        let destination = HarnessMoveWords.Destination(.claudeCode)
        #expect(HarnessMoveWords.refusal(code: "agent_unknown", name: "Lark", harness: destination,
                                         model: "Opus", computer: "Workshop") == "Lark isn't on Workshop.")
    }

    /// Computers without `agent.switch_targets`, or a failed read, keep the
    /// sheet's own list: every other harness this build knows, each offered.
    @Test func withoutTheReadTheSheetListsTheOtherKnownHarnesses() {
        let rows = HarnessMoveWords.targetRows(nil, from: .openCode, name: "Lark", computer: "Studio")
        #expect(rows == [
            .init(destination: .init(harness: "claude-code", runner: ChatRouting.Runner.thalamus, title: "Claude Code"),
                  offered: true, current: false, note: nil),
            .init(destination: .init(harness: "broca", runner: ChatRouting.Runner.broca, title: "Model Runner"),
                  offered: true, current: false, note: nil),
        ])
        #expect(HarnessMoveWords.targetRows(nil, from: .claudeCode, name: "Lark", computer: "Studio").map(\.destination.harness) == ["opencode2", "broca"])
    }
}

private struct HarnessMoveRecordedCall: ManagementClient {
    let sample: HarnessMoveSamples.Sample

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == sample.method)
        #expect(try HarnessMoveSamples.data(params) == sample.params)
        return try HarnessMoveSamples.reply(try #require(sample.replies.first), method: method)
    }
}
