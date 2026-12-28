import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// Another model for a Fonso, from the tap in the picker to what goes out, and the row of a change that waits.
@MainActor
struct ModelChangeTests {
    typealias Samples = ModelChangeSamples

    private struct Panel {
        let client = HeadModelFakeClient()
        let model: CreaturePanelModel
        let sheets = Box<[ModelChoosing.Sheet?]>([])

        @MainActor init(costs: Data?) async throws {
            client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
            client.setModel = .reply(try HeadModelWireTestsHelpers.setModelBody("changed"))
            if let costs { client.costs = { costs } }
            model = HeadModelWireTestsHelpers.model(client)
            let sheets = sheets
            model.change.onSheet = { sheets.value.append($0) }
            await model.panelOpened()
        }

        @MainActor func sentOne() async -> [String: any Sendable]? {
            _ = await WatchTestSupport.eventually { !client.sent.isEmpty }
            return client.sent.count == 1 ? client.sent[0] : nil
        }
    }

    private final class Box<Value> { var value: Value; init(_ value: Value) { self.value = value } }

    private static func state(_ content: [String: Any]) -> ChatListState { ChatListState(["content": content]) }
    private static let working: [String: Any] = ["activity": ["state": "busy"], "lastRun": ["runId": "run-1", "state": "active"]]

    /// An older computer refuses members that it doesn't know, so it gets the change as before.
    @Test func aComputerWithoutTheReadingGetsTheChangeAsBefore() async throws {
        let panel = try await Panel(costs: nil)
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(Samples.gpt)
        let sent = try #require(await panel.sentOne())
        #expect(Set(sent.keys) == ["agent_id", "model"] && panel.sheets.value.isEmpty)
    }

    @Test func outsideOfATurnItGoesOutAtOnce() async throws {
        let panel = try await Panel(costs: try Samples.costs())
        panel.model.take(Self.state(["activity": ["state": "idle"], "lastRun": ["runId": "run-1", "state": "completed"]]))
        await panel.model.choose(Samples.gpt)
        let sent = try #require(await panel.sentOne())
        // It counts from the next turn anyway, so nothing about a moment is said.
        #expect(Set(sent.keys) == ["agent_id", "model"] && panel.sheets.value.isEmpty)
        #expect((sent["model"] as? [String: any Sendable])?["variant"] as? String == "high")
    }

    @Test func inATurnItAsksAndSendsWhatThePersonSaw() async throws {
        let panel = try await Panel(costs: try Samples.costs())
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(Samples.gpt)
        #expect(await WatchTestSupport.eventually { panel.model.change.sheet != nil })
        let sheet = try #require(panel.model.change.sheet)
        #expect(sheet.buttons.map(\.id) == [.now, .afterTurn, .cancel] && panel.client.sent.isEmpty)
        panel.model.change.press(.now)
        let sent = try #require(await panel.sentOne())
        #expect(sent["model_from"] as? String == "next_step" && sent["model_basis"] as? String == "basis-1")
        #expect(panel.sheets.value.last == .some(nil) && panel.model.change.sheet == nil)
    }

    @Test func aChangeThatCostsNothingOpensNothing() async throws {
        let panel = try await Panel(costs: try Samples.costs(ask: false))
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(Samples.gpt)
        let sent = try #require(await panel.sentOne())
        #expect(sent["model_from"] as? String == "next_step" && panel.sheets.value.isEmpty)
    }

    // MARK: Agent Coordination's recordings

    private static func recorded(_ name: String) throws -> (params: [String: Any], reply: Data) {
        let url = TestFolders.fixtures.appendingPathComponent("runner-head-set-model-v1/\(name).json")
        let file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let request = try #require(file["request"] as? [String: Any]), params = try #require(request["params"] as? [String: Any])
        return (params, try JSONSerialization.data(withJSONObject: try #require(file["reply"])))
    }

    /// Goes from the pick to the change with a recorded reading of the costs. Gives what the app asked and sent back as it would leave.
    private func play(costs: String, press: ModelChoosing.Button.ID?) async throws -> [String: Any] {
        let (asked, answer) = try Self.recorded(costs), model = try #require(asked["model"] as? [String: Any])
        let pick = HeadModelPick(provider: try #require(model["provider"] as? String), model: try #require(model["model"] as? String),
                                 variant: model["variant"] as? String, serviceTier: model["service_tier"] as? String)
        let agent = try #require(asked["agent_id"] as? String)
        #expect(NSDictionary(dictionary: HeadModelWire.costsParams(agentID: agent, pick: pick)) == NSDictionary(dictionary: asked))
        let panel = try await Panel(costs: answer)
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(pick)
        if let press {
            #expect(await WatchTestSupport.eventually { panel.model.change.sheet != nil })
            panel.model.change.press(press)
        }
        var sent: [String: Any] = try #require(await panel.sentOne())
        sent["agent_id"] = agent
        return sent
    }

    @Test func theRecordedCostsLeadToTheRecordedChange() async throws {
        let sent = try await play(costs: "costs", press: .now)
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: try Self.recorded("next-step").params))
        let after = try await play(costs: "costs", press: .afterTurn)
        #expect(NSDictionary(dictionary: after) == NSDictionary(dictionary: try Self.recorded("next-run").params))
        for name in ["next-step", "next-run", "next-run-because-old-basis", "unsupported"] {
            #expect(try HeadModelWire.setModelReply(try Self.recorded(name).reply).changed, "\(name)")
        }
    }

    /// The Fonso's program can't change the model inside of a turn, so there's nothing to ask, and nothing about a moment to promise.
    @Test func aProgramThatCantChangeInATurnIsNotAskedAbout() async throws {
        let sent = try await play(costs: "costs-unsupported", press: nil)
        #expect(sent["model_from"] as? String == "next_run" && sent["model_basis"] == nil)
    }

    /// The first reading hangs, and the person picks another model. Its late answer must not decide about the second pick.
    @Test func aLateAnswerForAnEarlierPickChangesNothing() async throws {
        let panel = try await Panel(costs: nil), gate = AsyncStream<Void>.makeStream()
        let free = try Samples.costs(ask: false), asks = try Samples.costs(), calls = Counter()
        panel.client.costs = {
            guard await calls.next() == 1 else { return asks }
            for await _ in gate.stream {}
            return free
        }
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(Samples.opus)
        #expect(await WatchTestSupport.eventually { await calls.count == 1 })
        await panel.model.choose(Samples.gpt)
        #expect(await WatchTestSupport.eventually { panel.model.change.sheet != nil })
        gate.continuation.finish()
        await WatchTestSupport.settle()
        #expect(panel.model.change.sheet != nil && panel.client.sent.isEmpty)
    }

    private actor Counter {
        private(set) var count = 0
        func next() -> Int { count += 1; return count }
    }

    @Test func theTurnEndsWhileTheSheetIsOpen() async throws {
        let panel = try await Panel(costs: try Samples.costs())
        panel.model.take(Self.state(Self.working))
        await panel.model.choose(Samples.gpt)
        #expect(await WatchTestSupport.eventually { panel.model.change.sheet != nil })
        panel.model.take(Self.state(["activity": ["state": "idle"], "lastRun": ["runId": "run-1", "state": "completed"]]))
        #expect(panel.model.change.sheet?.buttons.map(\.id) == [.change, .cancel] && panel.client.sent.isEmpty)
        panel.model.change.leave()
        #expect(panel.model.change.sheet == nil && panel.client.sent.isEmpty)
    }

    @Test func aWaitingChangeHasARowThatOpensItsSheetAndCanBeTakenBack() async throws {
        let panel = try await Panel(costs: try Samples.costs())
        var content = Self.working
        content["modelChange"] = Samples.change()
        panel.model.take(Self.state(content))
        let waiting = try #require(panel.model.content.waiting)
        #expect(waiting.running == Samples.opus && !waiting.row.problem)
        #expect(CauseText().string(waiting.row.text).hasSuffix("at the end of the turn"))
        let view = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 370, height: 300))
        var taps = 0, keeps = 0
        (view.onWaiting, view.onKeepModel) = ({ taps += 1 }, { keeps += 1 })
        view.configure(panel.model.content)
        view.layoutIfNeeded()
        #expect(view.shownModelLine?.contains("xhigh") == true, "the model that still answers")
        #expect(!view.waitingButton.isHidden && view.waitingButton.bounds.height >= 34 && view.pendingLabel.text == CauseText().string(waiting.row.text))
        view.waitingButton.sendActions(for: .touchUpInside)
        let keep = try #require(view.waitingButton.accessibilityCustomActions?.first)
        #expect(keep.actionHandler?(keep) == true && taps == 1 && keeps == 1)

        panel.model.openWaitingChange()
        #expect(await WatchTestSupport.eventually { panel.model.change.sheet?.buttons.map(\.id) == [.now, .keep, .close] })
        panel.model.change.leave()
        #expect(panel.model.change.sheet == nil && panel.client.sent.isEmpty)
        await panel.model.keepRunningModel()
        let sent = try #require(await panel.sentOne()), model = try #require(sent["model"] as? [String: any Sendable])
        #expect(sent["model_from"] as? String == "next_run" && model["model"] as? String == Samples.opus.model)

        // The change has happened, and the row goes.
        panel.model.take(Self.state(Self.working))
        view.configure(panel.model.content)
        #expect(panel.model.content.waiting == nil && view.waitingButton.isHidden)
    }

    /// A change that was tried and didn't happen says why, in the words that all apps share, and stands out.
    @Test func aFailedChangeSaysWhy() throws {
        let cause: [String: any Sendable] = ["module": "insula", "code": "sign_in_ended", "group": "sign_in", "values": ["provider": ["id": "openai"]]]
        let change = try #require(WaitingModelChange(Samples.change(failed: ["atMs": 1_798_420_000_000, "causes": [cause]])))
        let row = try #require(ModelChoosing.row(change: change.raw, facts: Samples.facts(Samples.running)))
        #expect(row.problem && CauseText().string(row.text)
            == "Not changed to GPT-5.6 · high: The sign-in for OpenAI has ended. The next turn tries it again.")
        let view = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 370, height: 400))
        view.configure(.init(topRow: .switchable(Samples.gpt), pendingChange: true, waiting: .init(running: change.running, row: row),
                             context: .unavailable(code: nil)))
        view.layoutIfNeeded()
        #expect(view.pendingLabel.textColor == PaperPalette.warning)
        let label = view.pendingLabel
        #expect(label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 1)
    }

    @Test func theTurnThatAChangeMeets() {
        func turn(_ content: [String: Any]) -> ModelChoosing.Facts.Turn { Self.state(content).turnToChange }
        let busy = ["state": "busy"], idle = ["state": "idle"]
        #expect(turn(["activity": idle, "lastRun": ["runId": "r", "state": "completed"]]) == .none)
        #expect(turn(["activity": busy, "lastRun": ["runId": "r", "state": "active"]]) == .running(runID: "r"))
        // The new turn has begun, but only the last one is known by its name.
        #expect(turn(["activity": busy, "lastRun": ["runId": "old", "state": "completed"]]) == .running(runID: nil))
        #expect(turn(["activity": idle, "lastRun": ["runId": "r", "state": "paused", "reason": "account_limit", "resumeNotBeforeMs": 9]])
            == .waitingForLimit(runID: "r", resetsAtMs: 9))
        #expect(turn(["activity": idle, "lastRun": ["runId": "r", "state": "paused", "reason": "spend_limit"]]) == .running(runID: "r"))
    }
}
