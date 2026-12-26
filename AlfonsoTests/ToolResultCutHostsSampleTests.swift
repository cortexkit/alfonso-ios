import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Tool results that chat runners cut at intake, as Chat Views serves them on
/// OpenCode 2, Pi, Claude Code and Antigravity. Copied byte for byte from the
/// phone-reader-tool-result-cut-hosts-v2 tag in the occipital repository
/// (commit e93bbee93687c8f948c0ef7e57a91c7206a275bd); the README lists the
/// cases.
///
/// Each case is a newest page, whose row carries no result, and the exact
/// read of the message holding the call, which carries the result the model
/// was given: the kept text followed by the runner's cut note. The phone shows
/// that text exactly as it comes and never reads counts from the note.
private enum ToolResultCutHostsSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-result-cut-hosts-v2")
    static let session = "alfonso:head"
    /// How every runner's cut note begins. Only its position is checked: the
    /// counts after it belong to the runner, not to the phone.
    static let note = "[The runner cut this result: "
    static let fallbackMessage = "The tool's error message was too long to show."

    enum Ending {
        /// The result was cut by size or by line count; the call succeeded.
        case bytes, lines
        /// A failed result that was cut; the call stays failed.
        case error
        /// Claude Code passes a provider refusal to the model as JSON, so the
        /// note sits inside a JSON string.
        case refusal
        /// The refusal's detail alone was past Claude Code's limit, so the
        /// message was replaced with a fixed sentence before the note.
        case fallback
    }

    struct Case {
        let page: String
        let exact: String
        let harness: String
        let ending: Ending

        var failed: Bool { ending != .bytes && ending != .lines }
        /// Every runner starts the note on its own line, except where the
        /// result is a JSON object and the line break is escaped inside it.
        var noteOnOwnLine: Bool { ending != .refusal && ending != .fallback }
    }

    static let cases: [Case] = [
        Case(page: "01-opencode2-bytes-first-page", exact: "02-opencode2-bytes-first-exact", harness: "opencode2", ending: .bytes),
        Case(page: "03-opencode2-lines-first-page", exact: "04-opencode2-lines-first-exact", harness: "opencode2", ending: .lines),
        Case(page: "05-opencode2-error-first-page", exact: "06-opencode2-error-first-exact", harness: "opencode2", ending: .error),
        Case(page: "07-pi-idle-bytes-first-page", exact: "08-pi-idle-bytes-first-exact", harness: "pi", ending: .bytes),
        Case(page: "09-pi-idle-lines-first-page", exact: "10-pi-idle-lines-first-exact", harness: "pi", ending: .lines),
        Case(page: "11-pi-idle-error-first-page", exact: "12-pi-idle-error-first-exact", harness: "pi", ending: .error),
        Case(page: "13-pi-busy-bytes-first-page", exact: "14-pi-busy-bytes-first-exact", harness: "pi", ending: .bytes),
        Case(page: "15-pi-busy-lines-first-page", exact: "16-pi-busy-lines-first-exact", harness: "pi", ending: .lines),
        Case(page: "17-pi-busy-error-first-page", exact: "18-pi-busy-error-first-exact", harness: "pi", ending: .error),
        Case(page: "19-claude-code-failed-11025-first-page", exact: "20-claude-code-failed-11025-first-exact",
             harness: "claude-code", ending: .error),
        Case(page: "21-claude-code-failed-20000-first-page", exact: "22-claude-code-failed-20000-first-exact",
             harness: "claude-code", ending: .error),
        Case(page: "23-claude-code-refusal-first-page", exact: "24-claude-code-refusal-first-exact",
             harness: "claude-code", ending: .refusal),
        Case(page: "25-claude-code-fallback-first-page", exact: "26-claude-code-fallback-first-exact",
             harness: "claude-code", ending: .fallback),
        Case(page: "27-antigravity-bytes-first-page", exact: "28-antigravity-bytes-first-exact", harness: "antigravity", ending: .bytes),
        Case(page: "29-antigravity-error-first-page", exact: "30-antigravity-error-first-exact", harness: "antigravity", ending: .error),
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func body(_ sample: String) throws -> String {
        String(decoding: try data(sample + ".json"), as: UTF8.self)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The `content` of the one tool part in an exact read, read straight
    /// from the recorded JSON rather than through the app's decoder, so the
    /// comparison can't share a mistake with the code it checks.
    static func recordedContent(_ exact: String) throws -> String {
        let object = try #require(JSONSerialization.jsonObject(with: data(exact + ".json")) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        let messages = try #require(result["messages"] as? [[String: Any]])
        let parts = messages.flatMap { $0["parts"] as? [[String: Any]] ?? [] }.filter { $0["type"] as? String == "tool" }
        try #require(parts.count == 1, "\(exact) must hold one tool part")
        return try #require(parts[0]["content"] as? String, "\(exact) must carry the call's content")
    }

    /// The recorded request's message ordinal for an exact read.
    static func requestedOrdinal(_ exact: String) throws -> Int64? {
        let object = try #require(JSONSerialization.jsonObject(with: data(exact + ".request.json")) as? [String: Any])
        let params = try #require(object["params"] as? [String: Any])
        return (params["messageOrdinal"] as? NSNumber)?.int64Value
    }

    /// A chat that reads through the fake, as the tool page's exact read does.
    @MainActor static func makeChat(over fake: ToolDisplayFake, harness: String) -> AlfonChatViewController {
        AlfonChatViewController(agentLabel: "Agent", session: session,
            sender: LiveAlfonChatSender(client: fake, session: session), client: fake, harness: harness,
            levelWiring: .fixture())
    }

    /// The recorded messages and the exact read of the call they hold, both
    /// decoded by the production decoder.
    @MainActor static func read(_ sample: Case) async throws -> (page: AgentTranscriptPage, row: AgentToolCall, exact: AgentToolCall) {
        let fake = ToolDisplayFake()
        let reply = try FedManagementClient.decodeReply(body: data(sample.page + ".json"),
                                                        method: FedOperation.sessionTranscriptPage.rawValue)
        let page = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(reply))
        let rows = page.messages.flatMap(\.toolCalls)
        try #require(rows.count == 1, "\(sample.page) must show one call")
        let chat = makeChat(over: fake, harness: sample.harness)
        await fake.enqueueBody(try body(sample.exact), for: .sessionTranscriptPage)
        let exact = try #require(await chat.wholeCall(for: rows[0]),
                                 "\(sample.exact) must answer the page's call")
        let requests = await fake.requests
        let asked = try #require(requests.last?.params["messageOrdinal"] as? Int64)
        let recordedOrdinal = try requestedOrdinal(sample.exact)
        #expect(asked == recordedOrdinal, "\(sample.exact) must read the recorded message")
        return (page, rows[0], exact)
    }
}

@MainActor
@Suite(.serialized)
struct ToolResultCutHostsSampleTests {
    @Test func everyProducerFileMatchesThePinnedManifest() throws {
        let manifest = try ToolResultCutHostsSamples.data("SHA256SUMS")
        #expect(ToolResultCutHostsSamples.digest(manifest) == "fc54396ac3354a5c0a597fc7ce59839fe9f187bac4fc89d9d0d2c131c3d3ad45")
        #expect(ToolResultCutHostsSamples.digest(try ToolResultCutHostsSamples.data("README.md"))
                == "9796bf49e6881455a09fbe72fce0ac45726946cd31390a281d08808d04485ca9")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 60)
        var names: [String] = []
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            let name = String(fields[1])
            names.append(name)
            #expect(ToolResultCutHostsSamples.digest(try ToolResultCutHostsSamples.data(name)) == String(fields[0]), "\(name) changed")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: ToolResultCutHostsSamples.folder.path)
        #expect(Set(files) == Set(names + ["README.md", "SHA256SUMS"]))
        // Every recorded file belongs to a case this suite replays.
        let replayed = ToolResultCutHostsSamples.cases.flatMap { sample in
            [sample.page, sample.exact].flatMap { [$0 + ".json", $0 + ".request.json"] }
        }
        #expect(Set(replayed) == Set(names))
    }

    @Test func eachCutResultReadsExactlyAsRecordedWithItsOutcome() async throws {
        for sample in ToolResultCutHostsSamples.cases {
            let (_, row, exact) = try await ToolResultCutHostsSamples.read(sample)
            let recorded = try ToolResultCutHostsSamples.recordedContent(sample.exact)

            // The page's row carries the result's size but not its text.
            #expect(row.output == nil, "\(sample.page) row must not carry the result")
            #expect(row.outputBytes == Int64(recorded.utf8.count), "\(sample.page) row size")
            #expect(row.isError == sample.failed, "\(sample.page) row outcome")
            let chip = ToolChipView(name: row.name, call: row)
            #expect(chip.accessibilityLabel == chip.name + (sample.failed ? ", failed" : ""), "\(sample.page) chip")

            // The exact read gives the model's text byte for byte: nothing
            // trimmed, normalised or added. Compare bytes, not Strings: Swift
            // treats "\r\n" and "\n" as distinct characters but would accept
            // canonically equivalent Unicode as equal.
            let output = try #require(exact.output, "\(sample.exact) must carry the result")
            #expect(Data(output.utf8) == Data(recorded.utf8), "\(sample.exact) result text")
            #expect(exact.outputBytes == Int64(recorded.utf8.count), "\(sample.exact) size")
            #expect(exact.isError == sample.failed, "\(sample.exact) call outcome")
            #expect(exact.resultIsError == sample.failed, "\(sample.exact) result outcome")
            let outcome = ToolCallPageHeader.outcome(for: exact)
            if sample.failed {
                #expect(outcome == .failed, "\(sample.exact) page header")
            } else {
                #expect(outcome != .failed, "\(sample.exact) page header")
            }
        }
    }

    @Test func theToolPageRawTextKeepsTheNoteWhereTheRunnerPutIt() async throws {
        for sample in ToolResultCutHostsSamples.cases {
            let (_, row, exact) = try await ToolResultCutHostsSamples.read(sample)
            let recorded = try ToolResultCutHostsSamples.recordedContent(sample.exact)
            let raw = ToolCallPageRaw(row: row, exact: exact)
            let shown = try #require(raw.output, "\(sample.exact) raw output")
            let bytes = Data(shown.utf8)
            #expect(bytes == Data(recorded.utf8), "\(sample.exact) raw output text")
            #expect(shown.components(separatedBy: ToolResultCutHostsSamples.note).count == 2,
                    "\(sample.exact) must show the runner's note once")
            let start = try #require(bytes.range(of: Data(ToolResultCutHostsSamples.note.utf8))?.lowerBound,
                                     "\(sample.exact) note")
            try #require(start >= 2)
            if sample.noteOnOwnLine {
                // A line feed comes straight before the note; for the lines
                // cut the kept text ends in "\r\n", whose last byte is that line feed.
                #expect(bytes[start - 1] == UInt8(ascii: "\n"), "\(sample.exact) note must start its own line")
                #expect(bytes.last == UInt8(ascii: "]"), "\(sample.exact) note must end the result")
            } else {
                // The note follows an escaped line break inside the JSON the
                // model was given, and the JSON still reads as a whole.
                #expect(bytes[start - 2] == UInt8(ascii: "\\") && bytes[start - 1] == UInt8(ascii: "n"),
                        "\(sample.exact) note sits inside a JSON string")
                let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                                          "\(sample.exact) result must stay JSON")
                let message = try #require(object["message"] as? String)
                #expect(message.contains("\n" + ToolResultCutHostsSamples.note), "\(sample.exact) message")
            }
            if sample.ending == .fallback {
                #expect(shown.contains(ToolResultCutHostsSamples.fallbackMessage))
                let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let message = try #require(object["message"] as? String)
                #expect(message.hasPrefix(ToolResultCutHostsSamples.fallbackMessage + "\n" + ToolResultCutHostsSamples.note))
            }
        }
    }

    @Test func theChatRowForACutCallDrawsWithoutItsResult() async throws {
        for sample in ToolResultCutHostsSamples.cases {
            let (page, row, exact) = try await ToolResultCutHostsSamples.read(sample)
            let ordinal = try #require(row.messageOrdinal)
            // The chat after the tool page has read the whole call: the
            // message holding it now carries the full result.
            func turns(output: String?) -> [AgentTranscriptMessage] {
                page.messages.map { message in
                    guard message.ordinal == ordinal else { return message }
                    var message = message
                    message.toolCalls = message.toolCalls.map { call in
                        guard call.callID == row.callID else { return call }
                        var whole = exact
                        whole.output = output
                        return whole
                    }
                    return message
                }
            }
            let recorded = try #require(exact.output)
            let variants = [turns(output: recorded), turns(output: nil), turns(output: recorded + recorded)]
            for width: CGFloat in [320, 390] {
                let heights = variants.map { chatTurns -> [CGFloat] in
                    let entries = ChatTranscriptFixture.foldedRows(of: chatTurns)
                    #expect(ChatTranscriptFixture.calls(in: entries).contains { $0.callID == row.callID },
                            "\(sample.exact) call must be drawn")
                    return entries.map { TranscriptRowView.height(entry: $0, width: width) }
                }
                #expect(heights[0] == heights[1], "\(sample.exact) row height must not depend on the result at \(width)")
                #expect(heights[0] == heights[2], "\(sample.exact) row height must not grow with the result at \(width)")
            }

            let entries = ChatTranscriptFixture.foldedRows(of: variants[0])
            let canvas = UIView()
            let width: CGFloat = 390
            var y: CGFloat = 0
            for entry in entries {
                let height = TranscriptRowView.height(entry: entry, width: width)
                let cell = TranscriptRowCell(frame: CGRect(x: 0, y: y, width: width, height: height))
                cell.render(entry: entry) { _ in }
                canvas.addSubview(cell)
                y += height
            }
            let window = try host(canvas, width: width, height: y)
            defer { window.isHidden = true }
            let drawn = texts(in: canvas)
            #expect(!drawn.contains { $0.contains(ToolResultCutHostsSamples.note) },
                    "\(sample.exact) chat must not draw the result's note")
            #expect(!drawn.contains { $0.contains(recorded) }, "\(sample.exact) chat must not draw the result")
        }
    }

    private func texts(in view: UIView) -> [String] {
        var out: [String] = []
        if let label = view as? UILabel, let text = label.text, !text.isEmpty { out.append(text) }
        if let textView = view as? UITextView, let text = textView.text, !text.isEmpty { out.append(text) }
        for sub in view.subviews { out.append(contentsOf: texts(in: sub)) }
        return out
    }

    private func host(_ view: UIView, width: CGFloat, height: CGFloat) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(600, height))
        let controller = UIViewController()
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        return window
    }
}
