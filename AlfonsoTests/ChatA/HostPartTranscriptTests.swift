import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct HostPartTranscriptTests {
    private typealias Sample = ChatListSample

    private let rawHostText = "[Request interrupted by user]"

    private func message(codes: [String?], text: String = "Please continue.") throws -> AgentTranscriptMessage {
        var parts: [[String: Any]] = codes.map { code in
            var part: [String: Any] = ["type": "injected", "host": true, "text": rawHostText]
            if let code { part["hostCode"] = code }
            return part
        }
        if !text.isEmpty { parts.append(["type": "text", "text": text]) }
        return try #require(AgentTranscriptDecoder.decode(["messages": [[
            "ordinal": 1, "role": "user", "text": text, "parts": parts,
            "createdAtMs": 1_794_208_684_610,
        ]]]).messages.first)
    }

    /// The rows of a recorded page as entries of the chat list: what the host
    /// program wrote in the person's place is no message of the person's.
    private func entries(_ set: String) throws -> [Sample] {
        let file = TestFolders.fixtures
            .appendingPathComponent("\(set)/01-page-host-notes.json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let page = raw["result"] as? [String: Any] ?? raw
        return try #require(page["messages"] as? [[String: Any]]).enumerated().map { index, row in
            let text = row["text"] as? String ?? ""
            var entry = text.isEmpty ? Sample.arrival("", message: index + 1, row) : .person(text, message: index + 1)
            entry.content = row
            return entry
        }
    }

    /// What a level without arrivals draws of `entry`.
    private func drawn(_ entry: Sample) async -> [AlfonChatEntry] {
        await Sample.drawing([entry], values: ChatTranscriptFixture.values(arrivals: false)).rows
            .filter { $0 != ChatFoldApplier.nowLine("") }
    }

    @Test func retainsOnlyHostCodesAndIgnoresMissingOrUnknownCodes() throws {
        let row = try message(codes: ["interrupted", nil, "future-code", "interrupted"])
        #expect(row.hostCodes == ["interrupted", "future-code", "interrupted"])
        #expect(row.hostNotes == ["You stopped the previous reply.", "You stopped the previous reply."])
        #expect(row.text == "Please continue.")
        #expect(!row.hasOnlyHostParts)
        #expect(try message(codes: [nil]).hostNotes.isEmpty)
        #expect(try message(codes: ["future-code"]).hostNotes.isEmpty)
        var assistant = row
        assistant.role = "assistant"
        #expect(assistant.hostNotes.isEmpty)
    }

    @Test func nonHostSystemReminderIsNotAHostNote() async throws {
        let text = "Please continue.\n<system-reminder>Keep this context.</system-reminder>"
        var entry = Sample.person(text, message: 1)
        entry.content["parts"] = [["type": "injected", "hostCode": "interrupted", "text": text]]
        let row = try #require(Sample.read([entry]).first?.message)
        #expect(row.text == text)
        #expect(row.hostCodes.isEmpty)
        #expect(!row.hasOnlyHostParts)
        #expect(await drawn(entry).map(\.replyTurn?.text) == [text])
    }

    @Test @MainActor func hostNoteUsesQuietMarkerStyleAndNeverDrawsHostWords() throws {
        let message = try message(codes: ["interrupted", nil, "future-code"])
        let entry = AlfonChatEntry.turn(message)
        let height = TranscriptRowView.height(entry: entry, width: 393)
        let row = draw(entry, height: height)
        let note = try #require(descendants(row).compactMap { $0 as? TranscriptHostNoteView }.first)
        let quietMarker = TranscriptUnreadablePartsView(count: 1)
        #expect(note.text == "You stopped the previous reply.")
        #expect(note.font == quietMarker.font)
        #expect(note.textColor == quietMarker.textColor)
        #expect(note.numberOfLines == 1)
        #expect(note.isAccessibilityElement)
        #expect(note.accessibilityLabel == note.text)
        #expect(descendants(row).compactMap { $0 as? TranscriptHostNoteView }.count == 1)
        #expect(!drawnAndAccessibleText(row).contains(rawHostText))
        #expect(!drawnAndAccessibleText(row).contains("future-code"))
        #expect(abs(fittingHeight(row) - height) <= 0.5)
        let plain = try self.message(codes: [])
        #expect(height == TranscriptRowView.height(entry: .turn(plain), width: 393)
            + TranscriptRowView.stackSpacing + TranscriptUnreadableRowView.contentHeight)
        let bubble = try #require(descendants(row).first { $0 is UserMessageBubbleView })
        let bubbleBottom = bubble.convert(bubble.bounds, to: row).maxY
        #expect(abs(note.convert(note.bounds, to: row).minY - bubbleBottom - TranscriptRowView.stackSpacing) <= 0.5)
    }

    /// What the host program did stands in the chat at every level, in a
    /// sentence of the app's. The words the host wrote for the model don't.
    @Test @MainActor func whatTheHostDidIsSaidAtEveryLevel() async throws {
        let entries = try entries("phone-reader-host-notes-v1")
        try #require(entries.count == 4)
        for (entry, sentence) in zip(entries, [
            "You stopped the previous reply.", "You stopped the reply during a tool call.", nil]) {
            try expect(await drawn(entry), toSay: sentence, not: rawHostText)
        }
        #expect(await drawn(entries[3]).map(\.replyTurn?.text) == ["Person's words."])
        try expect(await drawn(.arrival("", message: 1, ["parts": [["type": "injected", "host": true, "text": rawHostText]]])),
                   toSay: nil, not: rawHostText)

        // As Chat Views recorded it, the host's words are the message's text.
        let file = TestFolders.fixtures
            .appendingPathComponent("chat-list-draft-11/every-kind.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let recorded = try #require((recording["entries"] as? [[String: Any]])?.first { $0["id"] as? String == "m5" })
        try expect(await drawn(Sample(recorded)), toSay: "You stopped the previous reply.", not: rawHostText)
    }

    @Test @MainActor func whatTheHostAskedTheFonsoToGoOnWithIsSaid() async throws {
        let entries = try entries("phone-reader-host-notes-v3")
        let expected: [(String, String)] = [
            ("The reply was cut off, so the Fonso was asked to go on.",
             "The previous response was interrupted. Continue from where you left off without repeating completed content."),
            ("The Fonso's host restarted, so the Fonso was asked to go on.",
             "The server restarted while you were working. Continue from where you left off without repeating completed work."),
            ("The reply reached its length limit, so the Fonso was asked to go on.",
             "Your last response hit the output token limit (stop reason: length). Do not apologize, recap, or repeat yourself. Break the remaining work into smaller pieces."),
        ]
        try #require(entries.count == expected.count)
        for (entry, (sentence, hostText)) in zip(entries, expected) {
            try expect(await drawn(entry), toSay: sentence, not: hostText)
        }
    }

    /// A Fonso that answers only with its own tool can end a turn without having answered. The reminder is an instruction to the model.
    @Test @MainActor func theReminderToAnswerIsSaid() async throws {
        let text = "The user wrote to you in this turn and hasn't got an answer: only `say` reaches them."
        let part: [String: Any] = ["type": "injected", "host": true, "hostCode": "answer_check", "text": text, "partKey": "0"]
        try expect(await drawn(.arrival("", message: 1, ["parts": [part]])),
                   toSay: "The Fonso hadn't answered you yet, so it was reminded.", not: text)
    }

    /// The rows draw nothing but the note `sentence`, or nothing at all.
    @MainActor private func expect(_ rows: [AlfonChatEntry], toSay sentence: String?, not hostText: String) throws {
        guard let sentence else {
            #expect(rows.allSatisfy { TranscriptRowView.height(entry: $0, width: 393) == 0 })
            return
        }
        try #require(rows.count == 1, "one row says: \(sentence)")
        let height = TranscriptRowView.height(entry: rows[0], width: 393)
        #expect(height == TranscriptRowView.verticalPadding * 2 + TranscriptUnreadableRowView.contentHeight)
        let row = draw(rows[0], height: max(1, height))
        #expect(descendants(row).compactMap { $0 as? TranscriptHostNoteView }.map(\.text) == [sentence])
        #expect(!descendants(row).contains { $0 is UserMessageBubbleView })
        #expect(!drawnAndAccessibleText(row).contains("Sent a file"))
        #expect(!drawnAndAccessibleText(row).contains(hostText))
        #expect(abs(fittingHeight(row) - height) <= 0.5)
    }

    @Test @MainActor func captionlessFileSendStillDrawsItsPill() throws {
        let message = try message(codes: [], text: "")
        let entry = AlfonChatEntry.turn(message)
        let height = TranscriptRowView.height(entry: entry, width: 393)
        let row = draw(entry, height: height)
        #expect(drawnAndAccessibleText(row).contains("Sent a file"))
        #expect(abs(fittingHeight(row) - height) <= 0.5)
    }

    @Test @MainActor func rendersHostNoteInLightAndDark() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/claude-code-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entry = AlfonChatEntry.turn(try message(codes: ["interrupted"]))
        let styles: [(String, UIUserInterfaceStyle)] = [("light", .light), ("dark", .dark)]
        for (name, style) in styles {
            let height = TranscriptRowView.height(entry: entry, width: 393)
            let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: height + 48))
            canvas.overrideUserInterfaceStyle = style
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let row = draw(entry, height: height)
            row.frame.origin.y = 24
            canvas.addSubview(row)
            canvas.layoutIfNeeded()
            row.layoutIfNeeded()
            let png = UIGraphicsImageRenderer(bounds: canvas.bounds).pngData { _ in
                canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
            try png.write(to: directory.appendingPathComponent("host-note-\(name).png"))
            #expect(UIImage(data: png) != nil)
        }
    }

    @MainActor private func draw(_ entry: AlfonChatEntry, height: CGFloat) -> TranscriptRowView {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        row.render(entry: entry, onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    @MainActor private func fittingHeight(_ row: UIView) -> CGFloat {
        row.systemLayoutSizeFitting(CGSize(width: 393, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }

    @MainActor private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @MainActor private func drawnAndAccessibleText(_ row: UIView) -> String {
        descendants(row).flatMap { view in
            [(view as? UILabel)?.text, (view as? UITextView)?.text, view.accessibilityLabel].compactMap { $0 }
        }.joined(separator: "\n")
    }
}
