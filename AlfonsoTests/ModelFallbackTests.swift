import Foundation
import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized)
@MainActor
struct ModelFallbackTests {
    private typealias Sample = ChatListSample

    private static let set = "phone-reader-host-notes-v2"
    private static let requested = "claude-fable-5-2"
    private static let answered = "claude-opus-4-8"

    @Test func aServerSubstitutionNamesBothModelsWithoutImplyingARefusal() throws {
        for (file, prefix) in [("01-opencode2-page", "anthropic/"), ("02-pi-page", "")] {
            let page = AgentTranscriptDecoder.decode(["messages": try Self.rows("phone-reader-server-fallback-v1/\(file)")])
            try #require(page.messages.count == 1)
            let turn = page.messages[0]
            #expect(turn.text == "Synthetic reply.")
            #expect(turn.messageID == "msg_boundary" && turn.reasoning.count == 1)
            let asked = prefix + Self.requested, answered = prefix + Self.answered
            #expect(turn.modelFallback == TranscriptModelFallback(requested: asked, answered: answered))
            let labels = Self.descendants(Self.draw(.turn(turn))).compactMap { $0 as? TranscriptModelFallbackView }
            try #require(labels.count == 1)
            let sentence = "Answered by \(answered) instead of \(asked)."
            #expect(labels[0].text == sentence && labels[0].accessibilityLabel == sentence)
        }
    }

    @Test func taggedPageDrawsFallbackRepliesAndDropsEmptyAssistant() async throws {
        let page = try Self.page()
        #expect(page.messages.map(\.ordinal) == [1, 2, 3, 4, 5, 6, 7])
        let fallback = try #require(page.messages[4].modelFallback)
        #expect(fallback.requested == Self.requested)
        #expect(fallback.answered == Self.answered)
        #expect(page.messages[4].reasoning.isEmpty)
        #expect(!page.messages[4].text.isEmpty)
        #expect(page.messages[5].text.isEmpty && page.messages[5].reasoning.isEmpty)
        #expect(page.messages[5].modelFallback == nil)
        #expect(page.messages[6].modelFallback == TranscriptModelFallback(requested: "provider/requested", answered: "provider/answered"))

        let entries = try Self.rows().enumerated().map { index, row -> Sample in
            if row["role"] as? String == "assistant" { return .step(row, message: index + 1) }
            var entry = index == 3 ? Sample.person("", message: 4) : .arrival("", message: index + 1)
            entry.content = row
            return entry
        }
        // A step without words that has nothing to say of itself has no row.
        let drawn = await Sample.drawing(entries, values: ChatTranscriptFixture.messagesOnly).rows
        let turns = drawn.filter { TranscriptRowView.height(entry: $0, width: 402) > 0 }.compactMap(\.replyTurn)
        #expect(turns.map(\.ordinal) == [1, 2, 4, 5, 7])
        for message in turns {
            let row = Self.draw(.turn(message))
            let views = Self.descendants(row)
            #expect(!views.contains { $0 is ReasoningBodyView })
            #expect(!Self.text(row).contains("Sent a file"))
            if message.ordinal <= 2 {
                #expect(!views.contains { $0 is UserMessageBubbleView })
                #expect(views.contains { $0 is TranscriptHostNoteView })
            }
            if message.ordinal == 5 || message.ordinal == 7 {
                let note = try #require(views.compactMap { $0 as? TranscriptModelFallbackView }.first)
                let expected = message.ordinal == 5
                    ? "Answered by claude-opus-4-8 instead of claude-fable-5-2."
                    : "Answered by provider/answered instead of provider/requested."
                #expect(note.text == expected)
                #expect(note.accessibilityLabel == expected)
                #expect(views.contains { $0 is AgentTurnBodyView })
                #expect(!views.contains { $0 is UserMessageBubbleView })
            }
        }
    }

    @Test func malformedOrNonAssistantFallbackIsDroppedWithoutLosingMessage() throws {
        let invalid: [Any] = [NSNull(), "wrong", 42, [], [:], ["requested": "a"],
            ["answered": "b"], ["requested": "a", "answered": "a"],
            ["requested": 2, "answered": "b"], ["requested": "a", "answered": false]]
        for value in invalid {
            let message = try Self.decode(role: "assistant", fallback: value)
            #expect(message.text == "Readable reply.")
            #expect(message.modelFallback == nil)
        }
        for role in ["user", "system", "tool", "future"] {
            #expect(try Self.decode(role: role, fallback: ["requested": "a", "answered": "b"]).modelFallback == nil)
        }
        #expect(try Self.decode(role: "assistant", fallback: ["requested": "a", "answered": "b", "future": true]).modelFallback
            == TranscriptModelFallback(requested: "a", answered: "b"))
    }

    /// A step that ends without words of its own says in a row of its own that
    /// another model answered.
    @Test(arguments: ["call", "say"])
    func aStepWithoutWordsStillNamesTheModelThatAnswered(kind: String) async throws {
        let step = ["step": ["completedAtMs": 2,
            "modelFallback": ["requested": Self.requested, "answered": Self.answered]] as [String: Any]]
        let entry = kind == "call"
            ? Sample.call("read", message: 1, input: ["path": "a.swift"], step) : .say("Done.", message: 1, step)
        let notes = await Sample.drawing([entry]).rows.flatMap { row in
            Self.descendants(Self.draw(row)).compactMap { ($0 as? TranscriptModelFallbackView)?.text }
        }
        #expect(notes == ["Answered by claude-opus-4-8 instead of claude-fable-5-2."])
    }

    @Test func lateLongNamesChangeOnlyTextAndKeepMeasuredHeight() async throws {
        let client = ModelNamesFakeClient(computerID: "fallback-\(UUID())")
        let names = ModelNamesStore.shared(client: client)
        let message = try Self.page().messages[4]
        let entry = AlfonChatEntry.turn(message)
        let row = Self.draw(entry, scope: ChatLinkScope(client: client))
        let note = try #require(Self.descendants(row).compactMap { $0 as? TranscriptModelFallbackView }.first)
        let height = TranscriptRowView.height(entry: entry, width: 393)
        let rawHeight = Self.fittingHeight(row)
        #expect(abs(rawHeight - height) <= 0.5)
        #expect(note.text == "Answered by claude-opus-4-8 instead of claude-fable-5-2.")
        let quiet = TranscriptRunOutcomeView(outcome: TranscriptLastRun(state: "cancelled"))
        #expect(note.font == quiet.font && note.textColor == quiet.textColor)
        #expect(note.numberOfLines == 2 && note.lineBreakMode == .byTruncatingTail)
        #expect(note.isAccessibilityElement)
        let longRequested = String(repeating: "Requested catalog name ", count: 12)
        let longAnswered = String(repeating: "Answered catalog name ", count: 12)
        client.answer(.reply(try Self.catalog(requested: longRequested, answered: longAnswered)))
        await names.load([Self.requested, Self.answered])
        for _ in 0..<50 { await Task.yield() }
        let sentence = "Answered by \(longAnswered) instead of \(longRequested)."
        #expect(note.text == sentence)
        #expect(note.accessibilityLabel == sentence)
        row.layoutIfNeeded()
        #expect(TranscriptRowView.height(entry: entry, width: 393) == height)
        #expect(Self.fittingHeight(row) == rawHeight)
        #expect(abs(note.bounds.height - ceil(note.font.lineHeight)) <= 0.5)
        #expect(client.calls.count == 1)
        #expect(Set(try #require(client.calls.first).ids) == Set([Self.requested, Self.answered]))
    }

    @Test func rendersRowFiveWithNamesAndRawIDsInLightAndDark() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/fallback-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entry = AlfonChatEntry.turn(try Self.page().messages[4])
        for named in [false, true] {
            let client = ModelNamesFakeClient(computerID: "fallback-render-\(UUID())")
            let names = ModelNamesStore.shared(client: client)
            if named {
                client.answer(.reply(try Self.catalog(requested: "Claude Fable 5.2", answered: "Claude Opus 4.8")))
                await names.load([Self.requested, Self.answered])
            }
            for style in [UIUserInterfaceStyle.light, .dark] {
                let row = Self.draw(entry, scope: named ? ChatLinkScope(client: client) : nil)
                let image = ComponentSnapshots.render(row, style: style, margin: 18, scale: 3)
                let suffix = (named ? "names" : "raw") + (style == .light ? "-light" : "-dark")
                try #require(image.pngData()).write(to: directory.appendingPathComponent("row-5-\(suffix).png"))
                #expect(image.size.width == 429)
            }
        }
    }

    private static func rows(_ file: String = "\(set)/01-page-host-notes") throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(file).json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require((raw["result"] as? [String: Any])?["messages"] as? [[String: Any]])
    }

    private static func page() throws -> AgentTranscriptPage { AgentTranscriptDecoder.decode(["messages": try rows()]) }

    private static func decode(role: String, fallback: Any) throws -> AgentTranscriptMessage {
        try #require(AgentTranscriptDecoder.decode(["messages": [[
            "ordinal": 1, "role": role, "text": "Readable reply.", "modelFallback": fallback,
        ]]]).messages.first)
    }

    private static func catalog(requested: String, answered: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["models": [
            Self.requested: ["name": requested], Self.answered: ["name": answered],
        ]])
    }

    private static func draw(_ entry: AlfonChatEntry, scope: ChatLinkScope? = nil) -> TranscriptRowView {
        let height = TranscriptRowView.height(entry: entry, width: 393)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        row.render(entry: entry, linkScope: scope) { _ in }
        row.layoutIfNeeded()
        return row
    }

    private static func fittingHeight(_ row: UIView) -> CGFloat {
        row.systemLayoutSizeFitting(CGSize(width: 393, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }

    private static func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private static func text(_ row: UIView) -> String {
        descendants(row).compactMap { ($0 as? UILabel)?.text }.joined(separator: "\n")
    }
}
