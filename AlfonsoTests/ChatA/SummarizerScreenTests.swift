import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct SummarizerScreenTests {
    private struct Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    private final class Pages: HomePageProviding {
        let chat: AlfonChatViewController
        init(_ chat: AlfonChatViewController) { self.chat = chat }
        func chatController(for agentID: String) -> UIViewController { chat }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
    }

    @Test func wrapupProgressStaysInTheCardAndClosingItStopsTheWatch() async throws {
        let host = try makeChatHost()
        let (chat, window, pages) = try mountChat(host)
        defer { withExtendedLifetime(pages) { close(window) } }
        let list = try #require(chat.collectionView)
        try await waitFor("the transcript and command list") {
            list.numberOfSections > 0 && list.numberOfItems(inSection: 0) > 1 && !chat.commandPalette.commands.isEmpty
        }
        #expect(chat.summarizerReference == nil)
        #expect(await host.readCount == 0)
        #expect(await host.watchCount == 0)
        let command = try #require(chat.commandPalette.commands.first { $0.commandID == "wrapup" })
        chat.pickCommand(command)
        chat.commandPalette.setArgument(.text("0"), for: "messages_to_keep")
        await chat.commandPalette.previewLoaded()
        try #require(chat.commandRow.runEnabled)
        #expect(label("540 messages", in: window) == nil)
        #expect(chatFooterProgress(in: chat) == nil)
        await host.answerSummarizer(try progress("running"))
        await chat.commandPalette.run(held: true)
        try await waitFor("the running card and its refreshed preview") {
            self.element("summarizer-card-progress", in: window)?.accessibilityLabel?.contains("340 of 880") == true
                && self.label("540 messages", in: window) != nil
        }
        #expect(chat.commandPalette.picked == command)
        #expect(chat.commandPalette.result == nil)
        #expect(element("command-run", in: window) == nil)
        #expect(element("command-remove", in: window) != nil)
        #expect(label(SummarizerProgress.closingLine, in: window) != nil)
        #expect(element("summarizer-join-notice", in: window) == nil)
        #expect(chatFooterProgress(in: chat) == nil)
        try await capture("01-running", in: window)

        await host.answerSummarizer(try progress("paused"))
        await host.answerPreview(try preview(state: "paused"))
        host.summarizerWatch.send(.notice(try SummarizerSamples.watchNotice()))
        try await waitFor("paused card") {
            self.element("summarizer-card-progress", in: window)?.accessibilityLabel?.hasPrefix("A summary run failed") == true
                && self.label("Paused", in: window) != nil
        }
        try await capture("03-paused-after-a-failed-run", in: window)
        await host.answerSummarizer(try progress("running"))
        host.summarizerWatch.send(.notice(try SummarizerSamples.watchNotice()))
        try await waitFor("running card again") {
            self.element("summarizer-card-progress", in: window)?.accessibilityLabel?.hasPrefix("Summarizing 880 messages") == true
        }
        chat.commandPalette.unpick()
        window.layoutIfNeeded()
        #expect(chatFooterProgress(in: chat) == nil, "the computer is still summarizing after the card closes")
        #expect(element("summarizer-card-progress", in: window) == nil)
        #expect(chat.summarizerReference == nil)
        #expect(await host.watchCount == 1, "the preview and running card share one watch")
        try #require(await WatchTestSupport.eventually { host.summarizerWatch.readerStopped })
        try await capture("05-card-closed", in: window)
    }

    /// A level change redraws every row. A chat that follows the newest keeps
    /// following it, so its last reply and the move line stay above the
    /// message box instead of being pushed under it.
    @Test func aChatAtTheNewestStaysThereThroughEveryLevelChange() async throws {
        let host = try makeChatHost()
        let (chat, window, pages) = try mountChat(host)
        defer { withExtendedLifetime(pages) { close(window) } }
        let computer = HarnessMoveScreenComputer()
        let source = try HarnessMoveSamples.pageSource(client: computer)
        chat.harnessMove = source.harnessMove
        source.harnessMove.setChatVisible(true)
        defer { source.harnessMove.setChatVisible(false) }
        try #require(await WatchTestSupport.eventually { await computer.watchOpens == 1 })
        let watch = try HarnessMoveSamples.sample("switch-status-watch")
        await computer.update(watch.replies[2])
        let list = try #require(chat.collectionView)
        try await waitFor("the transcript and move line") {
            list.numberOfSections > 0 && list.numberOfItems(inSection: 0) > 1 && self.chatFooterProgress(in: chat) != nil
        }
        try #require(list.isAtNewest)
        for level in ["conversation", "activity", "work", "everything"] {
            let values = ChatTranscriptFixture.level(level)
            chat.levelWiring.tuneFixture(values)
            try await waitFor("the \(level) rows") {
                chat.look.values == values && chat.list.drawing.look == chat.look.number && !chat.look.keepsPlace
            }
            window.layoutIfNeeded()
            #expect(list.isAtNewest, "\(level): offset \(list.contentOffset.y), newest \(list.newestOffsetY)")
        }
    }

    @Test func onlyAnOpenMoveShowsALineAtTheEndOfChat() async throws {
        let host = try makeChatHost()
        let (chat, window, pages) = try mountChat(host)
        defer { withExtendedLifetime(pages) { close(window) } }
        let computer = HarnessMoveScreenComputer()
        let source = try HarnessMoveSamples.pageSource(client: computer)
        chat.harnessMove = source.harnessMove
        source.harnessMove.setChatVisible(true)
        defer { source.harnessMove.setChatVisible(false) }
        try #require(await WatchTestSupport.eventually { await computer.watchOpens == 1 })
        let watch = try HarnessMoveSamples.sample("switch-status-watch")
        await computer.update(watch.replies[2])
        try await waitFor("the move's line") {
            self.chatFooterProgress(in: chat)?.accessibilityLabel
                == "Moving to Claude Code: Summarizing its history"
        }
        try drawForReview(window, "move-running")
        await computer.update(watch.replies[3])
        try await waitFor("the move's waiting line") {
            self.chatFooterProgress(in: chat)?.accessibilityLabel?
                .hasPrefix("Moving to Claude Code: Summarizing its history waits until ") == true
        }
        try drawForReview(window, "move-waiting")

        await computer.update(Data(#"{"switch":null}"#.utf8))
        try await waitFor("no line after the move ends") {
            self.chatFooterProgress(in: chat) == nil
        }
    }

    /// Draws the window into the review folder, when pictures were asked for.
    private func drawForReview(_ window: UIWindow, _ name: String) throws {
        guard let folder = try TestRenders.folder("harness-move-chat") else { return }
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.pngData()?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    @Test func joinNoticeFollowsTheOpenPreviewWithoutMovingRunOrTheCardBottom() async throws {
        let host = try makeChatHost()
        await host.answerSummarizer(try SummarizerSamples.reply("idle"))
        let (chat, window, pages) = try mountChat(host)
        defer { withExtendedLifetime(pages) { close(window) } }
        try await waitFor("the command list") { !chat.commandPalette.commands.isEmpty }
        let command = try #require(chat.commandPalette.commands.first { $0.commandID == "wrapup" })
        chat.pickCommand(command)
        chat.commandPalette.setArgument(.text("20"), for: "messages_to_keep")
        await chat.commandPalette.previewLoaded()
        try #require(chat.commandRow.runEnabled)
        try await waitFor("the idle summarizer") { chat.summarizerState?.state == "idle" }
        // Once the preview's watch opens, it reads once more to cover the time
        // before the watch delivered hints. Count from after that read, which
        // can land after the first read has drawn the idle state.
        try #require(await WatchTestSupport.eventually {
            let watches = await host.watchCount
            let reads = await host.readCount
            return watches == 1 && reads >= 2
        }, "Missing the open watch's covering read")
        let reads = await host.readCount
        let run = try #require(element("command-run", in: window))
        let card = try #require(element("command-preview-card", in: window))
        window.layoutIfNeeded()
        let runFrame = run.convert(run.bounds, to: window)
        let cardFrame = card.convert(card.bounds, to: window)
        let snapshot = chat.commandPalette.runSnapshot
        #expect(element("summarizer-join-notice", in: window) == nil)
        #expect(await host.readCount == reads)

        let notice = try SummarizerSamples.watchNotice()
        await host.answerSummarizer(try SummarizerSamples.reply("running"))
        host.summarizerWatch.send(.notice(notice))
        try await waitFor("the notice in the card") {
            self.element("summarizer-join-notice", in: card)?.accessibilityLabel
                == "Context and Memory Manager is already summarizing this chat, A run you start now joins the one in progress."
        }
        window.layoutIfNeeded()
        // The card grows upward, so its bottom is recomputed from a new top and
        // height and can land one rounding step off (495.99999999999994 for 496):
        // a sub-pixel tolerance still catches a card that moved.
        #expect(abs(card.convert(card.bounds, to: window).maxY - cardFrame.maxY) < 0.001)
        #expect(card.bounds.height > cardFrame.height)
        #expect(run.convert(run.bounds, to: window) == runFrame)
        #expect(chat.commandRow.runEnabled)
        #expect(chat.commandPalette.runSnapshot == snapshot)
        #expect(await host.readCount == reads + 1)
        try await capture("08-before-run-join-notice", in: window)

        await host.answerSummarizer(try progress("running"))
        host.summarizerWatch.send(.notice(notice))
        try await waitFor("the notice gone while a wrapup is running") {
            chat.summarizerState?.wrapup != nil && self.element("summarizer-join-notice", in: window) == nil
        }
        window.layoutIfNeeded()
        #expect(card.convert(card.bounds, to: window) == cardFrame)
        #expect(run.convert(run.bounds, to: window) == runFrame)
        #expect(chat.commandRow.runEnabled)
        #expect(chat.commandPalette.runSnapshot == snapshot)
        #expect(await host.readCount == reads + 2)
        #expect(await host.watchCount == 1)
    }

    @Test func detailsShowsProgressUnderTheSplitAndClosesItsWatch() async throws {
        let host = try makeDetailsHost()
        let route = DetailsRoute(computerKey: nil, harness: "opencode2", session: "s",
                                            runner: "thalamus-harness", agentName: "Alfonso", tint: .neutral)
        let details = DetailsScreen(route: route, client: host, routeRegistry: SessionRouteRegistry(), sceneState: .foregroundActive)
        let window = try mount(details)
        defer { close(window) }
        let notice = try SummarizerSamples.watchNotice()
        try await waitFor("the context and running progress") {
            self.element("summarizer-details-progress", in: window)?.accessibilityLabel
                == "Summarizing history, 340 of 880, Started \(self.clock(13, 8)) · run 3"
                && self.label("System prompt", in: window) != nil
        }
        let context = try #require(label("System prompt", in: window))
        let view = try #require(element("summarizer-details-progress", in: window))
        #expect(context.convert(context.bounds, to: window).maxY < view.convert(view.bounds, to: window).minY)
        try await capture("06-chat-details-running", in: window)

        let pausedHead = "Summarizing history paused after a failed run"
        let pausedSub = "Tries again at \(clock(13, 14))"
        let words = [
            ("waiting", "Summarizing history waits until \(clock(14, 30)), 340 of 880"),
            ("paused", "\(pausedHead), 340 of 880, \(pausedSub)"),
            ("finished", "History summarized at \(clock(13, 10)), 880 messages, The summaries replace them at the next request."),
        ]
        for (state, expected) in words {
            await host.answerSummarizer(try progress(state))
            host.summarizerWatch.send(.notice(notice))
            try await waitFor("details progress: \(state)") {
                self.element("summarizer-details-progress", in: window)?.accessibilityLabel == expected
            }
            if state == "paused" {
                let paused = try #require(element("summarizer-details-progress", in: window))
                let headline = try #require(label(pausedHead, in: paused))
                let count = try #require(label("340 of 880", in: paused))
                let sub = try #require(label(pausedSub, in: paused))
                #expect(count.frame.minY == headline.frame.minY)
                #expect(count.frame.minX > headline.frame.minX)
                #expect(sub.frame.minY > headline.frame.maxY)
            }
            try await capture("06-chat-details-\(state)", in: window)
        }
        #expect(await host.requestsMatchReference)
        window.isHidden = true
        window.rootViewController = nil
        try #require(await WatchTestSupport.eventually { host.summarizerWatch.readerStopped })
    }

    private func mountChat(_ host: SummarizerHost) throws -> (AlfonChatViewController, UIWindow, Pages) {
        let entries = try ChatListSample.entries(page: transcript()) + [.chat(isWorking: false)]
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("summarizer-chat-\(UUID())")
        let chat = AlfonChatViewController(
            agentLabel: "Alfonso", session: "s", sender: Sender(), client: ChatListHost(chat: ChatListComputer(entries), other: host),
            harness: "opencode2", levelWiring: .fixture(values: ChatTranscriptFixture.messagesOnly), computerName: nil,
            store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
            isForeground: { true }, sessionRoute: .occipital, sessionRunner: "thalamus-harness")
        let pages = Pages(chat)
        let home = HomeViewController(pageProvider: pages)
        let window = try mount(home)
        home.setFleet([DockItem(agentID: "fixture", displayName: "Alfonso", avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: "fixture", mainAgentID: "fixture")
        home.revealChat(animated: false)
        return (chat, window, pages)
    }

    private func mount(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func makeChatHost() throws -> SummarizerHost {
        let list = try PhoneCommandSamples.reply("14-list-opencode2", method: .commandsList)
        let initialPreview = try PhoneCommandSamples.reply("19-preview-wrapup-opencode2", method: .commandsPreview)
        let details = Data(#"{"subject":{"runner":"thalamus-harness","harness":"opencode2","session":"s"}}"#.utf8)
        let callReplies = [
            FedOperation.sessionDetails.rawValue: details,
            FedOperation.commandsList.rawValue: list,
            FedOperation.commandsRun.rawValue: Data(#"{"outcome":"scheduled"}"#.utf8),
        ]
        return SummarizerHost(reply: try SummarizerSamples.reply("running"), other: callReplies,
                              preview: initialPreview, scheduledPreview: try preview(state: "building"))
    }

    private func preview(state: String) throws -> Data {
        let facts: [[String: Any]] = [
            ["label": "To summarize", "noun": "messages", "unit": "count", "value": 540],
            ["label": "Raw history", "unit": "tokens", "approx": true, "value": 510_000],
            ["label": "Stay raw", "noun": "messages", "unit": "count", "value": 0],
            ["label": "Summarizer", "state": state],
        ]
        return try JSONSerialization.data(withJSONObject: ["version": state, "available": true, "facts": facts])
    }

    private func transcript() throws -> Data {
        var page = try #require(JSONSerialization.jsonObject(with: Data(CommandPaletteRenderTestsHelpers.transcript.utf8)) as? [String: Any])
        var messages = try #require(page["messages"] as? [[String: Any]])
        let continuation = [
            "Can you also check what happens if someone closes the app halfway through the migration?",
            "The old values stay in place until the new ones are saved. I'll add that case to the review notes so we can check it along with the first launch.",
            "Please leave a short checklist for the alpha release, with the migration check first.",
            "The checklist is in the review. It starts with the migration, then checks that the saved settings still show up after relaunch.",
            "Can you ask SUKI when we'll be ready for the alpha?",
            "I've sent SUKI your question about when we'll be ready for the alpha, and I'll pass on its answer.",
        ]
        for (index, text) in continuation.enumerated() {
            var message: [String: Any] = [
                "ordinal": 15 + index, "messageId": "fixture_\(index)", "role": index.isMultiple(of: 2) ? "user" : "assistant",
                "text": text, "blockSummaries": [], "createdAtMs": 1793431710000 + index * 10000,
                "parts": [["partIndex": 0, "partKey": "fixture_part_\(index)", "text": text, "type": "text"]],
            ]
            if !index.isMultiple(of: 2) { message["completedAtMs"] = 1793431712000 + index * 10000 }
            messages.append(message)
        }
        page["messages"] = messages
        return try JSONSerialization.data(withJSONObject: page)
    }

    private func makeDetailsHost() throws -> SummarizerHost {
        let parts: [(String, Int, Bool, Int?)] = [
            ("system_prompt", 12_000, false, nil), ("tool_definitions", 17_500, true, nil), ("memory", 4_500, true, 12),
            ("project_docs", 8_000, true, nil), ("history_summaries", 14_000, true, nil), ("history_raw", 510_000, true, nil),
            ("tool_calls_results", 5_500, true, nil), ("last_user_message", 500, true, nil),
        ]
        let breakdown: [String: Any] = ["state": "ready", "row": [
            "managed": ["value": true],
            "total": ["tokens": 572_000, "source": "provider"], "context_window": ["tokens": 872_000, "source": "usage"],
            "parts": parts.map { name, tokens, estimate, count in
                var part: [String: Any] = ["part": name, "tokens": tokens, "estimate": estimate]
                part["count"] = count
                return part
            },
        ]]
        let history: [String: Any] = ["harness": "opencode2", "session": "s", "steps": [[
            "step_ref": "step", "cursor": 1, "occurred_at_ms": time(13, 8), "verdict": "stable", "cache_read": 559_000,
            "cache_write": 10_000, "input": 3_000, "output": 700, "prompt": 572_000, "prompt_dropped": false,
            "model": "claude-opus-4-1", "provider": "anthropic",
        ]], "earlier_steps": false, "undated_steps": 0]
        let methods: [(FedOperation, [String: Any])] = [
            (.sessionDataRead, breakdown), (.usageCacheSteps, history), (.usageStepsRead, ["rows": [], "through": "c0000001"]),
        ]
        let replies = try methods.map { method, result in
            (method.rawValue, try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: ["result": result]), method: method.rawValue))
        }
        return SummarizerHost(reply: try progress("running"), other: Dictionary(uniqueKeysWithValues: replies))
    }

    private func time(_ hour: Int, _ minute: Int) -> Int64 {
        let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    private func clock(_ hour: Int, _ minute: Int) -> String {
        Date(timeIntervalSince1970: Double(time(hour, minute)) / 1_000).formatted(date: .omitted, time: .shortened)
    }

    private func progress(_ state: String) throws -> Data {
        var run: [String: Any] = ["total_messages": 880, "done_messages": 340, "runs_done": 2, "started_ms": time(13, 8)]
        if state == "finished" {
            run["done_messages"] = 880
            run["ended"] = "finished"
            run["ended_ms"] = time(13, 10)
            run["runs_done"] = 4
        }
        var row: [String: Any] = ["state": state == "finished" ? "idle" : state, "wrapup": run]
        if state == "paused" { row["until_ms"] = time(13, 14) }
        if state == "waiting" {
            row["on"] = "account"
            row["until_ms"] = time(14, 30)
        }
        return try SummarizerSamples.wireState(row)
    }

    private func waitFor(_ description: String, _ condition: @escaping @MainActor () -> Bool) async throws {
        try #require(await WatchTestSupport.eventually { condition() }, "Missing \(description)")
    }

    private func views(in view: UIView) -> [UIView] {
        guard !view.isHidden else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    private func label(_ text: String, in view: UIView) -> UILabel? {
        views(in: view).compactMap { $0 as? UILabel }.first { $0.text == text }
    }

    private func element(_ id: String, in view: UIView) -> UIView? {
        views(in: view).first { $0.accessibilityIdentifier == id }
    }

    private func chatFooterProgress(in chat: AlfonChatViewController) -> SummarizerProgressView? {
        guard let collection = chat.collectionView else { return nil }
        return views(in: collection).compactMap { $0 as? SummarizerProgressView }.first
    }

    /// Ask the host for a whole-simulator screenshot, including the status bar.
    private func capture(_ name: String, in window: UIWindow) async throws {
        let env = ProcessInfo.processInfo.environment
        let mode = env["ALFONSO_SUMMARIZER_CAPTURE"]
        let pausedRender = name == "06-chat-details-paused"
        let joinRender = name == "08-before-run-join-notice"
        guard mode == "1" || (mode == "paused" && pausedRender) || (mode == "join" && joinRender),
              let folder = try TestRenders.folder("") else { return }
        window.layoutIfNeeded()
        let marker = folder.appendingPathComponent(name + ".ready")
        let png = folder.appendingPathComponent(name + ".png")
        if FileManager.default.fileExists(atPath: png.path) { try FileManager.default.removeItem(at: png) }
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        try #require(await WatchTestSupport.eventually(seconds: 30) { FileManager.default.fileExists(atPath: png.path) },
                     "The simulator did not capture \(name)")
    }
}
