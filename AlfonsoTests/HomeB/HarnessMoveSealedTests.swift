import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A move that keeps the chat's older messages where they were written, from
/// Agent Coordination's own recorded replies.
struct HarnessMoveSealedTests {
    private static let fixtures = HarnessMoveSamples.directory.deletingLastPathComponent()
    private static let notice = "If this Fonso's chat was ever summarized, the Fonso can't be archived or moved to another computer after this switch, until a later update. Everything else works as before."

    private func options(_ name: String, change: (inout [[String: Any]]) -> Void = { _ in }) throws -> [HarnessMoveOption] {
        let sample = try HarnessMoveSamples.sample(name, in: Self.fixtures.appendingPathComponent("harness-switch-targets-v2"))
        let recorded = try #require(sample.replies.first)
        var reply = try #require(JSONSerialization.jsonObject(with: recorded) as? [String: Any])
        var targets = try #require(reply["targets"] as? [[String: Any]])
        change(&targets)
        reply["targets"] = targets
        return try HarnessMoveWire.options(HarnessMoveSamples.reply(HarnessMoveSamples.data(reply), method: sample.method))
    }

    private func rows(_ options: [HarnessMoveOption], from: HarnessMoveWords.Harness = .openCode) -> [HarnessMoveWords.TargetRow] {
        HarnessMoveWords.targetRows(options, from: from, name: "Lark", computer: "Studio")
    }

    private func status(_ name: String) throws -> HarnessMoveRecord {
        try HarnessMoveSamples.record(name, in: Self.fixtures.appendingPathComponent("harness-switch-app-v2"))
    }

    @Test func theFirstSuchMoveShowsItsNoticeBeforeItStarts() throws {
        let first = rows(try options("targets-sealed-first")).filter(\.offered)
        #expect(first.map(\.destination.title) == ["Claude Code", "Antigravity", "Pi", "Model Runner"])
        for row in first {
            let words = HarnessMoveWords.confirmation(name: "Lark", harness: row.destination, model: "Model X")
            #expect(words.body.hasSuffix("\n\n" + Self.notice))
            #expect(words.body.contains("The older ones stay readable in this chat") && !words.body.contains("whole history"))
            #expect(!words.body.contains("can’t move off") && !words.body.contains("brings it back"))
        }
        let again = rows(try options("targets-sealed-again")).filter(\.offered)
        #expect(again.count == 4)
        for row in again {
            #expect(row.destination.keepsOlderMessages && row.destination.notice == nil)
            #expect(HarnessMoveWords.confirmation(name: "Lark", harness: row.destination, model: "Model X").body.hasSuffix("arrive afterwards."))
        }
    }

    @Test func aCopyKeepsItsWordsAndANoticeThatCannotBeShownStopsTheMove() throws {
        let copy = try #require(rows(try options("targets-sealed-first") { $0[1]["history"] = "copy"; $0[1]["notice"] = nil }).dropFirst().first)
        #expect(copy.offered && !copy.destination.keepsOlderMessages)
        #expect(HarnessMoveWords.confirmation(name: "Lark", harness: copy.destination, model: "Model X").body.contains("whole history"))
        for (notice, offered) in [(7 as Any, false), (["text": "later"], false), (NSNull(), true)] {
            let row = try #require(rows(try options("targets-sealed-first") { $0[1]["notice"] = notice }).dropFirst().first)
            #expect(row.offered == offered && row.destination.notice == nil)
        }
    }

    @Test func piAndModelRunnerCanBeLeftAndRefusalsSayWhy() throws {
        #expect(rows(try options("targets-sealed-from-pi"), from: .pi).first(where: \.current)?.destination.title == "Pi")
        #expect(rows(try options("targets-sealed-from-model-runner"), from: .modelRunner).filter(\.offered).count == 4)
        let unreadable = rows(try options("targets-sealed-parts-unreadable")).filter { !$0.current }
        #expect(unreadable.allSatisfy { !$0.offered && $0.note == "It can’t open Lark’s older messages." })
        for reason in ["source_unsupported", "destination_unsupported", "parts_unreadable", "compaction_unsupported"] {
            let code = "sealed_history_" + reason
            let note = rows(try options("targets-sealed-parts-unreadable") { $0[1]["reason"] = code }).dropFirst().first?.note
            #expect(note != nil && note != HarnessMoveWords.notAvailableYet, "\(code)")
            let words = HarnessMoveWords.refusal(code: code, name: "Lark", harness: .init(.pi), model: "Model X", computer: "Studio")
            #expect(words != "The move couldn't start." && !words.contains("_"), "\(code)")
        }
        // A computer without the list can move only between the harnesses it has always known.
        #expect(HarnessMoveWords.targetRows(nil, from: .openCode, name: "Lark", computer: "Studio").map(\.destination.harness)
            == ["claude-code", "broca"])
    }

    /// The chat itself can't move now, so every harness has the same reason. It stands once above them, before anybody presses Move.
    @Test(arguments: [
        ("needs-summary", "needs_summary", "Some of Lark’s older messages can’t come along to the other program before the chat’s history has been summarized again. "
            + "The summary is made automatically. Try again later."),
        ("damaged", "damaged", "Some of Lark’s older messages are missing or damaged, so the chat can’t move to another program. Lark goes on working in its current program."),
        ("blocked", "blocked", "Lark’s chat can’t move to another program right now. Try again later."),
    ])
    func whyAChatCannotMoveNowStandsOnceAboveTheList(_ file: String, _ reason: String, _ why: String) throws {
        let sample = try HarnessMoveSamples.sample("targets-sealed-" + file, in: Self.fixtures.appendingPathComponent("harness-switch-targets-0125-pretag"))
        let options = try HarnessMoveWire.options(HarnessMoveSamples.reply(try #require(sample.replies.first), method: sample.method))
        let others = rows(options).filter { !$0.current }
        #expect(others.map(\.destination.title) == ["Claude Code", "Antigravity", "Model Runner"])
        #expect(others.allSatisfy { !$0.offered && $0.note == nil })
        #expect(HarnessMoveWords.chatStays(options, name: "Lark") == why)
        #expect(HarnessMoveWords.refusal(code: "sealed_history_" + reason, name: "Lark", harness: .init(.pi), model: "Model X", computer: "Studio") == why)
        // A reason about one harness stays beside that one.
        #expect(HarnessMoveWords.chatStays(try self.options("targets-sealed-parts-unreadable"), name: "Lark") == nil)
    }

    /// The sheet reads the list itself. Its sentence stands above the harnesses, and none of them can be chosen.
    @MainActor @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], [UIUserInterfaceStyle.light, .dark])
    func theSheetSaysItAboveTheHarnesses(_ size: UIContentSizeCategory, _ style: UIUserInterfaceStyle) async throws {
        let sample = try HarnessMoveSamples.sample("targets-sealed-needs-summary", in: Self.fixtures.appendingPathComponent("harness-switch-targets-0125-pretag"))
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"{"agentId":"switch-app-head"}"#.utf8))
        let stage = try HiringRenderStage()
        defer { stage.close() }
        stage.window.overrideUserInterfaceStyle = style
        stage.window.traitOverrides.preferredContentSizeCategory = size
        let backing = stage.projectBackdrop()
        stage.show(backing)
        let sheet = HarnessMoveSheet(model: HarnessMoveModel(row: row, client: TargetsClient(sample: sample)), name: "Lark", from: .openCode, computer: "Studio")
        await stage.present(sheet, from: backing)
        let why = "Some of Lark’s older messages can’t come along"
        try #require(await WatchTestSupport.eventually { stage.texts(in: sheet.view).contains { $0.hasPrefix(why) } }, "\(stage.texts(in: sheet.view))")
        #expect(stage.texts(in: sheet.view).filter { $0.hasPrefix(why) }.count == 1)
        func buttons(_ view: UIView) -> [UIButton] { ((view as? UIButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        let targets = buttons(sheet.view).filter { $0.accessibilityIdentifier?.hasPrefix("harness-move-target-") == true }
        #expect(targets.count == 4 && targets.allSatisfy { !$0.isEnabled })
        guard let folder = try TestRenders.folder("harness-move") else { return }
        try await Task.sleep(for: .milliseconds(400))
        try stage.capture("stays" + (style == .dark ? "-dark" : "") + (size == .large ? "" : "-largest"), in: folder)
    }

    @Test func itsStepsHaveWordsAndCountMessages() throws {
        func line(_ name: String) throws -> String? {
            HarnessMoveWords.chatLine(try status(name), name: "Lark", now: Date(timeIntervalSince1970: 1_700_000_000))?.title
        }
        #expect(try line("status-seal-pending") == "Moving to Claude Code: Preparing older messages")
        #expect(try line("status-seal-running")
            == "Moving to Claude Code: Preparing older messages · 41,000 of 64,000")
        #expect(try line("status-sealed-hold") == "Moving to Claude Code: Pausing Lark")
        #expect(try line("status-sealed-export-without-summary") == "Moving to Claude Code: Collecting the current messages")
        #expect(try line("status-leave") == "Moving to Claude Code: Closing the old chat")
        #expect(try line("status-sealed-done") == nil && line("status-seal-cancelled") == nil)
        let steps = try status("status-seal-running").steps.map { HarnessMoveWords.step($0, name: "Lark", harness: "claude-code") }
        #expect(steps.contains("Bringing its history into Claude Code") && !steps.contains("One more step"))
    }

    /// Moves no longer list the copy of the undo history: the step before or
    /// after it stands in the chat instead. Every step they do list has words.
    @Test func noMoveListsTheUndoHistoryAnyMore() throws {
        let folder = Self.fixtures.appendingPathComponent("harness-switch-app-v2")
        let names = try HarnessMoveSamples.statusNames(in: folder)
        try #require(names.count > 25)
        for name in names {
            let move = try status(name)
            #expect(!move.steps.contains { $0.name == "code_history" }, "\(name)")
            guard name != "status-unknown-step" else { continue }
            let words = move.steps.map { HarnessMoveWords.step($0, name: "Lark", harness: move.to.harness) }
            #expect(!words.contains("One more step"), "\(name): \(words)")
        }
        #expect(try status("status-code-history").step == "move_memory")
        #expect(try status("status-sealed-start-without-memory").step == "start")
    }

    /// A part of CortexKit refused a step, before the move could no longer be undone and after. The page names
    /// the part, and never its technical words.
    @Test func aRefusedStepNamesThePartThatRefused() throws {
        let folder = Self.fixtures.appendingPathComponent("harness-switch-app-v2")
        let undone = try HarnessMoveSamples.record("status-aborted-step-refused", in: folder)
        #expect(undone.state == "aborted")
        #expect(HarnessMoveWords.stoppedReason(undone, name: "Lark")
            == "It stopped while preparing the new chat. Third-Party Harnesses refused that step.")
        let stuck = try HarnessMoveSamples.record("status-stuck-step-refused", in: folder)
        #expect(stuck.state == "stuck")
        #expect(HarnessMoveWords.stoppedReason(stuck, name: "Lark")
            == "It stopped while moving its memory. Context and Memory Manager refused that step.")
    }

    @Test func theStartSaysThatTheNoticeWasShown() async throws {
        let target = HarnessMoveTarget(harness: "pi", model: .init(provider: "a", model: "b", variant: nil))
        let client = StartRecorder()
        for shown in [true, false] { _ = try await client.startHarnessMove(agentID: "agent", to: target, noticeShown: shown) }
        let sent = await client.sent
        #expect(sent.map { $0["noticeShown"] as? Bool } == [true, nil])
        #expect(sent.allSatisfy { $0["harness"] as? String == "pi" && $0["agentId"] as? String == "agent" })
    }

    /// A start sent without `noticeShown` for a move that needs it is refused with
    /// `switch_notice_required`. This build sends `noticeShown` when it showed the
    /// notice, so the refusal stays on the sheet's generic line if it ever arrives.
    @Test func aStartRefusedForAMissingShownNoticeDecodesWithItsCode() async throws {
        let folder = Self.fixtures.appendingPathComponent("harness-switch-app-v2")
        let sample = try HarnessMoveSamples.sample("start-switch-notice-required", in: folder)
        let target = try JSONDecoder().decode(HarnessMoveTarget.self, from: sample.params)
        let client = RecordedStartRefusalClient(sample: sample)
        do {
            _ = try await client.startHarnessMove(agentID: HarnessMoveSamples.agentID, to: target, noticeShown: false)
            Issue.record("A start without noticeShown should have been refused")
        } catch {
            #expect(error.managementCode == "switch_notice_required")
            #expect(HarnessMoveWords.refusal(code: error.managementCode, name: "Lark",
                                             harness: .init(.claudeCode), model: "Claude", computer: "Studio")
                == "The move couldn't start.")
        }
    }
}

private struct RecordedStartRefusalClient: ManagementClient {
    let sample: HarnessMoveSamples.Sample

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == sample.method)
        #expect(try HarnessMoveSamples.data(params) == sample.params)
        return try HarnessMoveSamples.reply(try #require(sample.replies.first), method: method)
    }
}

private actor StartRecorder: ManagementClient {
    private(set) var sent: [[String: any Sendable]] = []

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        sent.append(params)
        return Data(#"{"switchId":"1"}"#.utf8)
    }
}

private struct TargetsClient: ManagementClient {
    let sample: HarnessMoveSamples.Sample

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == sample.method else { throw CocoaError(.featureUnsupported) }
        return try HarnessMoveSamples.reply(try #require(sample.replies.first), method: method)
    }
}
