import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct FailedReplyTests {
    static let sentences: [String: String] = [
        "failed-assistant-3": "The model's provider refused this request (400).",
        "failed-assistant-4": "The model's provider needs you to sign in again.",
        "failed-assistant-5": "The reply reached the model's output limit and stopped.",
        "failed-assistant-6": "This reply was stopped.",
        "failed-assistant-7": "This reply failed.",
        "failed-assistant-8": "The model's provider refused this request (529).",
    ]

    static func sample() throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/transcript-claim-v1.1/opencode-failed-assistant.json"))
    }

    static func rows() throws -> [[String: Any]] {
        let page = try #require(JSONSerialization.jsonObject(with: sample()) as? [String: Any])
        return try #require(page["messages"] as? [[String: Any]])
    }

    static func page() throws -> AgentTranscriptPage { AgentTranscriptDecoder.decode(["messages": try rows()]) }

    /// The recorded chat as entries of the chat list, in its order.
    static func entries() throws -> [ChatListSample] {
        try rows().map { row in
            let number = try #require(row["ordinal"] as? Int) + 1
            guard row["role"] as? String == "assistant" else { return .person(row["text"] as? String ?? "", message: number) }
            return .step(row, message: number)
        }.sorted { $0.place < $1.place }
    }

    @Test func recordedFailuresDrawTheirExactSentencesInsteadOfAnUnfinishedGuess() throws {
        let page = try Self.page()
        #expect(page.messages.count == 9)
        for message in page.messages {
            let entry = AlfonChatEntry.turn(message)
            let height = TranscriptRowView.height(entry: entry, width: 393)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
            row.render(entry: entry, onSelectCall: { _ in })
            row.layoutIfNeeded()
            let labels = descendants(row).flatMap { [($0 as? UILabel)?.text, $0.accessibilityLabel].compactMap { $0 } }
            if let expected = Self.sentences[message.messageID ?? ""] {
                #expect(labels.contains(expected), "Missing failure sentence for \(message.messageID ?? "")")
            } else {
                #expect(!labels.contains { Self.sentences.values.contains($0) })
            }
            #expect(!labels.contains { $0.contains("This reply never finished.") })
            let drawnHeight = ceil(row.systemLayoutSizeFitting(CGSize(width: 393, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
            #expect(drawnHeight == height)
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @Test func roundedNoteHeightStaysInsideTheNoteInsteadOfStretchingProse() throws {
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", text: """
            intro line
            ```
            wide    code    line
                indented line
            ```
            closing line
            """, blockSummaries: [], createdAtMs: 1_760_000_000_000)
        for width: CGFloat in [340, 374, 402, 438] {
            let entry = AlfonChatEntry.turn(message)
            let height = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            row.render(entry: entry, onSelectCall: { _ in })
            row.layoutIfNeeded()
            row.layoutIfNeeded()
            let note = try #require(descendants(row).compactMap { $0 as? TranscriptReplyNoteView }.first)
            let promisedNoteHeight = TranscriptReplyNoteView.height(
                for: TranscriptReplyNoteView.unfinishedText,
                width: width - 2 * TranscriptRowView.horizontalPadding)
            #expect(note.bounds.height == promisedNoteHeight)
            let fitted = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(fitted == height)
        }
    }

    @Test func signInCaptionOmitsTheComputerAndMeasuresItsWrappedText() throws {
        let sentence = "The model's provider needs you to sign in again."
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", text: "", blockSummaries: [], createdAtMs: 1,
            error: .init(name: "ProviderAuthError", message: "Token refresh failed"))
        let entry = AlfonChatEntry.turn(message)
        let width: CGFloat = 180
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: entry, onSelectCall: { _ in })
        row.layoutIfNeeded()
        let label = try #require(descendants(row).compactMap { $0 as? UILabel }.first { $0.text?.hasSuffix(sentence) == true })
        #expect(label.numberOfLines == 0)
        let fullText = UILabel()
        fullText.font = label.font
        fullText.numberOfLines = 0
        fullText.text = sentence
        let needed = ceil(fullText.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height)
        #expect(label.bounds.height >= needed)
        #expect(needed > ceil(label.font.lineHeight))
        #expect(height >= needed + 2 * TranscriptRowView.verticalPadding)
        #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
        let icon = try #require(descendants(row).compactMap { $0 as? UIImageView }.first)
        let iconInText = icon.convert(icon.bounds, to: label)
        #expect(iconInText.minY >= -1 && iconInText.maxY <= label.font.lineHeight + 1)
    }

    @Test func abandonedRepliesPreferRecordedErrorsAndAllThreeNoteStatesMeasureWhatTheyDraw() async throws {
        let error = AgentTranscriptError(name: "APIError", message: "Provider details", statusCode: 400)
        let cases: [(AgentTranscriptMessage, Bool, Bool)] = [
            (.init(ordinal: 1, role: "assistant", messageID: "unfinished", text: "", blockSummaries: [], createdAtMs: 1), true, false),
            (.init(ordinal: 2, role: "assistant", messageID: "failed", text: "", blockSummaries: [], createdAtMs: 1, error: error), false, true),
            (.init(ordinal: 3, role: "assistant", messageID: "recent", text: "", blockSummaries: [],
                   createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000)), false, false),
        ]
        #expect(cases[0].0.isAbandoned() && cases[1].0.isAbandoned())
        // The one that may still go on says nothing, so it has no row yet.
        let entries: [ChatListSample] = [
            .step(["messageId": "unfinished", "createdAtMs": 1], message: 1),
            .step(["messageId": "failed", "createdAtMs": 1,
                "error": ["name": "APIError", "message": "Provider details", "statusCode": 400]],
                  message: 2),
            .step(["messageId": "recent", "createdAtMs": Int(Date().timeIntervalSince1970 * 1_000)], message: 3),
        ]
        let drawn = await ChatListSample.drawing(entries, values: ChatTranscriptFixture.messagesOnly).rows
        #expect(drawn.compactMap(\.replyTurn?.messageID) == ["unfinished", "failed"])
        for (message, unfinished, failed) in cases {
            let entry = AlfonChatEntry.turn(message)
            let height = TranscriptRowView.height(entry: entry, width: 393)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
            row.render(entry: entry, onSelectCall: { _ in })
            row.layoutIfNeeded()
            let labels = descendants(row).compactMap { ($0 as? UILabel)?.text }
            #expect(labels.filter { $0.contains("This reply never finished.") }.count == (unfinished ? 1 : 0))
            #expect(labels.filter { $0.hasSuffix("The model's provider refused this request (400).") }.count == (failed ? 1 : 0))
            #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: 393, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
        }
    }

    @Test func anErrorKeepsWhatTheProviderSaid() throws {
        let messages = try Self.page().messages
        let api = try #require(messages.first { $0.messageID == "failed-assistant-3" }?.error)
        #expect(api.name == "APIError")
        #expect(api.statusCode == 400 && api.isRetryable == false)
        #expect(api.message == "messages.89.content.10: `thinking` or `redacted_thinking` blocks in the latest assistant message cannot be modified")
        #expect(messages.first { $0.messageID == "failed-assistant-8" }?.error?.isRetryable == true)
        #expect(messages.first { $0.messageID == "failed-assistant-5" }?.error?.message == "")
        #expect(messages.filter { $0.messageID?.hasPrefix("failed-") != true }.allSatisfy { $0.error == nil })
        #expect(AgentTranscriptError(name: "FutureProviderError", message: "New details", statusCode: 418)
            .reportingText() == "This reply failed.")
        #expect(AgentTranscriptError(name: "APIError", message: "").reportingText() == "The model's provider returned an error.")
        #expect(AgentTranscriptError(name: "ProviderAuthError", message: "").reportingText() == "The model's provider needs you to sign in again.")
    }

    /// A reply that failed without a word has its row at every level.
    @Test func aFailedReplyStandsInTheChatAtEveryLevel() async throws {
        let entries = try Self.entries()
        for values in [ChatTranscriptFixture.messagesOnly, ChatTranscriptFixture.everything] {
            let drawn = await ChatListSample.drawing(entries, values: values).rows.compactMap(\.replyTurn?.messageID)
            #expect(drawn.filter { Self.sentences.keys.contains($0) } == Self.sentences.keys.sorted())
        }
    }

    /// All entries of a step say what went wrong with it. The chat says it
    /// once: under the step's last words, or in a row of its own when the step
    /// ends without any.
    @Test(arguments: [true, false])
    func aStepSaysOnceWhatWentWrong(endsInWords: Bool) async throws {
        let step: [String: Any] = ["error": ["name": "APIError", "message": "Provider details", "statusCode": 400]]
        var entries: [ChatListSample] = [
            .passage("Looking.", message: 1, part: 0, final: false),
            .call("read", message: 1, part: 1, input: ["path": "a.swift"]),
        ]
        if endsInWords { entries.append(.passage("It says", message: 1, part: 2)) }
        let rows = await ChatListSample.drawing(entries.map { $0.with(state: $0.raw["state"] as? String, ["step": step]) }).rows
        let noted = rows.filter { entry in
            let row = TranscriptRowView()
            row.render(entry: entry, onSelectCall: { _ in })
            return descendants(row).contains { $0.accessibilityLabel == "The model's provider refused this request (400)." }
        }
        #expect(noted.count == 1)
        #expect(noted.first?.replyTurn?.text == (endsInWords ? "It says" : ""))
        #expect(rows.last { $0 != ChatFoldApplier.nowLine("") } == noted.first)
    }

    @Test func nonemptyProviderMessagesOpenSelectableQuotesWithStatus() throws {
        let page = try Self.page()
        let scope = ChatLinkScope(client: ChatListComputer())
        var selected: AgentTranscriptError?
        scope.openReplyError = { selected = $0 }
        for message in page.messages {
            let row = TranscriptRowView()
            row.render(entry: .turn(message), linkScope: scope, onSelectCall: { _ in })
            let button = descendants(row).compactMap { $0 as? UIControl }.first { $0.accessibilityIdentifier == "transcript-reply-error" }
            guard let error = message.replyError else { #expect(button == nil); continue }
            let captions = descendants(row).compactMap { ($0 as? UILabel)?.text }
            #expect(captions.count == 1)
            #expect(captions.allSatisfy { $0.hasSuffix(error.reportingText()) })
            if error.message.isEmpty { #expect(button == nil); continue }
            let control = try #require(button)
            #expect(control.accessibilityTraits.contains(.button))
            #expect(control.accessibilityHint == "Shows the provider's message")
            #expect(control.accessibilityLabel == Self.sentences[message.messageID ?? ""])
            selected = nil
            control.sendActions(for: .touchUpInside)
            #expect(selected == error)
            let sheet = ReplyErrorDetailViewController(error: try #require(selected))
            sheet.loadViewIfNeeded()
            #expect(sheet.title == Self.sentences[message.messageID ?? ""])
            let quote = try #require(descendants(sheet.view).compactMap { $0 as? UITextView }.first)
            #expect(quote.text == error.message)
            #expect(quote.isSelectable && !quote.isEditable && !quote.isScrollEnabled)
            #expect(quote.font == UIFont.preferredFont(forTextStyle: .body))
            #expect(quote.backgroundColor == UIColor.clear && quote.layer.cornerRadius == 0)
            let labels = descendants(sheet.view).compactMap { ($0 as? UILabel)?.text }
            if let status = error.statusCode { #expect(labels.contains("Status: \(status)")) }
            else { #expect(!labels.contains { $0.hasPrefix("Status:") }) }
        }
    }

    @Test func chatAndOpenSheetRenderAt393And320PointsInLightAndDark() async throws {
        let variants: [(CGFloat, UIUserInterfaceStyle)] = [(393, .light), (393, .dark), (320, .light), (320, .dark)]
        for (width, style) in variants {
            // A reply that was never finished says so under its words.
            let unfinished = ChatListSample.step([
                "messageId": "unfinished-assistant", "createdAtMs": 10, "text": "A partial answer"], message: 10)
            let screen = try ChatScreenSupport.makeScreen(
                client: ChatListComputer(try Self.entries() + [unfinished, .chat(isWorking: false)]), width: width, height: 852)
            let (window, controller) = (screen.window, screen.controller)
            window.overrideUserInterfaceStyle = style
            defer { window.isHidden = true }
            #expect(await ChatScreenSupport.eventually {
                descendants(controller.view).contains { $0.accessibilityLabel == Self.sentences["failed-assistant-3"] }
            })
            window.layoutIfNeeded()
            #expect(descendants(controller.view).contains { $0.accessibilityLabel == Self.sentences["failed-assistant-4"] })
            #expect(descendants(controller.view).compactMap { ($0 as? UILabel)?.text }.contains { $0.contains("This reply never finished.") })
            try capture(window, name: width == 393 ? "chat" : "chat-320", style: style)
            let control = try #require(descendants(controller.view).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == Self.sentences["failed-assistant-3"] })
            control.sendActions(for: .touchUpInside)
            #expect(await ChatScreenSupport.eventually { controller.presentedViewController is ReplyErrorDetailViewController })
            try await Task.sleep(for: .milliseconds(400))
            window.layoutIfNeeded()
            try capture(window, name: width == 393 ? "open-sheet" : "open-sheet-320", style: style)
            controller.dismiss(animated: false)
        }
    }

    private func capture(_ window: UIWindow, name: String, style: UIUserInterfaceStyle) throws {
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { window.layer.render(in: $0.cgContext) }
        let data = try #require(image.pngData())
        if let directory = try TestRenders.folder("failed-reply-renders") {
            try data.write(to: directory.appendingPathComponent("\(name)-\(style == .light ? "light" : "dark").png"))
        }
    }
}
