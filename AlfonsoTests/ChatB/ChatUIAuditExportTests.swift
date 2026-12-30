import Foundation
import SignedKit
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ChatUIAuditExportTests {
    @Test func exportLightPNGs() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CHAT_UI_AUDIT_OUT"] ?? environment["TEST_RUNNER_CHAT_UI_AUDIT_OUT"],
              !path.isEmpty else { return }
        let audit = ChatUIAuditExport(output: URL(fileURLWithPath: path, isDirectory: true))
        try FileManager.default.createDirectory(at: audit.output, withIntermediateDirectories: true)
        try await audit.transcript()
        try await audit.wakes()
        try await audit.tools()
        try await audit.chrome()
        try audit.finish()
    }
}

/// Messages as a runner recorded them, by the set they belong to.
@MainActor
private func recorded(_ set: String) throws -> [[String: Any]] {
    let file = ChatUIAuditExport.fixtures.appendingPathComponent("\(set)/01-newest-page.json")
    let body = try FedManagementClient.decodeReply(body: Data(contentsOf: file), method: FedOperation.sessionTranscriptPage.rawValue)
    let reply = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    return try #require(reply["messages"] as? [[String: Any]])
}

private func decoded(_ messages: [[String: Any]]) throws -> [AgentTranscriptMessage] {
    try messages.map { try #require(AgentTranscriptDecoder.message(from: $0)) }
}

/// The same messages as the entries that Chat Views makes of them: the
/// person's, a reply's words, or a step that has none. What a step says of
/// itself stands beside its words.
private func entries(of messages: [[String: Any]]) throws -> [ChatListSample] {
    try messages.enumerated().map { index, message in
        let name = try #require(message["messageId"] as? String)
        var entry: [String: Any] = ["place": ChatListSample.place(index + 1), "message": name, "turn": "run_1"]
        entry["ordinal"] = message["ordinal"]
        entry["atMs"] = message["createdAtMs"]
        if message["role"] as? String == "user" {
            entry["id"] = message["clientMessageId"] ?? name
            entry["kind"] = "person"
            entry["simple"] = true
            entry["content"] = message
            return ChatListSample(entry)
        }
        let step = message.filter { !["text", "parts", "role", "ordinal", "messageId", "createdAtMs"].contains($0.key) }
        var content: [String: Any] = ["step": step]
        if let words = message["text"] as? String, !words.isEmpty {
            entry["id"] = "\(name)#0"
            entry["kind"] = "passage"
            entry["part"] = "0"
            entry["simple"] = true
            content["text"] = words
            content["final"] = true
        } else {
            entry["id"] = name
            entry["kind"] = "empty"
        }
        entry["content"] = content
        return ChatListSample(entry)
    }
}

/// The rows a chat draws of its entries, without the room the working line
/// keeps at the end.
@MainActor
private func rows(of samples: [ChatListSample], values: ChatLevelsTable.Values) throws -> [AlfonChatEntry] {
    let entries = try samples.map { try #require(ChatListEntry($0.raw)) }
    var fold = ChatListFold()
    let input = ChatFoldApplier.Inputs(table: ChatLevelWiring.fixtureTable, values: values, agentName: "Sable")
    var rows = fold.update(ChatListShown(entries), changedFrom: 0, chat: nil, input: input).rows
    if rows.last == ChatFoldApplier.nowLine("") { rows.removeLast() }
    return rows
}

@MainActor @Suite(.serialized)
struct EmptyRunnerReplyScreenTests {
    private struct Layout: Equatable {
        let rows: [CGRect]
        let contentSize: CGSize
    }

    /// A runner writes a step without words when its host stored no reply.
    /// Nothing of it may show, not even a gap below the last message.
    @Test func emptyFinalReplyTakesNoSpaceInTheChat() async throws {
        let environment = ProcessInfo.processInfo.environment
        let output = environment["CHAT_UI_AUDIT_OUT"] ?? environment["TEST_RUNNER_CHAT_UI_AUDIT_OUT"]
        let audit: ChatUIAuditExport? = output.flatMap { path in
            path.isEmpty ? nil : ChatUIAuditExport(output: URL(fileURLWithPath: path, isDirectory: true))
        }
        if let audit {
            try FileManager.default.createDirectory(at: audit.output, withIntermediateDirectories: true)
        }

        let baseline = try await render(emptyReply: nil, audit: audit)
        for (runner, completion) in [("opencode2", ["completedAtMs": 1_793_878_745_935]), ("claude-code", ["completion": "unknown"])]
            as [(String, [String: Any])] {
            let withEmptyReply = try await render(emptyReply: (runner, completion), audit: audit)
            #expect(withEmptyReply == baseline, "\(runner) changed the laid-out chat")
        }
        print("Empty final reply: row heights \(baseline.rows.map(\.height)) pt")
    }

    private func render(emptyReply: (runner: String, completion: [String: Any])?, audit: ChatUIAuditExport?) async throws -> Layout {
        var messages = try #require(RunEndingSamplesTestsHelpers.result("01-completed-newest-page")["messages"] as? [[String: Any]])
        try #require(messages.map { $0["role"] as? String } == ["user", "assistant"])
        if let emptyReply {
            messages.append(["messageId": "thalamus-final-\(emptyReply.runner)", "role": "assistant", "ordinal": 3, "text": "",
                             "createdAtMs": 1_793_878_745_935, "runnerEntry": ["code": "host_stored_no_reply"]]
                .merging(emptyReply.completion) { $1 })
        }
        let screen = try ChatScreenSupport.makeScreen(
            client: ChatListComputer(entries(of: messages) + [.chat(isWorking: false)]), width: 402, height: 874)
        let window = screen.window, chat = screen.controller
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let list = try #require(chat.collectionView)
        let words = ["Say hello.", "PROBE_DONE"]
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            let drawn = ChatScreenSupport.rowTexts(in: list)
            return chat.heldMessages.count == messages.count && words.allSatisfy(drawn.contains)
        }, "Drawn rows: \(chat.collectionController.drawnEntriesForTesting.map(\.id))")
        if emptyReply != nil { #expect(chat.heldMessages.last?.text.isEmpty == true) }
        #expect(ChatScreenSupport.rowTexts(in: list).sorted() == words.sorted())
        #expect(list.bounds.width == 402)
        // The resting working line keeps its room. The empty reply itself
        // never gets a row.
        #expect(chat.collectionController.drawnEntriesForTesting.last == ChatFoldApplier.nowLine(""))
        #expect(list.numberOfItems(inSection: 0) == 3)
        let rows = try (0..<2).map { index in
            try #require(list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
        }
        #expect(rows.allSatisfy { $0.height > 0 })
        #expect(chat.composerContainer.thinkingMotion.state.phase == .idle)
        #expect(chat.thinkingClearance == 0)

        if let audit { try audit.save(audit.capture(window), "empty-final-\(emptyReply?.runner ?? "baseline")") }
        return Layout(rows: rows, contentSize: list.contentSize)
    }
}

@MainActor @Suite(.serialized)
struct RunnerContract096DrawingTests {
    private let width: CGFloat = 402

    @Test(arguments: [false, true])
    func hostFramesDrawOnlyThePersonsBubble(_ showsSystemMessages: Bool) throws {
        let wireRows = try recorded("phone-reader-host-frames-v4")
        let entries = try decoded(wireRows).map(AlfonChatEntry.turn)
        let folded = try rows(of: AlfonsoChatBTests.entries(of: Array(wireRows.prefix(6))),
                              values: showsSystemMessages ? ChatTranscriptFixture.everything : ChatTranscriptFixture.messagesOnly)
        try #require(wireRows.count == 13 && entries.count == 13)
        try #require(folded.count == 6)

        for index in 0..<6 {
            let wire = wireRows[index]
            let parts = try #require(wire["parts"] as? [[String: Any]])
            try #require(parts.map { $0["type"] as? String } == ["injected", "text", "injected"])
            let words = try #require(parts[1]["text"] as? String)
            #expect(words == wire["text"] as? String)
            let turn = try #require(entries[index].replyTurn)
            #expect(turn.ordinal == Int64(index + 1) && turn.isOwnMessage)
            #expect(folded[index].replyTurn?.ordinal == turn.ordinal)
            #expect(folded[index].replyTurn?.userParts == turn.userParts && folded[index].replyTurn?.hostFrames == turn.hostFrames)
            #expect(turn.clientMessageID == "client-steer-\(index + 1)")
            #expect(turn.hostCodes == ["claude_code_mid_turn", "claude_code_mid_turn"])

            let row = draw(entries[index])
            let bubbles = visibleViews(in: row).compactMap { $0 as? UserMessageBubbleView }
            try #require(bubbles.count == 1)
            let bubble = bubbles[0]
            #expect(bubble.text == words)
            // The prose renderer represents paragraph boundaries with spacing.
            #expect(drawnText(in: row).flatMap { $0.split(whereSeparator: \.isWhitespace) }
                == words.split(whereSeparator: \.isWhitespace))
            #expect(!visibleViews(in: row).contains { $0 is TranscriptHostNoteView })
            #expect(abs(bubble.convert(bubble.bounds, to: row).maxX
                - (width - TranscriptRowView.horizontalPadding)) < 1)

            var plain = turn
            plain.hostCodes = []
            #expect(row.bounds.height == TranscriptRowView.height(entry: .turn(plain), width: width))
            if showsSystemMessages { report("host-frame", turn: turn, row: row) }
        }

        let legacyEntry = try #require(entries.first { $0.replyTurn?.messageID == "steer-1-without-the-fact" })
        let legacy = try #require(legacyEntry.replyTurn)
        let storedText = try #require(wireRows[12]["text"] as? String)
        #expect(legacy.ordinal == 13 && legacy.isSystemPrompt && legacy.text == storedText)
        var opened: String?
        let row = draw(legacyEntry, onSelectSystemPrompt: { opened = $0.text })
        let card = try #require(visibleViews(in: row).compactMap { $0 as? SystemPromptRowView }.first)
        #expect(drawnText(in: row) == ["System prompt", "53 words"])
        #expect(row.bounds.height == ceil(2 * TranscriptRowView.verticalPadding + SystemPromptRowView.height))
        card.sendActions(for: .touchUpInside)
        #expect(opened == storedText)
        if showsSystemMessages { report("host-frame", turn: legacy, row: row) }
    }

    @Test func hostFramePartsDrawAsSeparateMessages() throws {
        let wireRows = try recorded("phone-reader-host-frames-v4")
        let entries = try decoded(wireRows).map(AlfonChatEntry.turn)

        func rowParts(_ id: String) throws -> [[String: Any]] {
            try #require(wireRows.first { $0["messageId"] as? String == id }?["parts"] as? [[String: Any]])
        }
        func words(_ id: String) throws -> [String] {
            try rowParts(id).filter { $0["type"] as? String == "text" }.map { try #require($0["text"] as? String) }
        }
        func entry(_ id: String) throws -> AlfonChatEntry {
            try #require(entries.first { $0.replyTurn?.messageID == id })
        }
        let scope = ChatLinkScope(client: InstantSendTestsHelpers.Client(rows: 0))
        var quoted: String?
        scope.quoteSelection = { quoted = $0 }
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        func check(_ id: String, bubbles expected: [String]) throws -> TranscriptRowView {
            let row = draw(try entry(id), linkScope: scope)
            let bubbles = visibleViews(in: row).compactMap { $0 as? UserMessageBubbleView }
            try #require(bubbles.map(\.text) == expected, "\(id): the visible words must stay in their own bubbles")
            #expect(!visibleViews(in: row).contains { $0 is TranscriptHostNoteView })
            let frames = bubbles.map { $0.convert($0.bounds, to: row) }
            for (first, next) in zip(frames, frames.dropFirst()) {
                #expect(abs(next.minY - first.maxY - TranscriptRowView.verticalPadding * 2) < 0.5)
            }
            return row
        }

        let two = ["Try the blue dial. ", "Leave the brass latch open."]
        #expect(try entry("two-frames-read").replyTurn?.hostFrames == [
            TranscriptHostFrame(partKey: "1", code: "claude_code_mid_turn"),
            TranscriptHostFrame(partKey: "2", code: "claude_code_mid_turn"),
        ])
        let row = try check("two-frames-read", bubbles: two)
        let wordHeight = two.reduce(CGFloat.zero) {
            $0 + UserMessageBubbleView.height(for: $1, width: width - 2 * TranscriptRowView.horizontalPadding)
        }
        // The bubbles' own spacing, then a person's message's room above and below.
        #expect(row.bounds.height == ceil(wordHeight + 2 * TranscriptRowView.verticalPadding
            + 2 * TranscriptRowView.messagePadding))
        for bubble in visibleViews(in: row).compactMap({ $0 as? UserMessageBubbleView }) {
            bubble.copyDestination = TextCopyDestination(pasteboard: pasteboard)
            bubble.copyText()
            #expect(pasteboard.string == bubble.text)
            let text = try #require(visibleViews(in: bubble).compactMap { $0 as? UITextView }.first)
            let range = NSRange(location: 0, length: text.textStorage.length)
            let menu = try #require(text.delegate?.textView?(
                text, editMenuForTextInRanges: [NSValue(range: range)], suggestedActions: []))
            let quote = try #require(ChatQuoteTests().actions(in: menu).first { $0.title == "Quote" })
            ChatQuoteTests().tap(quote)
            #expect(quoted == bubble.text)
        }
        _ = try check("one-frame-read", bubbles: [two[1]])
        _ = try check("bad-tail-read", bubbles: words("bad-tail-read"))
        let refusedWords = try words("refused-read")
        let refusedText = try #require(wireRows.first { $0["messageId"] as? String == "refused-read" }?["text"] as? String)
        #expect(refusedText == refusedWords.joined())
        _ = try check("refused-read", bubbles: [refusedText])
        #expect(try entry("bad-tail-read").replyTurn?.hostFrames.map(\.partKey) == ["1"])
        #expect(try entry("refused-read").replyTurn?.hostFrames.isEmpty == true)
        let wake = try check("woken-and-sent", bubbles: [two[1]])
        let wakeTurn = try #require(entry("woken-and-sent").replyTurn)
        #expect(wakeTurn.hostFrames.map(\.partKey) == ["1", "2"])
        #expect(visibleViews(in: wake).compactMap { $0 as? TranscriptNoticeRowView }.count == 1)
        let card = try #require(visibleViews(in: wake).compactMap { $0 as? TranscriptNoticeRowView }.first)
        #expect(card.button.accessibilityLabel == "Notice")
        #expect(card.textView.isHidden)
        let layout = TranscriptExactFlowLayout()
        let list = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: width, height: 874),
                                            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        controller.install(on: list)
        let wakeEntry = AlfonChatEntry.turn(wakeTurn)
        controller.update(entries: [wakeEntry], version: ChatDrawVersion(number: 1000),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        wake.onToggleNotice = { controller.toggleNotice(itemID: wakeEntry.id, partKey: $0) }
        card.button.sendActions(for: .touchUpInside)
        let expanded = try #require(controller.drawnEntriesForTesting.first)
        #expect(expanded.replyTurn?.expandedFramedNoticeKeys == ["1"])
        let expandedRow = draw(expanded)
        let openCard = try #require(visibleViews(in: expandedRow).compactMap { $0 as? TranscriptNoticeRowView }.first)
        #expect(!openCard.textView.isHidden && openCard.textView.text == "Inbox: 1 notice (1 wake).")
        #expect(expandedRow.bounds.height > wake.bounds.height)
        let turn = try #require(entry("reply-dial").replyTurn)
        #expect(turn.toolCalls.map(\.name) == ["dial"])
        #expect(turn.toolCalls.first?.outputBytes == 21)
        for index in 1...6 {
            let id = "steer-\(index)"
            _ = try check(id, bubbles: words(id))
        }

        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ALFONSO_HOST_FRAME_RENDER_OUT"] ?? environment["TEST_RUNNER_ALFONSO_HOST_FRAME_RENDER_OUT"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
                let image = ComponentSnapshots.render(row, style: style, margin: 0, scale: 3)
                let name = "two-frames-read-\(appearance).png"
                try #require(image.pngData()).write(to: directory.appendingPathComponent(name))
            }
        }
    }

    @Test func recordedHostFramesDrawInOrderAtTheirPremeasuredHeights() throws {
        let wireRows = try recorded("phone-reader-host-frames-recorded-v1")
        let messages = try decoded(wireRows)
        try #require(messages.map(\.ordinal) == [6, 7])
        #expect(messages.map(\.clientMessageID) == [nil, "client-steer-1"])
        #expect(messages.map { $0.hostFrames.map(\.partKey) } == [["1", "2"], ["0"]])
        #expect(messages.allSatisfy { $0.isOwnMessage })

        // The recorded tool result belongs to an earlier call, which isn't here.
        #expect(messages.allSatisfy { $0.toolCalls.isEmpty && $0.blockSummaries.isEmpty })
        let entries = try rows(of: AlfonsoChatBTests.entries(of: wireRows), values: ChatTranscriptFixture.everything)
        try #require(entries.count == 2)
        let bubbles = [["MID_TURN_FIRST", "MID_TURN_SECOND"], ["please also check the logs"]]
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        let heights = bubbles.map { words in
            let content = words.reduce(CGFloat.zero) { $0 + UserMessageBubbleView.height(for: $1, width: contentWidth) }
            return ceil(content + CGFloat(words.count - 1) * 2 * TranscriptRowView.verticalPadding
                + 2 * TranscriptRowView.messagePadding)
        }

        let layout = TranscriptExactFlowLayout()
        layout.estimatedItemSize = .zero
        let list = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: width, height: 874),
                                            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        list.delegate = controller
        controller.install(on: list)
        var measured: [String] = []
        controller.didMeasureToolTranscriptEntryForTesting = { id in
            measured.append(id)
            let inserted = list.numberOfSections == 0 ? 0 : list.numberOfItems(inSection: 0)
            #expect(inserted == 0, "\(id) was measured after insertion")
        }
        controller.update(entries: entries, version: ChatDrawVersion(number: 2000),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        try #require(list.numberOfSections == 1 && list.numberOfItems(inSection: 0) == 2)
        for (index, entry) in entries.enumerated() {
            let size = controller.collectionView(list, layout: layout, sizeForItemAt: IndexPath(item: index, section: 0))
            #expect(size == CGSize(width: width, height: heights[index]))
            let row = draw(entry)
            #expect(row.bounds.height == size.height)
            #expect(visibleViews(in: row).compactMap { ($0 as? UserMessageBubbleView)?.text } == bubbles[index])
            #expect(drawnText(in: row) == bubbles[index])
            #expect(!visibleViews(in: row).contains { $0 is TranscriptHostNoteView || $0 is ToolChipView })
        }
        #expect(measured == entries.map(\.id), "the layout must use the heights already measured for the snapshot")
    }

    @Test(arguments: [false, true])
    func unframedFullRowsKeepJoinedWordsWithNoticesShownOrHidden(_ showsNotices: Bool) throws {
        let first = "Please check the logs.\n"
        let notice = "<system-reminder>Inbox: 1 notice (1 wake).</system-reminder>"
        let last = "\nThen send the summary."
        let joined = first + notice + last
        let message: [String: Any] = [
            "ordinal": 308, "role": "user", "messageId": "between-turns", "text": joined,
            "parts": [
                ["partKey": "0", "type": "text", "text": first],
                ["partKey": "1", "type": "injected", "text": notice],
                ["partKey": "2", "type": "text", "text": last],
            ],
        ]
        let entry = try #require(rows(of: entries(of: [message]),
            values: showsNotices ? ChatTranscriptFixture.everything : ChatTranscriptFixture.messagesOnly).first)

        // Without frames nobody can tell the notice from the person's words, so
        // the row draws them joined.
        let expected = joined
        let legacy = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 308, role: "user", messageID: "between-turns", text: expected, blockSummaries: []))
        let actual = draw(entry)
        let baseline = draw(legacy)
        #expect(visibleViews(in: actual).compactMap { ($0 as? UserMessageBubbleView)?.text } == [expected])
        #expect(!visibleViews(in: actual).contains { $0 is TranscriptNoticeRowView })
        #expect(drawnText(in: actual) == drawnText(in: baseline))
        #expect(actual.bounds.height == baseline.bounds.height)
    }

    @Test func markedAndUnmarkedEmptyRepliesHaveNoDrawnRow() throws {
        let wireRows = try recorded("phone-reader-runner-entry-v1")
        let turns = try decoded(wireRows)
        try #require(wireRows.count == 5 && turns.count == 5)
        #expect(wireRows.suffix(3).map { ($0["runnerEntry"] as? [String: String])?["code"] }
            == ["host_stored_no_reply", "a_later_code", nil])
        #expect(turns.suffix(3).allSatisfy { $0.role == "assistant" && $0.text.isEmpty })

        let entries = try rows(of: AlfonsoChatBTests.entries(of: wireRows), values: ChatTranscriptFixture.messagesOnly)
        #expect(try entries == rows(of: AlfonsoChatBTests.entries(of: Array(wireRows.prefix(2))), values: ChatTranscriptFixture.messagesOnly))
        #expect(entries.compactMap { $0.replyTurn?.ordinal } == [1, 2])
        try #require(entries.count >= 2)
        let user = draw(entries[0])
        let assistant = draw(entries[1])
        #expect(visibleViews(in: user).contains { $0 is UserMessageBubbleView })
        #expect(visibleViews(in: assistant).contains { $0 is AgentTurnBodyView })
        #expect(drawnText(in: user) == ["synthetic please"])
        #expect(drawnText(in: assistant) == ["No response requested."])
        report("runner-entry", turn: turns[0], row: user)
        report("runner-entry", turn: turns[1], row: assistant)
        for turn in turns.suffix(3) { report("runner-entry", turn: turn, row: nil) }
    }

    @Test func fallbackNotesNameTheRefusingModelInOneSentence() async throws {
        let recordedRows = try recorded("phone-reader-fallback-reason-v2")
        let entries = try rows(of: AlfonsoChatBTests.entries(of: recordedRows), values: ChatTranscriptFixture.messagesOnly)
        try #require(entries.compactMap { $0.replyTurn?.ordinal } == [1, 2, 3, 4] && entries.count == 4)
        let generic = "Answered by claude-opus-4-8 instead of claude-opus-5-5."
        func check(_ entry: AlfonChatEntry, reply: String, sentence: String,
                   linkScope: ChatLinkScope? = nil) throws -> TranscriptRowView {
            let turn = try #require(entry.replyTurn)
            let fallback = try #require(turn.modelFallback)
            #expect(fallback.requested == "claude-opus-5-5" && fallback.answered == "claude-opus-4-8")
            let row = draw(entry, linkScope: linkScope)
            let notes = visibleViews(in: row).compactMap { $0 as? TranscriptModelFallbackView }
            try #require(notes.count == 1)
            let note = notes[0]
            #expect(note.text == sentence && note.isAccessibilityElement)
            #expect(note.accessibilityLabel == sentence)
            #expect(note.numberOfLines == 2 && note.lineBreakMode == .byTruncatingTail)
            #expect(drawnText(in: row) == [reply, sentence])
            var withoutFallback = turn
            withoutFallback.modelFallback = nil
            let noteAndSpacing = TranscriptRowView.stackSpacing + note.bounds.height
            #expect(row.bounds.height == TranscriptRowView.height(entry: .turn(withoutFallback), width: width)
                + noteAndSpacing)
            return row
        }

        let sentences = ["claude-opus-4-8 answered after claude-opus-5-5 refused this request on cybersecurity grounds.",
                         "claude-opus-4-8 answered after claude-opus-5-5 refused an earlier request on cybersecurity grounds.",
                         generic,
                         "claude-opus-4-8 answered after claude-opus-5-5 refused this request."]
        let fallbacks = try entries.map { try #require($0.replyTurn?.modelFallback) }
        #expect(fallbacks.map(\.by) == ["client", "provider", nil, "provider"])
        #expect(fallbacks.map(\.category) == ["cyber", "cyber", nil, nil])
        #expect(fallbacks.map(\.cause) == ["refused_here", "round", nil, "refused_here"])

        for (index, entry) in entries.enumerated() {
            let turn = try #require(entry.replyTurn)
            report("fallback-reason", turn: turn, row: try check(entry, reply: "Reply \(index + 1).", sentence: sentences[index]))
        }

        // The fallback-reason fixture has known reasons and a row with no reason, but no future values.
        // Give its reason-less row unfamiliar values without changing the model IDs.
        var wireRows = recordedRows
        let fourthWireFallback = try #require(wireRows[3]["modelFallback"] as? [String: String])
        #expect(fourthWireFallback["category"] == nil)
        var futureFallback = try #require(wireRows[2]["modelFallback"] as? [String: String])
        futureFallback["by"] = "future_origin"
        futureFallback["category"] = "future_category"
        futureFallback["cause"] = "future_cause"
        wireRows[2]["modelFallback"] = futureFallback
        let futureEntries = try rows(of: AlfonsoChatBTests.entries(of: wireRows), values: ChatTranscriptFixture.messagesOnly)
        try #require(futureEntries.compactMap { $0.replyTurn?.ordinal } == [1, 2, 3, 4] && futureEntries.count == 4)
        let unknown = try #require(futureEntries[2].replyTurn?.modelFallback)
        #expect(unknown.by == "future_origin" && unknown.category == "future_category" && unknown.cause == "future_cause")
        let futureRow = try check(futureEntries[2], reply: "Reply 3.", sentence: generic)
        #expect(futureRow.bounds.height == TranscriptRowView.height(entry: entries[2], width: width))

        for category in ["future_category", nil] {
            var turn = try #require(entries[0].replyTurn)
            turn.modelFallback = TranscriptModelFallback(requested: fallbacks[0].requested, answered: fallbacks[0].answered,
                by: "client", category: category, cause: "refused_here")
            _ = try check(.turn(turn), reply: "Reply 1.", sentence: sentences[3])
        }

        let client = FallbackReasonRenderClient()
        await ModelNamesStore.shared(client: client).load(["claude-opus-4-8", "claude-opus-5-5"])
        var laterReply = try #require(entries[1].replyTurn)
        laterReply.modelFallback = TranscriptModelFallback(requested: fallbacks[1].requested, answered: fallbacks[1].answered,
            cause: "round")
        _ = try check(.turn(laterReply), reply: "Reply 2.",
                      sentence: "Claude Opus 4.8 answered after Claude Opus 5.5 refused an earlier request.",
                      linkScope: ChatLinkScope(client: client))
    }

    @Test func narrowCyberFallbackFitsTheWholeSentenceAtItsPremeasuredHeight() async throws {
        let entry = try #require(rows(of: entries(of: recorded("phone-reader-fallback-reason-v2")),
                                      values: ChatTranscriptFixture.messagesOnly).first)
        var plainReply = try #require(entry.replyTurn)
        plainReply.modelFallback = nil

        let width: CGFloat = 320
        let height = TranscriptRowView.height(entry: entry, width: width)
        let plainHeight = TranscriptRowView.height(entry: .turn(plainReply), width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        let client = FallbackReasonRenderClient()
        row.render(entry: entry, linkScope: ChatLinkScope(client: client)) { _ in }
        row.layoutIfNeeded()
        let note = try #require(visibleViews(in: row).compactMap { $0 as? TranscriptModelFallbackView }.first)
        let twoLines = 2 * ceil(note.font.lineHeight)
        #expect(note.numberOfLines == 2)
        #expect(abs(note.bounds.height - twoLines) <= 0.5)
        #expect(abs(height - plainHeight - TranscriptRowView.stackSpacing - twoLines) <= 0.5)

        func checkVisibleSentence(_ expected: String) {
            let unrestricted = UILabel()
            unrestricted.font = note.font
            unrestricted.numberOfLines = 0
            unrestricted.lineBreakMode = .byWordWrapping
            unrestricted.lineBreakStrategy = note.lineBreakStrategy
            unrestricted.text = expected
            let fullHeight = unrestricted.sizeThatFits(CGSize(width: note.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(fullHeight > note.font.lineHeight)
            #expect(fullHeight <= note.bounds.height + 0.5)
            #expect(note.text == expected && note.accessibilityLabel == expected)
            let fitted = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(fitted - height) <= 0.5)
        }

        checkVisibleSentence("claude-opus-4-8 answered after claude-opus-5-5 refused this request on cybersecurity grounds.")
        await ModelNamesStore.shared(client: client).load(["claude-opus-4-8", "claude-opus-5-5"])
        let named = "Claude Opus 4.8 answered after Claude Opus 5.5 refused this request on cybersecurity grounds."
        try #require(await WatchTestSupport.eventually { note.text == named })
        row.layoutIfNeeded()
        checkVisibleSentence(named)
        #expect(note.bounds.height == twoLines)
        #expect(TranscriptRowView.height(entry: entry, width: width) == height)
    }

    private nonisolated static var fallbackReasonRenderOutput: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CHAT_FALLBACK_REASON_RENDER_OUT"] ?? environment["TEST_RUNNER_CHAT_FALLBACK_REASON_RENDER_OUT"],
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @Test(.enabled(if: RunnerContract096DrawingTests.fallbackReasonRenderOutput != nil))
    func fallbackReasonsRenderInLightAndDarkAt402Points() async throws {
        let directory = try #require(Self.fallbackReasonRenderOutput)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chat = try ChatListComputer(entries(of: recorded("phone-reader-fallback-reason-v2")) + [.chat(isWorking: false)])
        let client = ChatListHost(chat: chat, other: FallbackReasonRenderClient())
        await ModelNamesStore.shared(client: client).load(["claude-opus-4-8", "claude-opus-5-5"])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }

        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .light ? "light" : "dark"
            let screen = AlfonChatViewController(agentLabel: "Agent", session: "fallback-reason-\(UUID())",
                client: client, harness: "claude-code", levelWiring: .fixture(),
                store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
                outbox: .scratch(),
                copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
                isForeground: { true })
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = .large
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKey()
            }
            screen.loadViewIfNeeded()
            window.layoutIfNeeded()

            let list = try #require(screen.collectionView)
            #expect(list.bounds.width == width)
            let expected = ["Reply 1.", "Reply 2.", "Reply 3.", "Reply 4.",
                            "Claude Opus 4.8 answered after Claude Opus 5.5 refused this request on cybersecurity grounds.",
                            "Claude Opus 4.8 answered after Claude Opus 5.5 refused an earlier request on cybersecurity grounds.",
                            "Answered by Claude Opus 4.8 instead of Claude Opus 5.5.",
                            "Claude Opus 4.8 answered after Claude Opus 5.5 refused this request."]
            try #require(await ChatScreenSupport.eventually {
                window.layoutIfNeeded()
                let words = list.visibleCells.flatMap { drawnText(in: $0) }
                let notes = list.visibleCells.flatMap { visibleViews(in: $0) }.compactMap { $0 as? TranscriptModelFallbackView }
                return notes.count == 4 && expected.allSatisfy(words.contains)
            }, "All four sample replies must be visible in \(appearance) appearance")

            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            var drawn = false
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try #require(drawn)
            try ChatUIAuditExport(output: directory).save(image, appearance)
        }
    }

    private func draw(_ entry: AlfonChatEntry, onSelectSystemPrompt: ((AgentTranscriptMessage) -> Void)? = nil,
                      linkScope: ChatLinkScope? = nil,
                      source: SourceLocation = #_sourceLocation) -> TranscriptRowView {
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: entry, linkScope: linkScope, onSelectSystemPrompt: onSelectSystemPrompt) { _ in }
        row.layoutIfNeeded()
        let fitted = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(height > 0 && abs(height - fitted) < 1, "\(entry.id): measured \(height)pt, drew \(fitted)pt",
                sourceLocation: source)
        return row
    }

    private func visibleViews(in view: UIView) -> [UIView] {
        guard !view.isHidden, view.alpha > 0 else { return [] }
        return [view] + view.subviews.flatMap { visibleViews(in: $0) }
    }

    private func drawnText(in row: UIView) -> [String] {
        visibleViews(in: row).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }
            .filter { !$0.isEmpty }
    }

    private func report(_ sample: String, turn: AgentTranscriptMessage, row: TranscriptRowView?) {
        let text = row.map { drawnText(in: $0) } ?? []
        print("CONTRACT_096 \(sample) row \(turn.ordinal) \(row?.bounds.height ?? 0)pt: \(text)")
    }
}

private struct FallbackReasonRenderClient: ManagementClient {
    let computerID: String? = "fallback-reason-render-\(UUID())"

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.displayModelNames.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.displayModelNames.rawValue:
            return Data(#"{"models":{"claude-opus-4-8":{"name":"Claude Opus 4.8"},"claude-opus-5-5":{"name":"Claude Opus 5.5"}}}"#.utf8)
        default: throw ManagementCallError(message: "Unexpected method \(method)")
        }
    }
}

@MainActor
private final class ChatUIAuditExport {
    static let fixtures = TestFolders.fixtures
    let output: URL
    let width: CGFloat = 402
    var contentWidth: CGFloat { width - 2 * TranscriptRowView.horizontalPadding }
    var images: [String: UIImage] = [:]
    var groups: [String: [String]] = [:]

    init(output: URL) { self.output = output }

    func bytes(_ pack: String, _ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtures.appendingPathComponent("\(pack)/\(name).json"))
    }

    func result(_ pack: String, _ name: String) throws -> [String: Any] {
        let wire = try ToolDisplayWire.object(bytes(pack, name))
        return try #require(wire["result"] as? [String: Any])
    }

    func turns(_ pack: String, _ name: String) throws -> [AgentTranscriptMessage] {
        AgentTranscriptDecoder.decode(try result(pack, name)).messages
    }

    func save(_ image: UIImage, _ name: String, group: String? = nil) throws {
        try #require(image.cgImage?.width == 1_206 && image.size.height > 0, "Invalid dimensions for \(name)")
        let png = try #require(image.pngData())
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        print("CHAT_UI_AUDIT_PNG \(name).png \(Int(image.size.height))pt")
        if let group {
            images[name] = image
            groups[group, default: []].append(name)
        }
    }

    func snapshot(_ content: UIView, height: CGFloat, child: UIViewController? = nil,
                  settle: () throws -> Void = {}) throws -> UIImage {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(874, height))
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = host
        host.view.backgroundColor = AgentPagePalette.UIColors.paper
        if let child { host.addChild(child) }
        if content.backgroundColor == nil { content.backgroundColor = AgentPagePalette.UIColors.paper }
        host.view.addSubview(content)
        child?.didMove(toParent: host)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.isHidden = false
        content.frame = CGRect(x: 0, y: 0, width: width, height: ceil(height))
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        content.layoutIfNeeded()
        try settle()
        content.layoutIfNeeded()
        return try capture(content)
    }

    func capture(_ content: UIView) throws -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        var drawn = false
        let image = UITraitCollection(userInterfaceStyle: .light).performDrawing {
            UIGraphicsImageRenderer(bounds: content.bounds, format: format).image { context in
                AgentPagePalette.UIColors.paper.setFill()
                context.fill(content.bounds)
                drawn = content.drawHierarchy(in: content.bounds, afterScreenUpdates: true)
            }
        }
        try #require(drawn, "UIKit could not draw \(type(of: content))")
        return image
    }

    func row(_ entry: AlfonChatEntry, _ name: String, store: RichReplyStore? = nil,
             toolRows: [Int: ToolRowPrepared] = [:], notices: SessionNoticesStore? = nil) throws {
        let view = TranscriptRowView()
        let height = TranscriptRowView.height(entry: entry, width: width, store: store, notices: notices, toolRows: toolRows)
        try #require(height > 2 * TranscriptRowView.verticalPadding, "Empty row: \(name)")
        let rich = entry.replyTurn.flatMap { store?.prepared(for: $0, entryID: entry.id, width: contentWidth) }
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.render(entry: entry, notices: notices, rich: rich, toolRows: toolRows, onSelectCall: { _ in })
        try save(snapshot(view, height: height), name, group: "chat")
    }

    func hosted<V: View>(_ view: V, height: CGFloat) throws -> UIImage {
        let controller = UIHostingController(rootView: view.environment(\.colorScheme, .light))
        return try snapshot(controller.view, height: height, child: controller)
    }

    func finish() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        for (group, names) in groups.sorted(by: { $0.key < $1.key }) {
            let tiles = try names.map { name in (name, try #require(images[name])) }
            let labelHeight: CGFloat = 24
            let height = tiles.reduce(CGFloat.zero) { $0 + labelHeight + $1.1.size.height }
            let image = UITraitCollection(userInterfaceStyle: .light).performDrawing {
                UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
                    AgentPagePalette.UIColors.paper.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    var y: CGFloat = 0
                    for (name, tile) in tiles {
                        (name as NSString).draw(at: CGPoint(x: 16, y: y + 5), withAttributes: [
                            .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                            .foregroundColor: AgentPagePalette.UIColors.inkSoft,
                        ])
                        tile.draw(at: CGPoint(x: 0, y: y + labelHeight))
                        y += labelHeight + tile.size.height
                    }
                }
            }
            try save(image, "\(group)-contact-sheet")
        }
    }
}

private extension UITraitCollection {
    func performDrawing(_ draw: () -> UIImage) -> UIImage {
        var image: UIImage!
        performAsCurrent { image = draw() }
        return image
    }
}

private extension ChatUIAuditExport {
    func transcript() async throws {
        let say = try turns("phone-reader-say-v5", "07-newest-page-with-records")
        let user = try #require(say.first { $0.role == "user" })
        let spokenTurn = try #require(say.first { !$0.spokenMessages.isEmpty })
        let spoken = try #require(spokenTurn.spokenMessages.first)
        try row(.turn(user), "user-text")
        try row(.sent(SentMessage(text: ChatQuotes.message(parts: [.quote(spoken.replyTo?.quote ?? user.text),
            .text("Yes, please share the gate log.")]))), "user-quote")
        let voiceFixture = try ToolDisplayWire.object(bytes("phone-voice-message-v3", "result_done"))
        let voice = try #require((voiceFixture["answer"] as? [String: Any])?["result"] as? [String: Any])
        try row(.sent(SentMessage(text: try #require(voice["text"] as? String), fromRecording: true)), "user-voice")

        // Local photo bytes are not part of a transcript reply. Give the same
        // caption a wide, tall and square preview to exercise the photo layout.
        let photos = [CGSize(width: 320, height: 200), CGSize(width: 180, height: 270), CGSize(width: 240, height: 240)]
            .enumerated().map { index, size in
                let data = UIGraphicsImageRenderer(size: size).pngData { context in
                    let colors: [UIColor] = [.systemTeal, .systemIndigo, .systemOrange]
                    colors[index].setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    for line in 0..<6 {
                        UIColor.white.withAlphaComponent(0.7 - Double(line) * 0.08).setFill()
                        context.fill(CGRect(x: 18, y: 26 + 16 * line, width: Int(size.width) - 50 - 12 * line, height: 5))
                    }
                }
                return SentAttachment(filename: "gate-\(index + 1).png", mime: "image/png", encodedByteCount: data.count, thumbnail: data)
            }
        try row(.sent(SentMessage(text: "Here is the gate log.", attachments: Array(photos.prefix(1)))), "user-photo")
        try row(.sent(SentMessage(text: "", attachments: photos)), "user-photos")

        var prose = spokenTurn
        prose.toolCalls = []; prose.blockSummaries = []; prose.richUi = nil
        prose.text += "\n\n## Report\n\n- The build passed.\n- See the gate log for the full results.\n\n```text\nTEST SUCCEEDED\n```"
        try row(.turn(prose), "agent-prose")
        let richTurn = try ReplyStreamingTestsHelpers.message()
        let richEntry = AlfonChatEntry.turn(richTurn)
        let sayEntry = AlfonChatEntry.message(spokenTurn, spoken)
        let store = RichReplyStore()
        _ = await store.prepare([richEntry, sayEntry], width: contentWidth)
        try #require(store.prepared(for: richTurn, entryID: richEntry.id, width: contentWidth) != nil)
        try row(richEntry, "agent-rich", store: store)
        try row(sayEntry, "agent-say", store: store)
        for (pack, file, name) in [
            ("phone-reader-run-endings-v1", "02-max-steps-details", "run-max-steps"),
            ("phone-reader-run-endings-v1", "06-cancelled-details", "run-cancelled"),
            ("phone-reader-run-awaits-v3", "05-details-auth-required", "run-waiting-for-you"),
        ] {
            let run = try #require(AgentTranscriptDecoder.lastRun(from: result(pack, file)["lastRun"]))
            try row(.runOutcome(run), name)
        }

        let refusal = "phone-reader-send-host-refused-v2"
        let request = try ToolDisplayWire.object(bytes(refusal, "01-send-refused.request"))
        let params = try #require(request["params"] as? [String: Any])
        let text = try #require(params["text"] as? String)
        for (hasRefusal, name) in [(true, "send-problem-refused"), (false, "send-problem-waiting")] {
            let rig = SendingRig()
            if hasRefusal {
                rig.studio.answers("session.enqueue_user_message", try RecordedSendAnswer.decode(bytes(refusal, "01-send-refused")))
                rig.studio.comes()
            }
            let letter = SendingRig.letter(text)
            try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
            try #require(await rig.eventually {
                guard let message = rig.driver.message(letter.id), message.hasStopped == hasRefusal else { return false }
                return message.trouble() != nil
            })
            let trouble = try #require(rig.driver.message(letter.id)?.trouble())
            var unsent = SentMessage(id: letter.id, text: text)
            unsent.standing = .init(trouble: trouble)
            if hasRefusal { try row(.sent(unsent), "send-problem-mark") }
            let chat = AlfonChatViewController(agentLabel: "Ada", session: "ses_1", client: rig.studio, harness: "opencode2",
                                              levelWiring: .fixture(), store: SentMessageStore(directory: rig.folder.appendingPathComponent("looks")),
                                              outbox: rig.driver)
            let card = SendProblemCard(trouble: trouble, actions: chat.cardActions(for: unsent, trouble))
            try await sendProblem(card, for: unsent, name: name)
        }
    }

    func sendProblem(_ card: SendProblemCard, for unsent: SentMessage, name: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 380)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = controller
        defer { window.isHidden = true; window.rootViewController = nil }
        window.isHidden = false
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        let entry = AlfonChatEntry.sent(unsent)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 300, width: width,
            height: TranscriptRowView.height(entry: entry, width: width)))
        row.render(entry: entry, onSelectCall: { _ in })
        controller.view.addSubview(row)
        window.layoutIfNeeded()
        row.layoutIfNeeded()
        let mark = try #require(ToolRowSamples.descendants(row, SendProblemMarkButton.self).first)
        let delegate = SendProblemPopoverDelegate()
        card.present(from: controller, at: mark, delegate: delegate)
        try await Task.sleep(for: .milliseconds(400))
        try #require(controller.presentedViewController is SendProblemCardHost)
        try save(capture(window), name, group: "chat")
        withExtendedLifetime(delegate) {}
    }

    func wakes() async throws {
        let pack = "phone-reader-wake-records-v1"
        let reply = try SessionWakeRecordsReply.decode(bytes(pack, "02-wake-records"))
        let record = try #require(reply.messages["msg_1"])
        let turn = try #require(try turns(pack, "01-page").first { $0.messageID == "msg_1" })
        for (kind, name) in [("peer_message", "wake-received"), ("room_post", "wake-room"),
                              ("work_result", "wake-work-result"), ("approval_card", "wake-approval")] {
            let item = try #require(record.items.first { $0.kind == kind })
            var message = turn
            message.wakeResolution = .init(record: .init(items: [item], omittedItems: nil))
            if kind == "room_post" { message.wakeRoomTitles = ["rm_example": "Release room"] }
            try row(.turn(message), name)
        }
        var folded = turn
        folded.wakeResolution = .init(record: nil)
        try row(.turn(folded), "notice-folded")
        folded.noticeExpanded = true
        try row(.turn(folded), "notice-open")
        let answersPack = "phone-reader-wake-ask-answer-v1"
        let answers = try SessionWakeRecordsReply.decode(bytes(answersPack, "02-wake-records"))
        var count = 0
        for var turn in try turns(answersPack, "01-page") {
            guard let id = turn.messageID, let record = answers.messages[id] else { continue }
            for item in record.items where item.askAnswer != nil {
                turn.wakeResolution = .init(record: .init(items: [item], omittedItems: nil))
                count += 1
                try row(.turn(turn), "wake-ask-answer-\(count)")
            }
        }
        try #require(count > 0)
        try await moduleNotices()
    }
}

private extension ChatUIAuditExport {
    func moduleNotices() async throws {
        let pack = "phone-reader-notice-records-aft-v6"
        let reply = try SessionWakeRecordsReply.decode(bytes(pack, "02-wake-records-with-notices"))
        let rowTemplate = try template(try result(pack, "05-template-bash_finished-row")["template"])
        let pageTemplate = try template(try result(pack, "06-template-bash_finished-page")["template"], profile: .page)
        let cases = ["msg_2": "finished", "msg_3": "failed", "msg_4": "stopped", "msg_5": "timed-out",
                     "msg_6": "watch-match", "msg_7": "watch-exit"]
        for var turn in try turns(pack, "01-page") {
            guard let id = turn.messageID, let record = reply.notices[id], let name = cases[id] else { continue }
            let source = NoticeCardSource(record: record, templates: .init(provider: record.sender, row: rowTemplate, page: pageTemplate))
            turn.wakeResolution = .init(record: reply.messages[id], notice: source)
            turn.noticeMeasurement = try #require(await NoticeCardView.prepare(source, width: contentWidth, textSize: "large"))
            try row(.turn(turn), "module-notice-\(name)")
            if name == "failed" {
                let input = try #require(record.templateInput(page: true))
                let measured = await ToolRowPreparer.shared.preparePage(template: pageTemplate, input: input, width: width - 40, textSize: "large")
                guard case let .content(measurement)? = measured else { throw ExportError.page(name) }
                let page = ToolPageViewController(notice: source, measurement: measurement, context: .init(),
                    contentWidth: width - 40, shells: nil) { _ in nil }
                try navigation(page, "module-notice-page")
            }
        }
        let riding = try SessionNoticesReply.decode(bytes(pack, "03-notices-riding"))
        let record = try #require(riding.calls["ck_one"]?.first?.noticeRecord)
        let runningTemplate = try template(try result(pack, "07-template-bash_still_running-row")["template"])
        let running = NoticeCardSource(record: record, templates: .init(provider: record.sender, row: runningTemplate, page: nil))
        let measured = try #require(await NoticeCardView.prepare(running, width: contentWidth, textSize: "large"))
        let view = NoticeCardView(measurement: measured)
        try inset(view, "module-notice-running", height: NoticeCardView.height(measured))
    }

    enum ExportError: Error { case page(String) }

    func template(_ document: Any?, profile: OccipitalToolTemplateProfile = .row) throws -> ToolRowTemplate {
        let json = try #require(document.flatMap { ToolCallJSON.encode($0) })
        return try #require(ToolRowTemplate.admit(json: json, digest: ToolDisplayCache.digest(json),
            version: PushAppDelegate.richUIVersion, profile: profile))
    }

    func inset(_ view: UIView, _ name: String, height: CGFloat) throws {
        let host = UIView()
        host.addSubview(view)
        view.frame = CGRect(x: TranscriptRowView.horizontalPadding, y: TranscriptRowView.verticalPadding,
                            width: contentWidth, height: height)
        try save(snapshot(host, height: height + 2 * TranscriptRowView.verticalPadding), name, group: "chat")
    }

    func navigation(_ page: UIViewController, _ name: String, height: CGFloat = 460) throws {
        let controller = UINavigationController(rootViewController: page)
        try save(snapshot(controller.view, height: height, child: controller), name, group: "tool-page")
    }

    func toolEntry(_ name: String, input: String, finish: Bool = true) throws -> AlfonChatEntry {
        let fields = try #require(ToolCallJSON.decode(input) as? [String: Any])
        var call: [String: Any] = ["name": name, "callId": "audit-\(name)", "callKey": "audit-\(name)",
            "input": fields, "arguments": input, "argumentsTruncated": false, "schemaPin": "tp1:audit:\(name)",
            "phase": finish ? "answered" : "running", "startedAtMs": 500, "outputBytes": 24]
        if finish { call["finishedAtMs"] = 1_500 }
        let turn = try #require(AgentTranscriptDecoder.decode(["messages": [[
            "role": "assistant", "text": "", "messageId": "audit-\(name)", "ordinal": 1,
            "blockSummaries": [name], "toolCalls": [call],
        ]]]).messages.first)
        return .turn(turn)
    }

    func tools() async throws {
        let message = try ToolRowSamples.message()
        let entry = AlfonChatEntry.turn(message)
        let rows = ToolRowStore(nowMs: { ToolRowSamples.now })
        rows.zone = "UTC"; rows.textSize = "large"; rows.beginDraw(0)
        var cache = try ToolRowSamples.cache()
        let display = ToolRowSamples.display(cache)
        await rows.prepare([entry], width: contentWidth, display: display)
        let pending = rows.rows(for: entry, width: contentWidth)
        try #require(pending[0] != nil)
        try row(entry, "tool-bash-without-record", toolRows: pending)
        let records = try ToolDisplaySamples.completedCalls()
        let key = try #require(message.toolCalls.first?.callKey)
        cache.mergeRecords(records, requested: [key]); display.restore(cache)
        _ = await rows.fillChangedRecords(display: display)
        let filled = rows.rows(for: entry, width: contentWidth)
        try #require(filled[0]?.timing.fillFailed == false)
        try row(entry, "tool-bash-with-record", toolRows: filled)

        for (tool, variant) in [("bash", "preview-waiting"), ("bash", "preview-filled"),
                                ("edit", "header-waiting"), ("edit", "header-filled")] {
            let vector = try EngineFixtures.vector("template-\(tool)-row-\(variant).json").toolTemplate()
            let toolRow = ToolRowTemplate(digest: "\(tool)-\(variant)", source: vector.source, dialect: vector.executionDialect)
            let input = ToolCallTemplateInput(input: vector.input, inputTruncatedFields: vector.truncatedFields,
                view: vector.view, nowMs: vector.nowMs, zone: vector.zone)
            let measured = try #require(await ToolRowPreparer.shared.prepare(template: toolRow, input: input,
                width: contentWidth, textSize: "large"))
            var timing = ToolSlotTiming()
            timing.waitsIndefinitely = !variant.hasSuffix("filled")
            let entry = try toolEntry(tool, input: vector.input, finish: variant.hasSuffix("filled"))
            try row(entry, "tool-\(tool)-\(variant)", toolRows: [0: .init(measurement: measured, timing: timing)])
        }
        for (name, file, fields) in [
            ("write", "write-row-2999df7c", #"{"filePath":"Sources/App/Chat/SendProblem.swift","content":"// Render the problem when a message is refused."}"#),
            ("computer_use", "computer_use-row-a7dfe3b6", #"{"action":"read_state","target":"Calculator"}"#),
        ] {
            let document = try ToolDisplayWire.object(bytes("tool-page-templates", file))
            let source = try #require(document["source"] as? String)
            let dialect = try #require(document["executionDialect"] as? String)
            let toolRow = ToolRowTemplate(digest: file, source: Data(source.utf8), dialect: dialect)
            let entry = try toolEntry(name, input: fields)
            let call = try #require(entry.replyTurn?.toolCalls.first)
            let key = try #require(call.callKey)
            let reply = ToolCallRecordsReply.decode(["calls": [key: ["record": ["outcome": "success", "durationMs": 12]]]])
            let input = try #require(ToolCallTemplateInput.row(for: call, records: reply, nowMs: 1_500, zone: "UTC"))
            let measured = try #require(await ToolRowPreparer.shared.prepare(template: toolRow, input: input,
                width: contentWidth, textSize: "large"))
            try row(entry, "tool-\(name)", toolRows: [0: .init(measurement: measured, timing: .init())])
        }
        let pinned = try turns("phone-reader-tool-display-v12", "01-page-with-call-keys")
        let known = pinned.flatMap(\.toolCalls)
        let read = try #require(known.first { $0.name == "read" })
        let folded = try AlfonsoChatBTests.rows(of: ChatListSample.entries(pinned), values: ChatTranscriptFixture.everything)
        let plain = try #require(folded.first { entry in
            if case .fold(let row) = entry { return row.call != nil }
            return false
        })
        try row(plain, "tool-folded-call")
        try navigation(ToolCallDetailViewController(call: read), "tool-fallback-details")
        try await editPage()
        try compactAsk()
    }

    func editPage() async throws {
        let vector = try EngineFixtures.vector("template-edit-page-diff.json").toolTemplate()
        let entry = try toolEntry("edit", input: vector.input)
        let call = try #require(entry.replyTurn?.toolCalls.first)
        let prepared = await ToolRowPreparer.shared.preparePage(
            template: .init(digest: "edit-page-diff", source: vector.source, dialect: vector.executionDialect),
            input: .init(input: vector.input, inputTruncatedFields: vector.truncatedFields,
                         view: vector.view, nowMs: vector.nowMs, zone: vector.zone),
            width: width - 40, textSize: "large")
        guard case let .content(measurement)? = prepared else { throw ExportError.page("edit") }
        let page = ToolPageViewController(call: call, wholeCall: call, records: .init(), measurement: measurement,
            context: .init(), contentWidth: width - 40, display: nil,
            loadWholeCall: { nil }, loadDetail: { nil }, prepare: { _, _, _, _, _ in nil }, openShells: nil)
        try navigation(page, "tool-template-edit-page")
    }

    func compactAsk() throws {
        let reply = try SessionWakeRecordsReply.decode(bytes("phone-reader-wake-ask-answer-v1", "02-wake-records"))
        let answer = try #require(reply.messages.sorted { $0.key < $1.key }.flatMap { $0.value.items.compactMap(\.askAnswer) }.first)
        let input = try #require(ToolCallJSON.encode(["question": answer.question]))
        let entry = try toolEntry("ask", input: input)
        let call = try #require(entry.replyTurn?.toolCalls.first)
        let question = try #require(TranscriptAskQuestion(call))
        for (record, open, name) in [(TranscriptAskRecord.checking, false, "checking"),
                                    (.filed(answer.askID), true, "waiting"), (.closed, false, "closed")] {
            let card = TranscriptAskCard(question: question, open: { _ in })
            card.apply(record, isOpen: open)
            try inset(card, "tool-ask-\(name)", height: TranscriptAskCard.height(for: question, width: contentWidth))
        }
    }
}

private extension ChatUIAuditExport {
    func chrome() async throws {
        for (name, text, hasNotice) in [
            ("composer-idle", "", false),
            ("composer-draft", "Could you share the gate log?", false),
            ("composer-stop-with-notice", "", true),
        ] {
            try save(composerImage(text: text, showsStop: hasNotice,
                notice: hasNotice ? "Hold to stop" : nil), name, group: "chat")
        }
        try save(composerImage(text: "", thinking: true), "thinking-bud", group: "chat")
        try save(composerImage(text: "", thinking: true, reduceMotion: true), "thinking-reduced-motion", group: "chat")
        let fixture = try HeadModelSamples.sessionReply("01-details-default-effort", method: .sessionDetails)
        let model = try #require(try WorkSessionDetails.decode(fixture).model)
        let content = CreaturePanelContent(topRow: .switchable(.init(provider: model.provider ?? "", model: model.model,
            variant: model.variant)), pendingChange: false, context: .unmanaged, defaultVariant: model.defaultVariant)
        try save(composerImage(text: "", panel: content), "creature-panel", group: "chat")
        var pending = content; pending.pendingChange = true
        try save(composerImage(text: "", panel: pending), "creature-panel-pending", group: "chat")
        let route = DetailsRoute(computerKey: nil, harness: "broca", session: "audit-chat",
            agentName: "Example head", tint: .neutral)
        let details = DetailsScreen(route: route, client: nil)
        try save(snapshot(details.view, height: 220, child: details), "chat-details-header", group: "chat-details")
    }

    func composerImage(text: String, showsStop: Bool = false,
                       notice: String? = nil, thinking: Bool = false, reduceMotion: Bool = false,
                       panel: CreaturePanelContent? = nil) throws -> UIImage {
        let host = UIView()
        let field = ComposerTextField()
        field.placeholder = "Message Example head"
        field.text = text
        let bar = ScreenComposerContainer(field: field)
        // An empty bar that can stop nothing shows no control in the send button's place.
        let hasControl = !text.isEmpty || showsStop
        bar.setChrome(attachOffered: true, attachEnabled: true, attachmentSources: .photosAndFiles,
            hasSendControl: hasControl, isSending: false, attachments: [], showsStop: showsStop)
        bar.setLayout(editing: !text.isEmpty, stacked: false, hasSendControl: hasControl, hasAttachments: false)
        let avatar = UIImage(systemName: "apple.meditate", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
        bar.setLeadingAvatar(avatar?.withTintColor(AgentPagePalette.UIColors.inkSoft, renderingMode: .alwaysOriginal))
        let height: CGFloat = panel == nil ? (thinking ? 180 : 120) : 300
        host.addSubview(bar)
        let banner = ComposerBannerView()
        if let notice {
            banner.configure(sendError: notice, width: width, tone: .neutral)
            host.addSubview(banner)
        }
        bar.frame = CGRect(x: 0, y: height - bar.requiredHeight - 12, width: width, height: bar.requiredHeight)
        banner.frame = CGRect(x: 0, y: bar.frame.minY - 4 - banner.requiredHeight, width: width, height: banner.requiredHeight)
        let presenter = panel.map { CreaturePanelPresenter(page: host, composer: bar, content: $0, choices: []) }
        return try snapshot(host, height: height) {
            if thinking {
                bar.receiveThinking(.visibility(true))
                // Put the wait in its steady state rather than timing a frame of the send animation.
                bar.receiveThinking(.resume(id: "audit", acceptedAt: CACurrentMediaTime()))
                bar.receiveThinking(.reduceMotion(true))
                if !reduceMotion { bar.receiveThinking(.reduceMotion(false)) }
            }
            presenter?.open(animated: false)
        }
    }
}
