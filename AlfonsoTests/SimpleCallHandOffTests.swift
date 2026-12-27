import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct SimpleCallHandOffTests {
    private let width: CGFloat = 402
    private let recordedLine = "You said on the call: «Is the release ready to tag?»"
    private let fallbackLine = "From your call"

    /// What the person said on a call reaches the Fonso as a message of the
    /// call's. The chat says so in one quiet line at every level, and never
    /// shows the words that the call wrote for the Fonso.
    @Test(arguments: ["conversation", "everything"])
    func handOffsDrawOnlyTheCallNotes(level: String) async throws {
        let entries = await rows([handOff(3, said: "Is the release ready to tag?"), Self.answer, handOff(7)],
                                 values: ChatTranscriptFixture.level(level))
        try #require(entries.count == 3)
        checkNote(entries[0], text: recordedLine)
        #expect(drawnText(draw(entries[1])).contains("Yes, the release is ready to tag."))
        checkNote(entries[2], text: fallbackLine)
    }

    @Test func aRecordedHandOffSaysWhatWasSaid() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-draft-11/every-kind.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let entry = try #require((recording["entries"] as? [[String: Any]])?.first { $0["kind"] as? String == "handOff" })
        checkNote(try #require(await rows([ChatListSample(entry)]).first), text: recordedLine)
    }

    @Test(arguments: ["nv1:another_voice_front:hand_off:1", "nv1:colliculus:hand_off:2", "nv1:colliculus:other:1"])
    func acceptsTheViewNameAndVersionRatherThanTheWriter(_ view: String) async throws {
        let entry = try #require(await rows([handOff(3, said: "First.\r\nSecond.\u{2028}Third.", view: view)]).first)
        let expected = view.contains(":another_voice_front:") ? "You said on the call: «First. Second. Third.»" : fallbackLine
        checkNote(entry, text: expected)
    }

    /// Where a call ended, one card stands for the message that brings its
    /// words to the Fonso. An older Chat Views calls that entry a hand-off.
    @Test(arguments: ["voiceCall", "handOff"], ["conversation", "everything"])
    func anEndedCallHasACardThatOpensItsWords(kind: String, level: String) async throws {
        let entry = try #require(await rows([try endedCall("display_write_gemini_no_camera", kind: kind)],
                                            values: ChatTranscriptFixture.level(level)).first)
        var opened: VoiceCallRecord?
        let row = draw(entry) { opened = $0.endedCall }
        let card = try #require(descendants(row).compactMap { $0 as? VoiceCallCard }.first)
        #expect(!descendants(row).contains { $0 is TranscriptHostNoteView })
        #expect(row.frame.height == TranscriptRowView.height(entry: entry, width: width))
        #expect(card.isEnabled && card.accessibilityTraits.contains(.button))
        card.sendActions(for: .touchUpInside)
        let call = try #require(opened)
        #expect(call.wasKept && call.camera == false && call.omittedLines == 0)
        #expect(drawnText(row).contains("Call \u{b7} \(call.length)"))
        #expect(drawnText(row).contains("Read the whole conversation"))
    }

    /// Chat Views' own answers for a chat with two calls, one of which passed a message on.
    @Test(arguments: [("simple", "conversation"), ("full", "everything")])
    func theRecordedCallsStandInTheChat(file: String, level: String) async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-voice-call-v2/\(file).json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let answer = recording["result"] as? [String: Any] ?? recording
        let entries = try #require(answer["entries"] as? [[String: Any]])
        let drawn = await rows(entries.map { ChatListSample($0) }, values: ChatTranscriptFixture.level(level))
        let calls = drawn.compactMap { row -> AgentTranscriptMessage? in
            guard case .turn(let message) = row, message.endedCall != nil else { return nil }
            return message
        }
        #expect(calls.count == 2)
        #expect(calls.first?.wakeResolution?.passedOn == ["m2"] && calls.last?.wakeResolution?.passedOn?.isEmpty != false)
        #expect(calls.allSatisfy { $0.endedCall?.wasKept == true })
        // The person's own words, never the sentence that was made of them for the Fonso.
        let passedOn = drawn.compactMap { if case .turn(let message) = $0 { message.callHandOffNote } else { nil } }
        #expect(passedOn.count == 1 && passedOn.first?.contains("Then please publish it.") == true, "\(passedOn)")
        #expect(passedOn.allSatisfy { !$0.contains("Answer with say") })
    }

    @Test func aLongCallSaysHowMuchOfItsBeginningIsMissing() async throws {
        let entry = try #require(await rows([try endedCall("display_write_long_call")]).first)
        guard case .turn(let message) = entry else { Issue.record("no message"); return }
        let call = try #require(message.endedCall)
        #expect(call.camera == nil)
        #expect(call.omittedLines > 0 && call.lines.count + call.omittedLines == 400)
        #expect(call.lines.contains(where: \.isPersons) && call.lines.contains { !$0.isPersons })
    }

    @Test func thePageShowsTheTalkAndTheWayToWhatWasPassedOn() async throws {
        let entry = try #require(await rows([try endedCall("display_write_gpt_live_camera")]).first)
        guard case .turn(let message) = entry else { Issue.record("no message"); return }
        let call = try #require(message.endedCall)
        let page = VoiceCallPage(route: VoiceCallRoute(call: call, agentName: "Juniper", agentID: nil,
            passedOn: [.init(name: "m2", words: "Please publish it."), .init(name: "m9", words: nil)], chat: nil), now: call.startedAt)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        defer { window.isHidden = true }
        window.rootViewController = page
        window.isHidden = false
        window.layoutIfNeeded()
        let words = drawnText(page.view)
        #expect(words.contains("Call with Juniper"))
        #expect(words.contains("Today, ") && words.contains(" \u{b7} 45 s \u{b7} Camera on"))
        #expect(!words.contains("The start of this call"))
        for line in call.lines { #expect(words.contains(line.text)) }
        #expect(words.contains("Passed on to Juniper"))
        let ways = descendants(page.view).compactMap { $0 as? UIButton }.compactMap(\.accessibilityLabel)
        #expect(ways.filter { $0 != "Back" }.suffix(2) == ["Please publish it.", "From your call"], "\(ways)")

        let bubbles = descendants(page.view).filter { $0.accessibilityContainerType == .semanticGroup && $0.accessibilityLabel != nil }
        let own = try #require(bubbles.first { $0.accessibilityLabel == "You" })
        let other = try #require(bubbles.first { $0.accessibilityLabel == "Juniper" })
        #expect(own.convert(own.bounds, to: page.view).maxX == width - 18)
        #expect(other.convert(other.bounds, to: page.view).minX == 18)
    }

    @Test func aDayIsNamedWhileItIsNear() {
        let start = Date(timeIntervalSince1970: 1_797_940_800)
        let call = VoiceCallRecord(startedAtMs: 1_797_940_800_000, duration: 2_880, camera: nil, lines: [], omittedLines: 3)
        func day(_ days: Int) -> String {
            VoiceCallPage.facts(of: call, now: Calendar.current.date(byAdding: .day, value: days, to: start)!)
        }
        #expect(day(0).hasPrefix("Today, ") && day(0).hasSuffix(" \u{b7} 48 min"))
        #expect(day(1).hasPrefix("Yesterday, "))
        #expect(day(2).contains(start.formatted(.dateTime.day().month(.abbreviated).year())))
    }

    /// The service restarted in the middle of the call and lost its words.
    @Test func aCallWhoseWordsWereLostSaysSoAndOpensNothing() async throws {
        let entry = try #require(await rows([try endedCall("display_write_gpt_live_camera") { $0["lines"] = [] as [Any] }]).first)
        let row = draw(entry) { _ in Issue.record("nothing to open") }
        let card = try #require(descendants(row).compactMap { $0 as? VoiceCallCard }.first)
        #expect(!card.isEnabled && !card.accessibilityTraits.contains(.button))
        #expect(drawnText(row).contains("What was said on this call wasn\u{2019}t kept."))
        #expect(drawnText(row).contains("Call \u{b7} 45 s"))
    }

    /// A card promises words. A record that this app can't read keeps the note.
    @Test func aRecordThatCannotBeReadKeepsTheNote() async throws {
        for change in [{ $0["started_at_ms"] = nil }, { $0["lines"] = "many" }] as [(inout [String: Any]) -> Void] {
            let entry = try #require(await rows([try endedCall("display_write_gpt_live_camera", change)]).first)
            checkNote(entry, text: fallbackLine)
        }
        let later = try #require(await rows([try endedCall("display_write_gpt_live_camera", view: "nv1:colliculus:call:2")]).first)
        checkNote(later, text: fallbackLine)
    }

    @Test func longWordsEndWithTheSameEllipsisOnScreenAndInVoiceOver() async throws {
        let words = String(repeating: "The notes for this release are ready to publish. ", count: 30)
        let entry = try #require(await rows([handOff(3, said: words)]).first)
        let row = draw(entry)
        let note = try #require(descendants(row).compactMap { $0 as? TranscriptHostNoteView }.first)
        let text = try #require(note.text)
        #expect(text.hasSuffix("…"))
        #expect("You said on the call: «\(words)»".hasPrefix(text.dropLast()))
        #expect(note.numberOfLines == 6)
        #expect(note.bounds.height > note.font.lineHeight * 5 && note.bounds.height <= ceil(note.font.lineHeight) * 6)
        let fullLabel = UILabel()
        fullLabel.font = note.font
        fullLabel.numberOfLines = 0
        fullLabel.lineBreakMode = .byWordWrapping
        fullLabel.text = text
        #expect(fullLabel.sizeThatFits(CGSize(width: note.bounds.width, height: .greatestFiniteMagnitude)).height <= note.bounds.height)
        checkNote(entry, text: text)
    }

    @Test func rendersSimpleCallAt402PointsInLightAndDark() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entries = await rows([handOff(3, said: "Is the release ready to tag?"), Self.answer, handOff(7)])
        try #require(entries.count == 3)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let rows = entries.map { draw($0) }
            var y: CGFloat = 16
            for row in rows {
                row.frame.origin.y = y
                y = row.frame.maxY
            }
            let canvas = UIView(frame: CGRect(x: 0, y: 0, width: width, height: y + 16))
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            for row in rows { canvas.addSubview(row) }
            let image = ComponentSnapshots.render(canvas, style: style, margin: 0, scale: 3)
            #expect(image.size.width == width)
            let theme = style == .light ? "light" : "dark"
            try #require(image.pngData()).write(to: folder.appendingPathComponent("simple-call-hand-off-\(theme).png"))
        }
    }

    private static let answer = ChatListSample.say("Yes, the release is ready to tag.", message: 5)

    /// A message that a voice call handed over to the chat. `said` is what the
    /// person said, as the call recorded it; nil when there is no record.
    private func handOff(_ message: Int, said: String? = nil, view: String = "nv1:colliculus:hand_off:1") -> ChatListSample {
        let words = "The person said on the call:\n\(said ?? "Go on.")\nAnswer with say, replying to this message."
        var content: [String: Any] = ["text": words, "parts": [["type": "text", "text": words, "partKey": "0"]],
                                      "handOff": true, "sentBy": ["module": "colliculus"]]
        if let said {
            let writer = view.split(separator: ":").dropFirst().first.map(String.init) ?? ""
            content["noticeRecord"] = ["sender": writer, "view": view, "data": ["said": said]] as [String: Any]
        }
        return ChatListSample(["id": "m\(message)", "kind": "handOff",
            "place": ChatListSample.place(message), "message": "m\(message)",
                               "ordinal": message, "atMs": 1_797_940_800_000, "simple": true, "content": content])
    }

    /// The record that Voice and Media wrote at the end of a call, in the entry that Chat Views makes of it.
    private func endedCall(_ sample: String, kind: String = "voiceCall", view: String? = nil,
                           _ change: (inout [String: Any]) -> Void = { _ in }) throws -> ChatListSample {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/call-card-v1/\(sample).json")
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let body = try #require((written["arguments"] as? [String: Any])?["body"] as? [String: Any])
        var data = try #require(body["data"] as? [String: Any])
        change(&data)
        let ownView = try #require(body["view"] as? String)
        let name = view ?? "nv1:colliculus:\(ownView)"
        return ChatListSample(["id": "m3", "kind": kind, "place": ChatListSample.place(3), "message": "m3",
                               "ordinal": 3, "atMs": 1_797_940_800_000, "simple": true,
                               "content": ["text": "What was said on the call", "handOff": true,
                                           "noticeRecord": ["sender": "colliculus", "view": name, "data": data] as [String: Any]]])
    }

    private func rows(_ entries: [ChatListSample],
        values: ChatLevelsTable.Values = ChatTranscriptFixture.everything) async -> [AlfonChatEntry] {
        await ChatListSample.drawing(entries, values: values).rows.filter { $0 != ChatFoldApplier.nowLine("") }
    }

    private func checkNote(_ entry: AlfonChatEntry, text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let row = draw(entry)
        let views = descendants(row)
        let notes = views.compactMap { $0 as? TranscriptHostNoteView }
        #expect(notes.map(\.text) == [text], sourceLocation: sourceLocation)
        #expect(notes.map(\.accessibilityLabel) == [text], sourceLocation: sourceLocation)
        #expect(notes.allSatisfy { $0.isAccessibilityElement }, sourceLocation: sourceLocation)
        #expect(!views.contains { $0 is MarkedMessageRowView || $0 is UserMessageBubbleView }, sourceLocation: sourceLocation)
        #expect(!drawnText(row).contains("Answer with say"), sourceLocation: sourceLocation)
        let fitting = row.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(fitting - row.bounds.height) <= 0.5, sourceLocation: sourceLocation)
    }

    private func draw(_ entry: AlfonChatEntry, onCall: ((AgentTranscriptMessage) -> Void)? = nil) -> TranscriptRowView {
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: entry, onSelectVoiceCall: onCall, onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func drawnText(_ view: UIView) -> String {
        descendants(view).flatMap { [(($0 as? UILabel)?.text), ($0 as? UITextView)?.text, $0.accessibilityLabel].compactMap { $0 } }
            .joined(separator: "\n")
    }
}
