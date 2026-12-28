import Testing
import UIKit
import SubcFed
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct HarnessMoveRouterTests {
    @Test func dismissesEveryStageUsingItsRealCancelOrClose() async throws {
        let host = try await Host()
        defer { host.close() }
        try await host.open()
        #expect(host.control(id: "harness-move-target-opencode2") == nil)
        try await host.tap(id: "harness-move-cancel")
        try await host.waitUntilClosed()

        try await host.open()
        try await host.tap(id: "harness-move-target-broca")
        try #require(await WatchTestSupport.eventually { await host.client.choiceRequests == ["broca:broca"] })
        try await host.tap(id: "head-model-picker-back")
        try await host.tap(id: "harness-move-target-claude-code")
        try #require(await WatchTestSupport.eventually { await host.client.choiceRequests.count == 2 })
        try await host.tap(id: "head-model-picker-search")
        try await host.tap(id: "harness-move-models-close")
        try await host.waitUntilClosed()

        try await host.openConfirm()
        #expect(host.words.contains("Move Lark to Claude Code?"))
        try await host.tap(id: "harness-move-confirm-cancel")
        try await host.waitUntilClosed()
        #expect(await host.client.starts.isEmpty)
        #expect(await host.client.choiceRequests == ["broca:broca", "thalamus-harness:claude-code", "thalamus-harness:claude-code"])
    }

    @Test func aFilteredModelKeepsItsProviderAndBillingThroughConfirmation() async throws {
        let client = HarnessMoveScreenComputer(modelCatalog: (choices: Data(#"""
            {"catalog_version":"test","runner_module":"thalamus-harness","models":[
                {"provider":"bundle","model":"r1","billing":"subscription"},
                {"provider":"metered","model":"r2","billing":"per_token"}
            ]}
            """#.utf8), names: Data(#"""
            {"models":{
                "bundle/r1":{"name":"Shared Model","provider":"Bundle"},
                "metered/r2":{"name":"Shared Model","provider":"Metered Models"}
            }}
            """#.utf8)))
        let host = try await Host(client: client)
        defer { host.close() }
        try await host.open()
        try await host.tap(id: "harness-move-target-claude-code")
        try #require(await WatchTestSupport.eventually { host.modelPicker?.names.count == 2 })
        let picker = try #require(host.modelPicker)
        picker.searchField.text = "metered"
        picker.applyFilter()
        #expect(picker.shownChoices.map(\.modelID) == ["metered/r2"])
        try #require(await WatchTestSupport.eventually {
            picker.layoutIfNeeded()
            picker.scrollView.layoutIfNeeded()
            return picker.rows.first?.choice.modelID == "metered/r2"
        })
        let row = try #require(picker.rows.first)
        #expect(row.nameLabel.text == "Shared Model")
        #expect(row.captionLabel.text == "Metered Models · Pay per token")
        #expect(row.nameLabel.accessibilityValue == "Metered Models · Pay per token")

        try await host.tap(id: "head-model-row-metered/r2")
        #expect(host.words.contains { $0.contains("with Shared Model · Metered Models · Pay per token.") })
        #expect(await client.starts.isEmpty)
        await client.setStartReply(try HarnessMoveSamples.sample("start-model-not-served").replies[0])
        try await host.tap(id: "harness-move-confirm-move")
        try #require(await WatchTestSupport.eventually { host.refusal?.text == "Claude Code doesn't offer Shared Model." })
        let request = try #require(await client.starts.first)
        #expect(try JSONDecoder().decode(HarnessMoveTarget.self, from: request)
            == HarnessMoveTarget(harness: "claude-code", model: .init(provider: "metered", model: "r2", variant: nil)))
    }

    @Test func catalogRefusalHidesTheMoveEntryButNotTheHarnessAndModel() async throws {
        let host = try await Host(client: HarnessMoveScreenComputer(granted: false))
        defer { host.close() }
        #expect(host.control(label: "Move to another harness…") == nil)
        #expect(host.words.contains("OpenCode 2"))
        #expect(host.words.contains("Claude Opus 4.5"))
        #expect(await host.client.starts.isEmpty)
    }

    @Test func visibleReadersShareTheWatchAndTheChatProjection() async throws {
        let client = HarnessMoveScreenComputer()
        let source = try Host.source(client: client)
        let reader = source.harnessMove
        #expect(await client.watchOpens == 0)
        reader.setChatVisible(true)
        try #require(await WatchTestSupport.eventually { await client.watchOpens == 1 })
        reader.setDetailsVisible(true)
        let fixture = try HarnessMoveSamples.sample("switch-status-watch")
        await client.update(fixture.replies[2])
        try #require(await WatchTestSupport.eventually {
            reader.chatLine?.title == "Moving to Claude Code: Summarizing its history"
        })
        #expect(reader.chatLine?.tone == .running)
        reader.setDetailsVisible(false)
        #expect(!client.updates.cancelCalled)
        #expect(await client.watchOpens == 1)
        reader.setChatVisible(false)
        try #require(await WatchTestSupport.eventually { client.updates.cancelCalled || client.updates.readerStopped })
        #expect(reader.chatLine == nil)
    }

    @Test(arguments: ["light", "dark", "largest"])
    func recordedConfirmAndRefusalsRenderInEveryAppearance(_ appearance: String) async throws {
        let host = try await Host(appearance: appearance)
        defer { host.close() }
        try await host.openConfirm()
        try host.capture("confirm")
        let refusals = [
            "agent-moving": "Lark is moving to another computer. Try again once it's there.",
            "agent-archived": "Lark is archived.",
            "switch-in-progress": "Lark is already moving to another harness.",
            "same-harness": "Lark already runs on Claude Code.",
            "harness-unsupported": "Lark can't move to Claude Code from here.",
            "model-not-served": "Claude Code doesn't offer Claude Opus 5.5.",
            "move-unavailable": "Moving to another harness isn't ready on Studio yet.",
            "agent-unknown": "Lark isn't on Studio.",
            "store-unavailable": "The computer couldn't start the move just now. Try again in a moment.",
            "move-check-unavailable": "Context and Memory Manager couldn't check the move just now. Try again in a moment.",
            "invalid-params": "The move couldn't start.",
        ]
        for (sample, expected) in refusals.sorted(by: { $0.key < $1.key }) {
            await host.client.setStartReply(try HarnessMoveSamples.sample("start-\(sample)").replies[0])
            try await host.tap(id: "harness-move-confirm-move")
            try #require(await WatchTestSupport.eventually { host.refusal?.text == expected })
            #expect(host.control(id: "harness-move-confirm-move")?.isEnabled == true)
            #expect(host.control(id: "harness-move-confirm-cancel")?.isEnabled == true)
            host.scrollSheetToTop()
            try host.capture("refused-\(sample)")
        }
        await host.client.setStartReply(try HarnessMoveSamples.sample("start").replies[0])
        try await host.tap(id: "harness-move-confirm-move")
        try await host.waitUntilClosed()
        #expect(await host.client.starts.count == refusals.count + 1)
        try await host.openConfirm(harness: "broca")
        #expect(host.words.contains { $0.hasSuffix("It can\u{2019}t move off Model Runner yet.") })
        try host.capture("confirm-model-runner")
        try await host.tap(id: "harness-move-confirm-cancel")
        try await host.waitUntilClosed()
    }

    @Test(arguments: ["light", "dark", "largest"])
    func recordedProgressAndEndingsRenderInEveryAppearance(_ appearance: String) async throws {
        let host = try await Host(appearance: appearance)
        defer { host.close() }
        let watch = try HarnessMoveSamples.sample("switch-status-watch")
        let running = try #require(try HarnessMoveWire.status(watch.replies[2]))
        try await host.updateMove(watch.replies[2], expected: running)
        try host.capture("status-wrap-up-running")
        // The recorded running notice came before the first summary result.
        // Exercise the same watch decoder with wrap-up progress figures.
        let body = try #require(JSONSerialization.jsonObject(with: watch.replies[2]) as? [String: Any])
        var raw = try #require(body["switch"] as? [String: Any])
        var steps = try #require(raw["steps"] as? [[String: Any]])
        let wrapUp = try #require(steps.firstIndex { $0["name"] as? String == "wrap_up" })
        steps[wrapUp]["progress"] = ["state": "running", "wrapup": ["done_messages": 340, "total_messages": 880]]
        raw["steps"] = steps
        let figures = try HarnessMoveSamples.data(["kind": "changes", "switch": raw])
        try await host.updateMove(figures, expected: #require(try HarnessMoveWire.status(figures)))
        try host.capture("status-wrap-up-running-figures")
        let names = try HarnessMoveSamples.statusNames()
        let opened = names.filter { !$0.hasPrefix("status-aborted") && $0 != "status-done" }
        for name in opened + ["status-done", "status-aborted-check-failed", "status-aborted-cancelled"] {
            let sample = try HarnessMoveSamples.sample(name)
            let move = try HarnessMoveSamples.record(name)
            try await host.updateMove(sample.replies[0], expected: move)
            try host.capture(name)
            if appearance != "largest" {
                switch name {
                case "status-hold-waiting": #expect(host.words.contains("Waiting to pause the chat"))
                case "status-hold-blocked": #expect(host.words.contains("Waiting for a tool call to finish"))
                case "status-wrap-up-waiting": #expect(host.words.contains { $0.hasPrefix("Waits until ") && $0.hasSuffix(" · 8 of 20") })
                case "status-done": #expect(host.words.contains("Lark now runs on Model Runner."))
                case "status-aborted-check-failed": #expect(host.words.contains("It stopped while checking its memory can move."))
                case "status-aborted-cancelled": #expect(host.words.contains("You stopped the move."))
                case "status-unknown-step": #expect(host.words.contains("One more step"))
                default: break
                }
            }
            if name == "status-stuck-timed-out" {
                await host.client.setStartReply(try HarnessMoveSamples.sample("start").replies[0])
                try await host.tap(label: "Try again")
                try #require(await WatchTestSupport.eventually { await !host.client.starts.isEmpty })
                let retry = try #require(await host.client.starts.last)
                #expect(try JSONDecoder().decode(HarnessMoveTarget.self, from: retry) == move.to)
            }
        }

        let cleaningUp = try HarnessMoveSamples.sample("cancel-chain-started").replies[0]
        let cleaningUpMove = try #require(try HarnessMoveWire.status(cleaningUp))
        try await host.updateMove(cleaningUp, expected: cleaningUpMove)
        #expect(host.control(label: "Stop the move") == nil)
        try host.capture("status-cancel-cleanup")

        let pending = try HarnessMoveSamples.record("status-pending")
        try await host.updateMove(HarnessMoveSamples.sample("status-pending").replies[0], expected: pending)
        await host.client.setCancelReply(try HarnessMoveSamples.sample("cancel-before-point-of-no-return").replies[0])
        try await host.tap(label: "Stop the move", progress: true)
        try #require(await WatchTestSupport.eventually { host.source.harnessMove.detailsMove?.state == "aborted" })
        #expect(await host.client.cancelled == [pending.switchId])
        #expect(host.source.harnessMove.chatLine == nil)
        host.page.setSceneState(.background)
        #expect(host.source.harnessMove.detailsMove == nil)
    }

    @Test(arguments: ["open", "absent", "read-failed"])
    func lostStartReplyChecksStatusOnceBeforeClosingOrShowingARefusal(_ status: String) async throws {
        let host = try await Host()
        defer { host.close() }
        try await host.openConfirm()
        let before = await host.client.statusReads
        let failure: any Error = status == "absent" ? URLError(.networkConnectionLost) : FedFailure.indeterminateMutation
        let open = try HarnessMoveSamples.sample("status-hold-running").replies[0]
        await host.client.loseStartReply(failure, status: status == "open" ? open : nil, failRead: status == "read-failed")
        try await host.tap(id: "harness-move-confirm-move")

        try #require(await WatchTestSupport.eventually {
            let reads = await host.client.statusReads
            return reads > before || host.refusal != nil
        })
        #expect(await host.client.statusReads == before + 1)
        #expect(host.refusal == nil)
        #expect(host.control(id: "harness-move-confirm-move")?.isEnabled == false)
        #expect(host.control(id: "harness-move-confirm-cancel")?.isEnabled == false)

        await host.client.releaseStatusRead()
        if status == "open" {
            try await host.waitUntilClosed()
            #expect(host.source.harnessMove.detailsMove?.state == "running")
        } else {
            try #require(await WatchTestSupport.eventually { host.refusal?.text == "The move couldn't start." })
            #expect(host.control(id: "harness-move-confirm-move")?.isEnabled == true)
            try await host.tap(id: "harness-move-confirm-cancel")
            try await host.waitUntilClosed()
        }
        #expect(await host.client.statusReads == before + 1)
        #expect(await host.client.starts.count == 1)
    }

    @Test(arguments: ["light", "dark", "largest"])
    func fleetRowDrawsMovingOnHomeWithoutASwitchStatusWatch(_ appearance: String) async throws {
        let client = HarnessMoveScreenComputer()
        let source = try Host.source(client: client)
        let sample = try HarnessMoveSamples.sample("fleet-status-watch")
        var reducer = FleetStatusWatch()
        let open = try #require(try reducer.apply(sample.replies[0])?.first)
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: Data(#"{"agentId":"switch-app-head","displayName":"Lark","role":"assistant","tag":"fixture","labels":[]}"#.utf8))
        source.update(row: AgentFleetRow(identity: identity, core: open), needsYou: [], creature: nil)
        let board = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = appearance == "dark" ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = appearance == "largest" ? .accessibilityExtraExtraExtraLarge : .large
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        func showsMoving() -> Bool {
            window.layoutIfNeeded()
            return AgentDetailsTestPage.labels(in: board.view).contains { $0.text == "Moving to Claude Code" }
        }
        try #require(await WatchTestSupport.eventually { showsMoving() })
        #expect(await client.watchOpens == 0)
        if let folder = try TestRenders.folder("harness-move/\(appearance)") {
            let image = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(image.png, named: "home-moving")
            try image.writeAccessibility(to: folder, named: "home-moving")
        }
        let closed = try #require(try reducer.apply(sample.replies[1])?.first)
        source.update(row: AgentFleetRow(identity: identity, core: closed), needsYou: [], creature: nil)
        try #require(await WatchTestSupport.eventually { !showsMoving() })
    }

    @Test func racingStopRefreshesTheCardAndClearsItsNoticeOnTheNextChange() async throws {
        let host = try await Host()
        defer { host.close() }
        try await host.updateMove(HarnessMoveSamples.sample("status-pending").replies[0],
                                  expected: HarnessMoveSamples.record("status-pending"))
        await host.client.setCancelReply(try HarnessMoveSamples.sample("cancel-switch-not-cancellable").replies[0])
        await host.client.setReadReply(try HarnessMoveSamples.sample("status-first-view").replies[0])
        try await host.tap(label: "Stop the move", progress: true)
        try #require(await WatchTestSupport.eventually { host.source.harnessMove.stopNotice == HarnessMoveWords.stopTooLate })
        #expect(host.source.harnessMove.detailsMove?.cancellable == false)
        try await host.updateMove(HarnessMoveSamples.sample("status-done").replies[0], expected: HarnessMoveSamples.record("status-done"))
        #expect(host.source.harnessMove.stopNotice == nil)
    }

    /// The sheet lists what `agent.switch_targets` says, in its order and with
    /// its titles. A harness the computer would refuse shows greyed with one
    /// plain sentence, and the one the Fonso runs on reads as current.
    @Test(arguments: HarnessMoveTargetSamples.names)
    func theSheetListsTheComputersTargets(_ name: String) async throws {
        let sample = try HarnessMoveTargetSamples.sample(name)
        let client = HarnessMoveScreenComputer(targets: .reply(sample.replies[0]))
        let host = try await Host(client: client)
        defer { host.close() }
        try await host.open()
        let expected = try #require(HarnessMoveTargetSamples.rows[name])
        let ids = HarnessMoveTargetSamples.order.map { "harness-move-target-\($0)" }
        try #require(await WatchTestSupport.eventually { host.targetIDs == ids })
        try host.capture(name)
        for (id, row) in zip(ids, expected) {
            let button = try #require(host.control(id: id) as? UIButton)
            #expect(button.configuration?.title == row.destination.title, "\(name) \(id)")
            #expect(button.configuration?.subtitle == row.note, "\(name) \(id)")
            #expect(button.isEnabled == row.offered, "\(name) \(id)")
            #expect(button.accessibilityTraits.contains(.selected) == row.current, "\(name) \(id)")
        }
        #expect(await client.targetReads >= 1)
        if expected[1].offered {
            try await host.tap(id: "harness-move-target-claude-code")
            try #require(await WatchTestSupport.eventually { await client.choiceRequests == ["thalamus-harness:claude-code"] })
            try await host.tap(id: "head-model-picker-back")
            try #require(await WatchTestSupport.eventually { host.targetIDs == ids })
        }
        try await host.tap(id: "harness-move-cancel")
        try await host.waitUntilClosed()
        #expect(await client.starts.isEmpty)
    }

    /// The first move that keeps the older messages where they were written:
    /// the person reads the computer's notice before the Move button, and only
    /// then does the start say that it was shown.
    @Test(arguments: ["light", "largest"])
    func aMoveThatKeepsOlderMessagesShowsItsNoticeFirst(_ appearance: String) async throws {
        let targets = try HarnessMoveSamples.sample("targets-sealed-first", in: HarnessMoveSamples.directory
            .deletingLastPathComponent().appendingPathComponent("harness-switch-targets-v2"))
        let client = HarnessMoveScreenComputer(targets: .reply(targets.replies[0]))
        let host = try await Host(appearance: appearance, client: client)
        defer { host.close() }
        try await host.open()
        try #require(await WatchTestSupport.eventually { host.targetIDs.contains("harness-move-target-pi") })
        try host.capture("sealed-harnesses")
        try await host.tap(id: "harness-move-target-claude-code")
        try await host.tap(id: "head-model-row-anthropic/claude-opus-5-5")
        try #require(await WatchTestSupport.eventually { host.control(id: "harness-move-confirm-move") != nil })
        host.scrollSheetToTop()
        try host.capture("sealed-confirm")
        let words = host.words.joined(separator: "\n")
        #expect(words.contains("The older ones stay readable in this chat"))
        #expect(words.contains("the Fonso can't be archived or moved to another computer"))
        #expect(await client.starts.isEmpty)
        await client.setStartReply(try HarnessMoveSamples.sample("start").replies[0])
        try await host.tap(id: "harness-move-confirm-move")
        try await host.waitUntilClosed()
        let start = try #require(await client.starts.first)
        #expect((try JSONSerialization.jsonObject(with: start) as? [String: Any])?["noticeShown"] as? Bool == true)
    }

    /// The fallback for computers without `agent.switch_targets`, and for a
    /// failed read: the sheet lists every other harness this build knows.
    @Test(arguments: ["missing", "read-failed"])
    func withoutTheTargetsReadTheSheetKeepsItsOwnList(_ state: String) async throws {
        let client = HarnessMoveScreenComputer(targets: state == "missing" ? .missing : .fails)
        let host = try await Host(client: client)
        defer { host.close() }
        try await host.open()
        if state == "read-failed" {
            try #require(await WatchTestSupport.eventually { await client.targetReads >= 1 })
            await WatchTestSupport.settle()
        }
        let ids = ["harness-move-target-claude-code", "harness-move-target-broca"]
        try #require(await WatchTestSupport.eventually { host.targetIDs == ids })
        for id in ids {
            let button = try #require(host.control(id: id) as? UIButton)
            #expect(button.isEnabled)
            #expect(button.configuration?.subtitle == nil)
        }
        #expect(host.control(id: "harness-move-target-opencode2") == nil)
        if state == "missing" { #expect(await client.targetReads == 0) }
        try await host.tap(id: "harness-move-cancel")
        try await host.waitUntilClosed()
    }
}
