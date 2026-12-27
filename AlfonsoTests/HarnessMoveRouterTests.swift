import Testing
import UIKit
import SubcFed
@testable import Alfonso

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
                case "status-hold-blocked": #expect(host.words.contains("Waiting for a tool call"))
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
            .deletingLastPathComponent().appendingPathComponent("harness-switch-targets-v2-1224-pretag"))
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

@MainActor private final class Host {
    let client: HarnessMoveScreenComputer
    let source: AgentPageSource
    let page: DetailsScreen
    let window: UIWindow
    private let previous: UIWindow?
    private let appearance: String
    private let restoreAnimations: Bool

    init(appearance: String = "light", client: HarnessMoveScreenComputer = HarnessMoveScreenComputer()) async throws {
        self.client = client
        self.appearance = appearance
        source = try Self.source(client: client)
        let route = DetailsRoute(computerKey: client.computerID, harness: HarnessMoveWords.Harness.openCode.rawValue, session: "sample",
                                 agentName: "Lark", tint: source.tint, agentID: source.agentID, requestedTab: .setup)
        page = DetailsScreen(route: route, steps: nil, context: nil, sceneState: .foregroundActive,
                             now: { Date(timeIntervalSince1970: 1_700_000_000) },
                             agents: DetailsAgents(source: source, fleet: [source.row], face: { _ in nil },
                                                  read: { try await client.agentDetails(agentId: $0, limit: 1) }))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = appearance == "dark" ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = appearance == "largest" ? .accessibilityExtraExtraExtraLarge : .large
        restoreAnimations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        let navigation = RootNavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        do {
            try #require(await WatchTestSupport.eventually {
                let ready = await client.watchOpens > 0 && client.granted == self.source.harnessMove.startOffered
                self.window.layoutIfNeeded()
                return ready && (client.granted ? self.control(label: HarnessMoveWords.open) != nil : self.words.contains("Model"))
            })
        } catch {
            close()
            throw error
        }
    }

    static func source(client: HarnessMoveScreenComputer) throws -> AgentPageSource {
        let fleet = try HarnessMoveSamples.sample("fleet-status")
        let body = try #require(JSONSerialization.jsonObject(with: fleet.replies[0]) as? [String: Any])
        let agents = try #require(body["agents"] as? [[String: Any]])
        var row = try #require(agents.first)
        row.removeValue(forKey: "switch")
        row["displayName"] = "Lark"
        row["activity"] = "idle"
        let record = try JSONDecoder().decode(AgentFleetRow.self, from: HarnessMoveSamples.data(row))
        let source = AgentPageSource(row: record, client: client)
        source.setHolderName("Studio")
        let tintSample = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { painter in
            UIColor.systemPink.setFill()
            painter.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
            let image = UIImage(systemName: "hare.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            image?.draw(in: CGRect(x: 12, y: 14, width: 48, height: 44))
        }
        source.update(row: record, needsYou: [], creature: tintSample)
        return source
    }

    private var sheet: UIView? { page.presentedViewController?.viewIfLoaded }
    var modelPicker: HeadModelPickerView? { sheet.flatMap { AgentDetailsTestPage.first(HeadModelPickerView.self, in: $0) } }
    var words: [String] { descendants(of: sheet ?? page.view).compactMap { ($0 as? UILabel)?.text } }
    var refusal: UILabel? { sheet.flatMap { root in descendants(of: root).first { $0.accessibilityIdentifier == "harness-move-refusal" } as? UILabel } }
    /// The move sheet's harness rows, top to bottom.
    var targetIDs: [String] {
        window.layoutIfNeeded()
        guard let sheet else { return [] }
        return descendants(of: sheet).compactMap(\.accessibilityIdentifier).filter { $0.hasPrefix("harness-move-target-") }
    }

    func close() {
        page.setSceneState(.background)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        UIView.setAnimationsEnabled(restoreAnimations)
    }

    func open() async throws {
        page.list.setContentOffset(CGPoint(x: 0, y: -page.list.adjustedContentInset.top), animated: false)
        try await tap(label: "Move to another harness…")
        try #require(await WatchTestSupport.eventually { self.sheet?.window === self.window })
    }

    func openConfirm(harness: String = "claude-code") async throws {
        try await open()
        try capture("harnesses")
        try await tap(id: "harness-move-target-\(harness)")
        let modelControl = await availableControl(id: "head-model-row-anthropic/claude-opus-5-5", label: nil)
        let picker = sheet.flatMap { AgentDetailsTestPage.first(HeadModelPickerView.self, in: $0) }
        try #require(modelControl != nil, "Picker \(String(describing: picker?.bounds)), list \(String(describing: picker?.scrollView.frame)), choices \(picker?.shownChoices.map(\.modelID) ?? [])")
        let close = try #require(control(id: "harness-move-models-close"))
        let back = try #require(picker?.backButton)
        #expect(back.frame.maxX < close.frame.minX)
        #expect(close.bounds.width == 44 && close.accessibilityLabel == "Close")
        try capture("models-\(harness)")
        try await tap(id: "head-model-row-anthropic/claude-opus-5-5")
        try #require(await WatchTestSupport.eventually { self.control(id: "harness-move-confirm-move") != nil })
        scrollSheetToTop()
    }

    func waitUntilClosed() async throws {
        try #require(await WatchTestSupport.eventually { self.page.presentedViewController == nil })
        #expect(page.view.window === window)
    }

    func updateMove(_ data: Data, expected: HarnessMoveRecord) async throws {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source.row)) as? [String: Any])
        raw["switch"] = expected.isOpen ? ["switchId": expected.switchId, "state": expected.state,
                                          "to": ["harness": expected.to.harness]] : nil
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: HarnessMoveSamples.data(raw))
        source.update(row: row, needsYou: [], creature: nil)
        await client.update(data)
        try #require(await WatchTestSupport.eventually {
            self.window.layoutIfNeeded()
            return self.source.harnessMove.detailsMove == expected && self.page.preparedHarnessMove == expected
        })
        await WatchTestSupport.settle()
        page.list.setContentOffset(CGPoint(x: 0, y: -page.list.adjustedContentInset.top), animated: false)
        window.layoutIfNeeded()
        page.list.layoutIfNeeded()
    }

    func scrollSheetToTop() {
        if let sheet, let scroller = descendants(of: sheet).compactMap({ $0 as? UIScrollView }).first {
            scroller.setContentOffset(.zero, animated: false)
        }
        window.layoutIfNeeded()
    }

    func capture(_ state: String) throws {
        guard let folder = try TestRenders.folder("harness-move/\(appearance)") else { return }
        func write(_ name: String) throws {
            window.layoutIfNeeded()
            let image = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(image.png, named: name)
            try image.writeAccessibility(to: folder, named: name)
        }
        try write(state)
        // At the largest size later steps, refusals, and actions can be below the first viewport.
        guard appearance == "largest" else { return }
        let scroller: UIScrollView?
        if let sheet { scroller = descendants(of: sheet).compactMap { $0 as? UIScrollView }.first }
        else { scroller = state.hasPrefix("status-") ? page.list : nil }
        guard let scroller else { return }
        let end = scroller.contentSize.height + scroller.adjustedContentInset.bottom - scroller.bounds.height
        guard end > 0 else { return }
        let start = scroller.contentOffset
        defer { scroller.setContentOffset(start, animated: false) }
        scroller.setContentOffset(CGPoint(x: start.x, y: end), animated: false)
        try write("\(state)-scrolled")
    }

    func control(id: String? = nil, label: String? = nil) -> UIControl? {
        descendants(of: sheet ?? page.view).compactMap { $0 as? UIControl }.first {
            (id != nil && $0.accessibilityIdentifier == id) || (label != nil && $0.accessibilityLabel == label)
        }
    }

    func tap(id: String? = nil, label: String? = nil, progress: Bool = false) async throws {
        if progress { _ = page.list.center("harnessMove") }
        let control = try #require(await availableControl(id: id, label: label), "Missing \(id ?? label ?? "control")")
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds.insetBy(dx: 0, dy: -6), to: scroll), animated: false)
            }
            ancestor = view.superview
        }
        window.layoutIfNeeded()
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(center, with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true,
                     "\(id ?? label ?? "Control") at \(center) is covered by \(String(describing: hit))")
        control.sendActions(for: .touchUpInside)
    }

    private func availableControl(id: String?, label: String?) async -> UIControl? {
        _ = await WatchTestSupport.eventually(seconds: 5) {
            self.window.layoutIfNeeded()
            self.sheet?.layoutIfNeeded()
            if let sheet = self.sheet, let picker = AgentDetailsTestPage.first(HeadModelPickerView.self, in: sheet) {
                picker.scrollView.layoutIfNeeded()
            }
            return self.control(id: id, label: label)?.isEnabled == true
        }
        return control(id: id, label: label)
    }

private func descendants(of view: UIView) -> [UIView] {
        guard !view.isHidden else { return [] }
        return [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}

extension HarnessMoveSamples {
    /// A page source for the Alfonso in the recorded fleet sample, reading
    /// its move through `client`.
    @MainActor static func pageSource(client: HarnessMoveScreenComputer) throws -> AgentPageSource {
        try Host.source(client: client)
    }
}

actor HarnessMoveScreenComputer: ManagementClient {
    /// How the computer answers `agent.switch_targets`.
    enum TargetsRead: Sendable {
        /// The computer doesn't offer the read.
        case missing
        /// It offers the read, and the read fails.
        case fails
        /// It answers with this recorded reply.
        case reply(Data)

        var served: Bool {
            if case .missing = self { return false }
            return true
        }
    }

    nonisolated let granted: Bool
    nonisolated let targets: TargetsRead
    nonisolated let updates = ScriptedWatch()
    private(set) var watchOpens = 0
    private(set) var statusReads = 0
    private(set) var targetReads = 0
    private(set) var starts: [Data] = []
    private(set) var cancelled: [String] = []
    private(set) var choiceRequests: [String] = []
    private let modelCatalog: (choices: Data, names: Data)?
    private var startReply: Data?
    private var startFailure: (any Error)?
    private var cancelReply: Data?
    private var readReply = Data(#"{"switch":null}"#.utf8)
    private var holdStatusRead = false
    private var failStatusRead = false

    init(granted: Bool = true, modelCatalog: (choices: Data, names: Data)? = nil, targets: TargetsRead = .missing) {
        self.granted = granted
        self.modelCatalog = modelCatalog
        self.targets = targets
    }

    func setStartReply(_ data: Data) { startReply = data }
    func setCancelReply(_ data: Data) { cancelReply = data }
    func setReadReply(_ data: Data) { readReply = data }

    func loseStartReply(_ error: any Error, status: Data?, failRead: Bool) {
        startFailure = error
        if let status { readReply = status }
        failStatusRead = failRead
        holdStatusRead = true
    }

    func releaseStatusRead() { holdStatusRead = false }

    func update(_ data: Data) {
        readReply = data
        updates.send(.notice(data))
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        switch method {
        case FedOperation.agentSwitchHarness.rawValue, FedOperation.agentSwitchHarnessCancel.rawValue: granted
        case FedOperation.agentSwitchStatus.rawValue, FedOperation.agentDetails.rawValue, FedOperation.displayModelNames.rawValue: true
        case FedOperation.agentSwitchTargets.rawValue: targets.served
        default: false
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.agentSwitchStatusWatch.rawValue else { throw URLError(.unsupportedURL) }
        #expect(params["agentId"] as? String == HarnessMoveSamples.agentID)
        watchOpens += 1
        updates.send(.notice(readReply))
        return updates
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentSwitchHarness.rawValue:
            starts.append(try HarnessMoveSamples.data(params))
            if let startFailure { throw startFailure }
            return try HarnessMoveSamples.reply(try #require(startReply), method: method)
        case FedOperation.agentSwitchHarnessCancel.rawValue:
            cancelled.append(try #require(params["switchId"] as? String))
            return try HarnessMoveSamples.reply(try #require(cancelReply), method: method)
        case FedOperation.agentSwitchStatus.rawValue:
            statusReads += 1
            while holdStatusRead { try await Task.sleep(for: .milliseconds(5)) }
            if failStatusRead { throw URLError(.timedOut) }
            return try HarnessMoveSamples.reply(readReply, method: method)
        case FedOperation.agentSwitchTargets.rawValue:
            targetReads += 1
            #expect(try HarnessMoveSamples.data(params) == HarnessMoveSamples.data(["agentId": HarnessMoveSamples.agentID]))
            switch targets {
            case .missing: throw URLError(.unsupportedURL)
            case .fails: throw URLError(.timedOut)
            case .reply(let data): return try HarnessMoveSamples.reply(data, method: method)
            }
        case FedOperation.agentDetails.rawValue:
            let folder = HarnessMoveSamples.directory.deletingLastPathComponent()
            let sample = try Data(contentsOf: folder.appendingPathComponent("runner-head-set-model-v1/details-runner-head.json"))
            let object = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
            var reply = try #require(object["reply"] as? [String: Any])
            reply["runnerHeadModel"] = ["provider": "anthropic", "model": "claude-opus-4-5"]
            return try HarnessMoveSamples.data(reply)
        case FedOperation.routeHeadChoices.rawValue:
            let runner = try #require(params["runner_module"] as? String)
            let harness = try #require(params["harness"] as? String)
            choiceRequests.append("\(runner):\(harness)")
            if let modelCatalog { return modelCatalog.choices }
            let folder = HarnessMoveSamples.directory.deletingLastPathComponent()
            let sample = try Data(contentsOf: folder.appendingPathComponent("route-head-choices-v1/broca-live-catalog.json"))
            let object = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
            let envelope = try #require(object["reply"] as? [String: Any])
            var reply = try #require(envelope["result"] as? [String: Any])
            let models = try #require(reply["models"] as? [[String: Any]])
            reply["models"] = models.filter { $0["provider"] as? String == "anthropic" }
            reply["runner_module"] = runner
            return try FedManagementClient.decodeReply(body: HarnessMoveSamples.data(["result": reply]), method: method)
        case FedOperation.displayModelNames.rawValue:
            if let modelCatalog { return modelCatalog.names }
            return try HarnessMoveSamples.data(["models": [
                "anthropic/claude-opus-5-5": ["name": "Claude Opus 5.5"],
                "anthropic/claude-opus-4-5": ["name": "Claude Opus 4.5"],
            ]])
        default: throw URLError(.unsupportedURL)
        }
    }
}
