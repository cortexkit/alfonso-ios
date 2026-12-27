import CryptoKit
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@Suite("Text reference links")
struct TextReferenceLinksTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/text-references-v4.3")
    static let project = ProjectInformation(
        id: "pj-test", repository: .init(host: "github.com", owner: "cortexkit", name: "occipital"))

    struct Case: Decodable {
        let name: String
        let project: ProjectInformation?
        let text: String
        let references: [TextReferenceLinks.Reference]
    }

    @Test func replayAllRecordedSpans() throws {
        let manifest = try Data(contentsOf: Self.root.appendingPathComponent("SHA256SUMS"))
        #expect(SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
            == "d0720ecc04bea1510af2085501dcf72b9ebfeea10f51392d14590d74509d828e")
        for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            let bytes = try Data(contentsOf: Self.root.appendingPathComponent(String(parts[1])))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == parts[0])
        }
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: Self.root.appendingPathComponent("cases.json")))
        #expect(cases.count == 38)
        for sample in cases {
            let project = try sample.project.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? "null"
            let json = try OccipitalReferenceResolver.references(in: sample.text, project: project)
            let actual = try JSONDecoder().decode(TextReferenceLinks.Response.self, from: Data(json.utf8))
            #expect(actual.rules == 4)
            #expect(actual.references == sample.references, "\(sample.name)")
            // Assemble the oracle backwards with byte-indexed String ranges,
            // independently of the helper's forward byte-buffer construction.
            var expected = sample.text
            for reference in sample.references.filter({ $0.kind != "mention" }).reversed() {
                let start = expected.utf8.index(expected.utf8.startIndex, offsetBy: reference.start)
                let end = expected.utf8.index(expected.utf8.startIndex, offsetBy: reference.end)
                // An id that fills a code span becomes a link in place of the
                // whole span, marked so it's still drawn as code.
                let ticks = String(expected[..<start].reversed().prefix { $0 == "`" })
                let closing = String(expected[end...].prefix { $0 == "`" })
                let isID = ["ask", "artifact", "work_item"].contains(reference.kind)
                let wrapsSpan = isID && !ticks.isEmpty && ticks == closing
                let from = wrapsSpan ? expected.index(start, offsetBy: -ticks.count) : start
                let to = wrapsSpan ? expected.index(end, offsetBy: closing.count) : end
                let label = String(expected[start..<end])
                let target = wrapsSpan ? "\(TextReferenceLinks.codeIDScheme):\(reference.target)" : reference.target
                expected.replaceSubrange(from..<to, with: "[\(label)](\(target))")
            }
            #expect(TextReferenceLinks.markdown(sample.text, project: sample.project, ids: true) == expected, "\(sample.name)")
        }
    }

    @MainActor @Test func anIdAloneInACodeSpanBecomesOneLinkThatKeepsItsCodeLook() throws {
        let source = "Open `ask_1234abcd1234abcd` or ask_1234abcd1234abcd."
        // Only room posts link ids; chats, asks and boards keep them as text.
        #expect(TextReferenceLinks.markdown(source) == source)
        #expect(TextReferenceLinks.markdown(source, tableLinks: false) == source)
        let linked = TextReferenceLinks.markdown(source, ids: true)
        #expect(linked == "Open [ask_1234abcd1234abcd](cortexkit-code-id:ask_1234abcd1234abcd) or [ask_1234abcd1234abcd](ask_1234abcd1234abcd).")
        let drawn = MarkdownAttributedText.inline(linked, font: .systemFont(ofSize: 17), lineSpacing: 0,
                                                  keepingLinks: true, underlineLinks: true)
        var links: [(text: String, monospaced: Bool)] = []
        drawn.enumerateAttribute(.link, in: NSRange(location: 0, length: drawn.length)) { value, range, _ in
            guard let url = value as? URL else { return }
            #expect(ChatLinkTarget(url) == .ask(requestID: "ask_1234abcd1234abcd"))
            // The text view draws an ask link as a chip while the ask waits;
            // an underline would show it as a link when it doesn't open.
            #expect(drawn.attribute(.underlineStyle, at: range.location, effectiveRange: nil) == nil)
            let font = drawn.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            links.append(((drawn.string as NSString).substring(with: range),
                          font?.fontName == UIFont.monospacedSystemFont(ofSize: 16, weight: .regular).fontName))
        }
        // No backtick or bracket shows: the code span is the link's label.
        #expect(drawn.string == "Open ask_1234abcd1234abcd or ask_1234abcd1234abcd.")
        #expect(links.map(\.text) == ["ask_1234abcd1234abcd", "ask_1234abcd1234abcd"])
        #expect(links.map(\.monospaced) == [true, false])
    }

    @Test func unicodeAndNoProject() {
        let source = "👩🏽‍💻 Résumé: Issue 322 and cortexkit/aft#12; #4."
        #expect(TextReferenceLinks.markdown(source) == "👩🏽‍💻 Résumé: Issue 322 and [cortexkit/aft#12](https://github.com/cortexkit/aft/issues/12); #4.")
        #expect(TextReferenceLinks.markdown(source, project: .init(id: "no-repository")) == TextReferenceLinks.markdown(source))
        #expect(TextReferenceLinks.markdown("é Issue 322", project: Self.project)
            == "é [Issue 322](https://github.com/cortexkit/occipital/issues/322)")
    }

    @Test func mentionInMarkdownLinkLabelIsNotAChip() {
        let source = "[press `]` with @Ada](help) and @Bea"
        let mentions = TextReferenceLinks.mentions(in: source)
        #expect(mentions.map(\.target) == ["Bea"])
        #expect(mentions.first?.start == source.utf8.count - "@Bea".utf8.count)
    }

    @Test func retainedCacheIsBoundedAndEvictionPreservesAnswers() {
        let target = "https://github.com/cortexkit/occipital/issues/322"
        for index in 0...TextReferenceLinks.retainedLimit {
            let source = "Cache passage \(index): Issue 322."
            let expected = "Cache passage \(index): [Issue 322](\(target))."
            if index.isMultiple(of: 2) {
                #expect(TextReferenceLinks.markdown(source, project: Self.project, transient: true) == expected)
            }
            #expect(TextReferenceLinks.markdown(source, project: Self.project) == expected)
            #expect(TextReferenceLinks.markdown(expected, project: Self.project) == expected)
        }
        #expect(TextReferenceLinks.retainedCountForTesting <= TextReferenceLinks.retainedLimit)
        // The oldest passage must still resolve correctly after eviction.
        #expect(TextReferenceLinks.markdown("Cache passage 0: Issue 322.", project: Self.project)
            == "Cache passage 0: [Issue 322](\(target)).")
        #expect(TextReferenceLinks.retainedCountForTesting <= TextReferenceLinks.retainedLimit)
    }

    @MainActor @Test func resolverTiming() throws {
        let project = String(decoding: try JSONEncoder().encode(Self.project), as: UTF8.self)
        for count in [2_000, 30_000] {
            let unit = "The fix for Issue 322 follows PR #499. Résumé and `PR 12` stay readable.\n\n"
            let text = String(String(repeating: unit, count: count / unit.count + 1).prefix(count))
            let clock = ContinuousClock()
            let start = clock.now
            let response = try OccipitalReferenceResolver.references(in: text, project: project)
            let elapsed = start.duration(to: clock.now)
            #expect(!response.isEmpty)
            print("Reference resolver main-thread \(count) characters: \(elapsed)")
            let injectionStart = clock.now
            let linked = TextReferenceLinks.markdown(text, project: Self.project)
            let injectionElapsed = injectionStart.duration(to: clock.now)
            #expect(linked != text)
            print("Reference injection cache-miss main-thread \(count) characters: \(injectionElapsed)")
        }
    }

    @MainActor @Test func linkedHeightMatchesPlain() {
        let source = "Résumé: Issue 322 and PR #499 are ready.\n\n- Check pull request 12\n- Keep `PR 9` as code."
        let linked = TextReferenceLinks.markdown(source, project: Self.project)
        #expect(linked != source)
        for width: CGFloat in [220, 361, 393] {
            #expect(AgentTurnBodyView.height(for: source, width: width)
                == AgentTurnBodyView.height(for: linked, width: width))
            let view = AgentTurnBodyView()
            view.render(text: linked)
            view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(for: width))
            view.layoutIfNeeded()
            #expect(view.height(for: width) == AgentTurnBodyView.height(for: source, width: width))
        }
    }

    @Test func chatTablesKeepTheirOriginalSource() {
        let table = "| Issue 322 | PR #499 |\n| --- | --- |\n| pull request 12 | cortexkit/aft#4 |"
        let source = "PR 3 before\n\n" + table + "\n\nIssue 5 after"
        let linked = TextReferenceLinks.markdown(source, project: Self.project, tableLinks: false)
        #expect(linked.contains(table))
        #expect(linked.hasPrefix("[PR 3](https://github.com/cortexkit/occipital/issues/3) before"))
        #expect(linked.hasSuffix("[Issue 5](https://github.com/cortexkit/occipital/issues/5) after"))
        #expect(TextReferenceLinks.markdown(source, project: Self.project).contains("| [Issue 322]("))
    }

    @MainActor @Test func transcriptAndRevealUsePresentationCopies() throws {
        let source = "Résumé: Issue 322 and PR #499 are ready."
        let message = AgentTranscriptMessage(
            ordinal: 0, role: "assistant", messageID: "references", text: source,
            blockSummaries: [], createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        let entry = AlfonChatEntry.turn(message)
        let scope = ChatLinkScope(client: LinkComputer())
        scope.projectInformation = Self.project
        let row = TranscriptRowView()
        row.render(entry: entry, linkScope: scope) { _ in }
        let text = try #require(Self.textViews(in: row).first)
        #expect(ChatLinks.targets(in: text.attributedText).count == 2)
        #expect(text.text == source)
        #expect(message.text == source)
        #expect(entry == .turn(message))
        #expect(TranscriptRowView.height(entry: entry, width: 393, project: Self.project)
            == TranscriptRowView.height(entry: entry, width: 393))

        let live = TranscriptInFlightRowView()
        let words = TranscriptInFlightDisplay(text: source)
        live.frame = CGRect(x: 0, y: 0, width: 393, height: TranscriptInFlightRowView.height(words, width: 393, project: Self.project))
        live.render(words, project: Self.project)
        #expect(Self.textViews(in: live).contains { ChatLinks.targets(in: $0.attributedText).count == 2 })
        #expect(live.frame.height == TranscriptInFlightRowView.height(words, width: 393))
    }

    @MainActor @Test func linkedNativeTableKeepsOriginalGeometry() {
        let source = "| Reference | Status |\n| --- | --- |\n| Issue 322 | PR #499 |\n| cortexkit/aft#12 | Ready |"
        let plain = MarkdownProseView(markdown: source)
        let linked = MarkdownProseView(markdown: TextReferenceLinks.markdown(source, project: Self.project),
            measurementMarkdown: source)
        let size = CGSize(width: 393, height: 1600)
        #expect(plain.sizeThatFits(size) == linked.sizeThatFits(size))
        linked.frame = CGRect(origin: .zero, size: linked.sizeThatFits(size))
        linked.layoutIfNeeded()
        #expect(!Self.textViews(in: linked).flatMap { ChatLinks.targets(in: $0.attributedText) }.isEmpty)
    }

    @MainActor private static func textViews(in view: UIView) -> [SelectableMarkdownTextView] {
        (view as? SelectableMarkdownTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    @MainActor @Test func renderChatAndAskLightAndDark() throws {
        let source = "Issue 322 is ready. Review PR #499 and **pull request 12** before merging.\n\nThe notes also name cortexkit/aft#12; `PR 9` stays code."
        let message = AgentTranscriptMessage(
            ordinal: 0, role: "assistant", messageID: "reference-render", text: source,
            blockSummaries: [], createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        let scope = ChatLinkScope(client: LinkComputer())
        scope.projectInformation = Self.project
        let folder = try TestRenders.folder("reference-link-renders")
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(#"{"requestID":"ask_references","question":"Issue 322 and [review](https://example.com/review)?","context":"The fix in pull request 12 covers cortexkit/aft#12. Read [the release notes](https://example.com/notes) before merging. Keep `PR 9` as code.","askedAt":1794067200000}"#.utf8))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .light ? "light" : "dark"
            let height = TranscriptRowView.height(entry: .turn(message), width: 393, project: Self.project)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
            row.render(entry: .turn(message), linkScope: scope) { _ in }
            row.layoutIfNeeded()
            let chat = ComponentSnapshots.render(row, style: style, margin: 0, scale: 3)
            #expect(chat.size.width == 393)
            if let folder { try #require(chat.pngData()).write(to: folder.appendingPathComponent("chat-\(suffix).png")) }

            let content = AskPageColumn([.init(view: AskOpeningSections(ask: ask, project: Self.project), inset: 18)],
                padding: UIEdgeInsets(top: 18, left: 0, bottom: 18, right: 0))
            let image = try renderAskSubview(content, width: 393, style: style)
            #expect(image.size.width == 393)
            if let folder { try #require(image.pngData()).write(to: folder.appendingPathComponent("ask-\(suffix).png")) }
        }
    }
}
