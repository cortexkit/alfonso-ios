import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    /// A reply written with components, while its words are still coming.
    @Suite("Rich streaming replies")
    @MainActor
    struct ReplyStreamingTests {
        static func recordedMessage() throws -> AgentTranscriptMessage {
            let url = TestFolders.fixtures.appendingPathComponent("phone-reader-head-rich-v1/64-exact-read.json")
            let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
            // Catalog 1.0's old digest is retired in this library. These tests
            // are about words that grow under the current catalog, not about a
            // retired stamp. Keep the pinned recording's bytes unchanged on disk.
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self).replacingOccurrences(
                of: "beb0904e8b402916d84d7609a8b06db30ac308f692dcc048db2dc1138cd0c986", with: digest)
            let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            return try #require(AgentTranscriptDecoder.decode(result).messages.first)
        }

        static func message() throws -> AgentTranscriptMessage {
            var message = try recordedMessage()
            // Keep a block after the callout, so that the tests see one whole
            // component come behind another in the current catalog.
            let table = try #require(message.text.range(of: "<Table"))
            message.text.replaceSubrange(table.lowerBound..<message.text.endIndex,
                with: #"<LinkCard href="https://example.com/checks" title="Probe results" />"#)
            return message
        }

        static func display(_ message: AgentTranscriptMessage, text: String? = nil) -> TranscriptInFlightDisplay {
            TranscriptInFlightDisplay(
                text: text ?? message.text, messageID: message.messageID ?? "recorded", richUi: message.richUi)
        }

        /// The stamp as Chat Views writes it on a passage.
        private static func wire(_ stamp: RichReplyStamp) -> [String: Any] {
            ["dialect": stamp.dialect, "catalogDigest": stamp.catalogDigest]
        }

        private static func recordedText(_ name: String) throws -> String {
            let recording = try EngineFixtures.vector(name)
            guard case let .steps(steps) = recording.response else { throw EngineFixtures.Failure.invalidVector(name) }
            var bytes = Data()
            for step in steps {
                if step.entry == "occ_reply_chunk" { bytes.append(try step.bytes("bytes")) }
                if step.entry == "occ_reply_finish" { bytes.append(try step.bytes("tail")) }
            }
            return try #require(String(data: bytes, encoding: .utf8))
        }

        private final class Clock { var time = 100.0 }

        /// What the screen shows of `text`, step by step, while it comes in
        /// pieces that end anywhere.
        private static func shownWords(of text: String, stamp: RichReplyStamp) throws -> [String] {
            let clock = Clock()
            var pace = ChatListPace(now: { clock.time }, grows: { _ in true })
            pace.showAll()
            var shown: [String] = []
            func look() {
                guard let words = pace.visible.from(0).last?.words, !words.isEmpty, words != shown.last else { return }
                shown.append(words)
            }
            func receive(_ end: Int, writing: Bool) throws {
                let passage = ChatListSample.passage(String(text.prefix(end)), message: 1, writing: writing, richUi: wire(stamp))
                pace.receive([try #require(ChatListEntry(passage.raw))])
                look()
            }
            func step() {
                clock.time += 1.0 / 60
                _ = pace.step()
                look()
            }
            for end in stride(from: 9, to: text.count, by: 9) {
                try receive(end, writing: true)
                for _ in 0..<6 { step() }
            }
            try receive(text.count, writing: false)
            for _ in 0..<120 where pace.isWaiting { step() }
            return shown
        }

        /// The height the finished reply has in the chat.
        private static func storedHeight(of message: AgentTranscriptMessage, width: CGFloat) async throws -> CGFloat {
            let entry = AlfonChatEntry.turn(message)
            let store = RichReplyStore()
            await OccipitalEngine.$deadlinesOffForTesting.withValue(true) { _ = await store.prepare([entry], width: width) }
            return try #require(store.prepared(for: message, entryID: entry.id, width: width)).height
        }

        private static func body(in row: TranscriptInFlightRowView) throws -> RichReplyBodyView {
            try #require(row.subviews.compactMap { $0 as? RichReplyBodyView }.first)
        }

        /// A chat whose records don't name a catalog the way they should still
        /// shows the words.
        @Test func aPassageCarriesItsStampAndAPartialOneLosesNoWords() throws {
            let stamp = try #require(ReplyStreamingTestsHelpers.message().richUi)
            let passage = ChatListSample.passage("hello", message: 1, richUi: Self.wire(stamp))
            #expect(ChatListEntry(passage.raw)?.message.richUi == stamp)
            let partial: [Any] = [NSNull(), [String: Any](), ["dialect": "1.0"], ["catalogDigest": "digest"], 42]
            for raw in partial {
                let entry = try #require(ChatListEntry(ChatListSample.passage("hello", message: 1).with(["richUi": raw]).raw))
                #expect(entry.message.richUi == nil)
                #expect(entry.words == "hello")
            }
        }

        /// Recorded replies, each shown up to the end of one component after
        /// the other, as the chat has them prepared.
        @Test(arguments: [
            ("reply-16.08-reply-test-run-streamed.json", 4),
            ("reply-16.09-reply-places-streamed.json", 5),
            ("reply-16.10-reply-disk-use-streamed.json", 4),
            ("reply-16.11-reply-degrades-streamed.json", 3),
        ])
        func eachComponentOfARecordedReplyIsDrawnAsSoonAsItsWhole(_ name: String, components: Int) async throws {
            let width: CGFloat = 393
            let text = try Self.recordedText(name)
            let message = try ReplyPreparationTestsHelpers.message(text, id: name)
            let ends = LiveRevealMarkdown.componentSpans(in: text).filter(\.complete).map(\.range.upperBound)
            #expect(ends.count == components)
            let stream = RichReplyStream()
            stream.preparesWithoutDeadlineForTesting = true
            try await ComponentSamples.withRichMetrics {
                var height: CGFloat = 0
                for end in ends + [text.count] {
                    let display = ReplyStreamingTestsHelpers.display(message, text: String(text.prefix(end)))
                    await stream.prepare(display, width: width)
                    let prepared = try #require(stream.prepared(for: display, width: width), "\(name) up to \(end)")
                    #expect(!prepared.plainTextOnly, "\(name) up to \(end)")
                    #expect(prepared.height > 0 && prepared.height >= height, "\(name) up to \(end)")
                    height = prepared.height
                }
                #expect(try await Self.storedHeight(of: message, width: width) == height)
            }
        }

        /// While a reply comes at its reading pace, a component appears at once
        /// with all that is in it, and none of its source before. What stands
        /// above the new words keeps its place, and the finished reply is as
        /// high as the growing one was.
        @Test func aComponentAppearsWholeAndNothingAboveTheNewWordsMoves() async throws {
            let text = try Self.recordedText("reply-open-callout-streamed.json")
                + " The release goes out tonight, and nobody has to wait for the harbour preview any longer than that."
            let message = try ReplyPreparationTestsHelpers.message(text)
            let steps = try Self.shownWords(of: text, stamp: #require(message.richUi))
            #expect(steps.count >= 3 && steps.last == text)
            let width: CGFloat = 393
            let stream = RichReplyStream()
            stream.preparesWithoutDeadlineForTesting = true
            let row = TranscriptInFlightRowView()
            try await ComponentSamples.withRichMetrics {
                var height: CGFloat = 0
                var calloutFrame: CGRect?
                for shown in steps {
                    let display = ReplyStreamingTestsHelpers.display(message, text: shown)
                    if !stream.grow(display, width: width) { await stream.prepare(display, width: width) }
                    let prepared = try #require(stream.prepared(for: display, width: width), "after \(shown.suffix(20))")
                    row.frame = CGRect(x: 0, y: 0, width: width,
                                       height: TranscriptInFlightRowView.height(display, width: width, rich: prepared))
                    row.render(display, rich: prepared)
                    row.layoutIfNeeded()
                    let body = try Self.body(in: row)
                    #expect(body.frame.height == prepared.height)
                    #expect(prepared.height >= height, "the reply got shorter after \(shown.suffix(20))")
                    height = prepared.height

                    #expect(!ChatScreenSupport.words(in: row).contains { $0.contains("<") }, "after \(shown.suffix(20))")
                    let callout = body.renderedSegmentViews.compactMap { $0 as? RichCalloutView }.first
                    #expect((callout != nil) == shown.contains("</Callout>"))
                    guard let callout else { continue }
                    let inside = ChatScreenSupport.words(in: callout).joined(separator: "\n")
                    #expect(inside.contains("Check CI first.") && inside.contains("Then tag it."))
                    #expect(calloutFrame == nil || callout.frame == calloutFrame)
                    calloutFrame = callout.frame
                }
                #expect(calloutFrame != nil)
                #expect(stream.evaluationsForTesting == 1, "only the component needs the language library")
                #expect(try await Self.storedHeight(of: message, width: width) == height)
            }
        }

        @Test func grownProseHasTheExactHeightAndLinePositionsOfTheEvaluatedReply() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            let badge = try #require(message.text.range(of: "</Badge>"))
            let anchor = String(message.text[..<badge.upperBound])
            let tails = [
                " with more words that wrap across several lines while the prepared badge remains inside the same sentence.",
                "\n\n9. Ninth item\n10. Tenth item wraps over several lines at the phone width.\n\n- Outer item\n  - Nested item\n- [x] Completed item",
                " with **bold words**, `inline code`, and [a complete link](https://example.com).\nA soft break continues here.\n\nA second paragraph wraps over several lines at the phone width.",
                "\n\n1\n2  \n3\\\n4\n\n- top\n  bottom\n\n> first\n> second",
                "\n\n## A heading\n\n- First item with **bold words**\n- Second item wraps over several lines at the phone width.\n\n> A quoted line\n> Another quoted line"
            ]
            func evaluated(_ display: TranscriptInFlightDisplay) async throws -> RichReplyPrepared {
                let stream = RichReplyStream()
                await stream.prepare(display, width: 393)
                #expect(stream.evaluationsForTesting == 1)
                return try #require(stream.prepared(for: display, width: 393))
            }
            try await ComponentSamples.withRichMetrics {
                for tail in tails {
                    let stream = RichReplyStream()
                    let start = ReplyStreamingTestsHelpers.display(message, text: anchor)
                    await stream.prepare(start, width: 393)
                    let row = TranscriptInFlightRowView()
                    row.render(start, rich: stream.prepared(for: start, width: 393))
                    let body = try Self.body(in: row)
                    let display = ReplyStreamingTestsHelpers.display(message, text: anchor + tail)
                    try #require(stream.grow(display, width: 393) { segment, part in
                        body.proseTextView(segment: segment, part: part, width: 361)
                    })
                    #expect(stream.evaluationsForTesting == 1, "prose must grow without the language library")
                    let grown = try #require(stream.prepared(for: display, width: 393))
                    row.render(display, rich: grown)
                    #expect(row.subviews.contains { $0 === body })
                    let finished = try await evaluated(display)
                    #expect(grown.height == finished.height, "tail: \(tail)")
                    try assertProseGeometry(grown, equals: finished)
                }
                let stream = RichReplyStream()
                let prefix = String(message.text[..<message.text.range(of: "<Badge")!.lowerBound])
                let display = ReplyStreamingTestsHelpers.display(message, text: prefix)
                try #require(stream.grow(display, width: 393))
                #expect(stream.evaluationsForTesting == 0)
                try assertProseGeometry(#require(stream.prepared(for: display, width: 393)), equals: await evaluated(display))
            }
        }

        private func assertProseGeometry(_ cheap: RichReplyPrepared, equals finished: RichReplyPrepared) throws {
            #expect(cheap.height == finished.height)
            #expect(cheap.segments.count == finished.segments.count)
            for (before, after) in zip(cheap.segments, finished.segments) {
                guard case let .prose(a) = before, case let .prose(b) = after else { continue }
                #expect(a.height == b.height)
                #expect(a.parts.count == b.parts.count)
                for (first, second) in zip(a.parts, b.parts) {
                    guard case let .text(x) = first, case let .text(y) = second else { continue }
                    #expect(x.height == y.height)
                    #expect(x.string.string == y.string.string)
                    let left = SelectableMarkdownTextView()
                    let right = SelectableMarkdownTextView()
                    left.setLinkedText(x.string)
                    right.setLinkedText(y.string)
                    #expect(linePositions(in: left) == linePositions(in: right))
                }
            }
        }

        private func linePositions(in view: SelectableMarkdownTextView) -> [CGRect] {
            view.frame = CGRect(x: 0, y: 0, width: 361, height: 2_000)
            view.layoutIfNeeded()
            let layout = view.layoutManager
            layout.ensureLayout(for: view.textContainer)
            var lines: [CGRect] = []
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { rect, used, _, range, _ in
                let baseline = rect.minY + layout.location(forGlyphAt: range.location).y
                lines.append(CGRect(x: used.minX, y: baseline, width: used.width, height: used.height))
            }
            return lines
        }

        /// A word more is drawn in the views that are there, and every line
        /// that stood keeps its place.
        @Test func newWordsKeepTheTextViewAndEveryLineAboveThem() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            let stream = RichReplyStream()
            let row = TranscriptInFlightRowView()
            func draw(_ text: String) throws -> RichReplyPrepared {
                let display = ReplyStreamingTestsHelpers.display(message, text: text)
                try #require(stream.grow(display, width: 393))
                let prepared = try #require(stream.prepared(for: display, width: 393))
                row.render(display, rich: prepared)
                return prepared
            }
            _ = try draw("Canary ")
            let body = try Self.body(in: row)
            let prose = try #require(body.subviews.first as? RichProseView)
            let text = try #require(prose.subviews.first as? SelectableMarkdownTextView)
            _ = try draw("Canary Head ")
            #expect(row.subviews.contains { $0 === body })
            #expect(body.subviews.first === prose)
            #expect(prose.subviews.first === text)
            #expect(text.text == "Canary Head")

            var lines: [CGFloat] = []
            var words = "Canary Head "
            let sentence = "says that the harbour preview keeps its labels clear in the evening light, "
                + "and that the lighthouse stays readable behind the fog."
            for word in sentence.split(separator: " ") {
                words += word + " "
                let prepared = try draw(words)
                guard case let .prose(section)? = prepared.segments.first, case let .text(drawn)? = section.parts.first else {
                    Issue.record("expected prose")
                    return
                }
                let view = SelectableMarkdownTextView()
                view.setLinkedText(drawn.string)
                let now = linePositions(in: view).map(\.minY)
                #expect(now.starts(with: lines), "a line moved with \(word)")
                lines = now
            }
            #expect(lines.count >= 3)
            #expect(prose.subviews.first === text)
            #expect(stream.evaluationsForTesting == 0)
        }

        @Test func aNewComponentKeepsTheViewsOfTheOnesThatDidNotChange() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            let card = try #require(message.text.range(of: "<LinkCard"))
            let prefix = String(message.text[..<card.lowerBound])
            try await ComponentSamples.withRichMetrics {
                let stream = RichReplyStream()
                let row = TranscriptInFlightRowView()
                @MainActor func draw(_ display: TranscriptInFlightDisplay) async throws
                    -> (prepared: RichReplyPrepared, body: RichReplyBodyView) {
                    await stream.prepare(display, width: 393)
                    let prepared = try #require(stream.prepared(for: display, width: 393))
                    row.render(display, rich: prepared)
                    return (prepared, try Self.body(in: row))
                }
                let before = try await draw(ReplyStreamingTestsHelpers.display(message, text: prefix))
                let oldViews = before.body.renderedSegmentViews
                let after = try await draw(ReplyStreamingTestsHelpers.display(message))
                #expect(after.prepared.segments.count > before.prepared.segments.count)
                #expect(zip(oldViews, after.body.renderedSegmentViews).allSatisfy { $0 === $1 })
                #expect(after.body.laidOutContentHeight == after.prepared.height)
                let newViews = after.body.renderedSegmentViews
                var changed = message
                changed.text = message.text.replacingOccurrences(of: "Session summary", with: "Updated summary")
                let changedBody = try await draw(ReplyStreamingTestsHelpers.display(changed)).body
                #expect(changedBody.renderedSegmentViews[0] === newViews[0])
                #expect(changedBody.renderedSegmentViews[1] !== newViews[1], "a callout with another title must be drawn again")
                #expect(changedBody.accessibilityLabel?.contains("Updated summary") == true)
            }
        }

        /// A reply whose components this app has is drawn with them. One from
        /// another catalog is readable text, and one without a stamp or in an
        /// unknown dialect is Markdown.
        @Test func aCatalogThisAppLacksIsReadableTextAndAnUnknownDialectIsMarkdown() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            try await ComponentSamples.withRichMetrics {
                for kind in 0..<4 {
                    let stream = RichReplyStream()
                    var display = ReplyStreamingTestsHelpers.display(message)
                    switch kind {
                    case 1: display.richUi = nil
                    case 2: display.richUi?.catalogDigest = "not-the-built-in-catalog"
                    case 3: display.richUi?.dialect = "2.0"
                    default: break
                    }
                    await stream.prepare(display, width: 393)
                    let rich = stream.prepared(for: display, width: 393)
                    #expect((rich != nil) == (kind == 0 || kind == 2))
                    let row = TranscriptInFlightRowView()
                    row.render(display, rich: rich)
                    #expect(row.subviews.contains(where: { $0 is RichReplyBodyView }) == (kind == 0 || kind == 2))
                    let height = TranscriptInFlightRowView.height(display, width: 393, rich: rich)
                    #expect(height > 0)
                    if let rich {
                        // Words without a bubble have a message's room above and below.
                        #expect(height == rich.height + 2 * TranscriptRowView.messagePadding)
                        let body = try Self.body(in: row)
                        #expect(rich.plainTextOnly == (kind == 2))
                        if kind == 0 {
                            #expect(body.accessibilityLabel?.contains("[probes answered]") == true)
                            #expect(body.accessibilityLabel?.contains("<Badge") == false)
                        } else {
                            #expect(!body.isAccessibilityElement)
                            let text = MentionRenderTestsHelpers.descendants(body).compactMap { $0 as? SelectableMarkdownTextView }
                            #expect(text.contains { !$0.accessibilityElementsHidden && $0.text.contains("probes answered") })
                            #expect(!text.contains { $0.text.contains("<Badge") })
                        }
                    }
                }
            }
        }

        @Test func byteSplitsInsideTagsAndUnicodeMatchTheOneShotLayout() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            // The recorded passage is ASCII. This tail also exercises a chunk ending
            // inside a UTF-8 scalar, which must be retained by the library session.
            let source = message.text + "\n\nThe café is open ☕️."
            let stamp = try #require(message.richUi)
            let engine = OccipitalEngine.shared
            guard case let .ready(scope) = await engine.openChat() else { Issue.record("no scope"); return }
            try await ComponentSamples.withRichMetrics {
                let oneShot = RichReplyStore()
                let complete = await engine.prepare(.reply(
                    stamp: #"{"dialect":"1.0"}"#,
                    layout: RichComponentMeasure.layoutJSON(width: 361, network: .unknown),
                    steps: [.finish(tail: Data(source.utf8), records: RichReplyStrings.emptyRecords)]), in: scope)
                let completeTree = complete.calls.last?.response.flatMap(RichJSON.parse)?["tree"].map(RichReplyStore.json)
                var stored = message
                stored.text = source
                stored.reasoning = []
                let entry = AlfonChatEntry.turn(stored)
                _ = await oneShot.prepare([entry], width: 393)
                let expected = try #require(oneShot.prepared(for: stored, entryID: entry.id, width: 393))
                let expectedFrames = RichReplyLayout.frames(segments: expected.segments, width: 361).frames
                let bytes = Data(source.utf8)
                for size in [1, 17, 61] {
                    guard case let .ready(session) = await engine.openReplyStream(
                        stamp: #"{"dialect":"\#(stamp.dialect)"}"#,
                        layout: RichComponentMeasure.layoutJSON(width: 361, network: .unknown), in: scope)
                    else { Issue.record("no reply session"); continue }
                    var last: OccipitalExecution?
                    for start in stride(from: 0, to: bytes.count, by: size) {
                        let execution = await engine.appendReplyStream(session, bytes: bytes.subdata(in: start..<min(start + size, bytes.count)))
                        #expect(RichReplyStore.isRichExecution(execution))
                        last = execution
                    }
                    let builder = RichReplyStore()
                    #expect(RichReplyStore.isRichExecution(try #require(last)))
                    let execution = await engine.finishReplyStream(session)
                    let streamTree = execution.calls.last?.response.flatMap(RichJSON.parse)?["tree"].map(RichReplyStore.json)
                    #expect(streamTree == completeTree)
                    let final = try #require(await builder.prepareRevision(
                        execution, text: source, entryID: "split-\(size)", width: 393,
                        network: .unknown, expectedDigest: stamp.catalogDigest, started: .now))
                    #expect(final.height == expected.height, "split \(size)")
                    #expect(RichReplyLayout.frames(segments: final.segments, width: 361).frames == expectedFrames)
                    await engine.closeReplyStream(session)
                }
            }
            await engine.closeChat(scope)
        }

        private final class FailingMetrics: OccipitalMetricsProvider, @unchecked Sendable {
            let slow: Bool
            private let lock = NSLock()
            private var delayed = false
            init(slow: Bool) { self.slow = slow }
            func value() -> Double {
                lock.lock()
                let delay = slow && !delayed
                delayed = true
                lock.unlock()
                if delay { Thread.sleep(forTimeInterval: OccipitalEngine.preparationBudget / .seconds(1) + 0.1) }
                if slow { return 20 }
                return .nan
            }
            func lineHeight(style: OccipitalTextStyle) -> Double { value() }
            func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double { value() }
            func width(text: String, style: OccipitalTextStyle) -> Double { value() }
        }

        /// A component that can't be measured, or not in time, leaves the reply
        /// as Markdown, also when the next words come.
        @Test func aFailedComponentLeavesTheReplyAsMarkdown() async throws {
            let message = try ReplyStreamingTestsHelpers.message()
            for slow in [false, true] {
                let stream = RichReplyStream()
                let display = ReplyStreamingTestsHelpers.display(message)
                await OccipitalEngine.shared.setMetricsProvider { FailingMetrics(slow: slow) }
                await stream.prepare(display, width: 393)
                await OccipitalEngine.shared.setMetricsProvider { OccipitalFixedMetrics() }
                #expect(stream.prepared(for: display, width: 393) == nil)
                #expect(!stream.needsPreparation(display, width: 393))
                let row = TranscriptInFlightRowView()
                row.render(display, rich: stream.prepared(for: display, width: 393))
                #expect(TranscriptInFlightRowView.height(display, width: 393) > 0)
                #expect(!row.subviews.contains(where: { $0 is RichReplyBodyView }))
                // A late answer of the library neither replaces the Markdown
                // nor brings the components back.
                try await Task.sleep(for: .milliseconds(400))
                let longer = ReplyStreamingTestsHelpers.display(message, text: message.text + "\nDone.")
                #expect(!stream.grow(longer, width: 393))
                await stream.prepare(longer, width: 393)
                #expect(stream.prepared(for: longer, width: 393) == nil)
            }
        }

        /// The words of a growing reply don't know whether the computer lets
        /// links load. When the finished reply says it doesn't, its link is
        /// text, with that text's height, and not the card that stood there.
        @Test func aFinishedReplyWithoutNetworkIsMeasuredAnew() async throws {
            var message = try ReplyStreamingTestsHelpers.message()
            message.text = #"<LinkCard href="https://example.com/menu" title="The café menu" "#
                + #"description="Breakfast, coffee and the terrace." />"#
            message.reasoning = []
            message.network = "no"
            let entry = AlfonChatEntry.turn(message)
            let display = ReplyStreamingTestsHelpers.display(message)
            let stream = RichReplyStream()
            let store = RichReplyStore()
            try await ComponentSamples.withRichMetrics {
                await stream.prepare(display, width: 393)
                let grown = try #require(stream.prepared(for: display, width: 393))
                store.adopt(grown, for: .display(entry.id, display))
                #expect(store.preparedForRow(.display(entry.id, display), width: 393) != nil)
                #expect(store.prepared(for: message, entryID: entry.id, width: 393) == nil,
                        "what stood while the words came isn't the finished reply")
                _ = await store.prepare([entry], width: 393)
                let stored = try #require(store.prepared(for: message, entryID: entry.id, width: 393))
                guard case let .block(block) = try #require(stored.segments.first) else {
                    Issue.record("expected the stored link component")
                    return
                }
                #expect(block.network == .no)
                let plain = RichTextMeasurer().measure(RichTextSpec(
                    text: "The café menu (https://example.com/menu)", style: .body), width: 361).height
                #expect(block.box.size.height == plain)
                #expect(stored.height != grown.height, "the text form has its own height")
                #expect(TranscriptRowView.height(entry: entry, width: 393, store: store)
                        == stored.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry))
            }
        }
    }
}

// MARK: On the screen

extension EngineTests.ReplyStreamingTests {
    private static let replyID = "e:passage:m2#0"

    private static func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        guard !view.isHidden else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
    }

    /// Whether the reply's row is drawn with all of its words there, or while
    /// they still come.
    private static func row(_ screen: ChatScreenSupport.Screen) -> (index: Int, isFinished: Bool)? {
        guard let index = screen.controller.drawnRows.firstIndex(where: { $0.id == replyID }) else { return nil }
        if case .turn = screen.controller.drawnRows[index] { return (index, true) }
        return (index, false)
    }

    @Test func aGrowingRichReplyKeepsItsRowAndHeightWhenItsFinished() async throws {
        let message = try ReplyStreamingTestsHelpers.message()
        let stamp = Self.wire(try #require(message.richUi))
        let computer = ChatListComputer([.person("How did the probes go?", message: 1), .chat(isWorking: true)])
        try await ComponentSamples.withRichMetrics {
            let screen = try ChatScreenSupport.makeScreen(client: computer)
            defer { screen.window.isHidden = true }
            @MainActor func isDrawn(finished: Bool) -> Bool {
                Self.row(screen)?.isFinished == finished
                    && Self.descendants(RichReplyBodyView.self, in: screen.window).first?
                    .accessibilityLabel?.contains("Session summary") == true
            }
            @MainActor func height() throws -> CGFloat {
                let index = try #require(Self.row(screen)).index
                let path = IndexPath(item: index, section: 0)
                return try #require(screen.controller.collectionView.layoutAttributesForItem(at: path)).size.height
            }
            computer.put(.passage(message.text, message: 2, writing: true, richUi: stamp))
            try #require(await ChatScreenSupport.eventually { isDrawn(finished: false) })
            let growing = try height()
            computer.put(.passage(message.text, message: 2, richUi: stamp), .chat(isWorking: false))
            try #require(await ChatScreenSupport.eventually { isDrawn(finished: true) })
            #expect(try height() == growing)
            let row = try #require(screen.controller.drawnRows.first { $0.id == Self.replyID })
            let width = screen.controller.collectionView.bounds.width
            let rich = try #require(screen.controller.collectionController.richPrepared(for: row, width: width))
            #expect(!rich.isLive, "the finished reply's links open")
        }
    }

    /// With reduced motion, or in a chat that is opened in the middle of a
    /// reply, words aren't paced. A component whose end hasn't come waits
    /// there as well: nobody should read its source.
    @Test func aHalfComponentNeverShowsItsSource() async throws {
        let text = try Self.recordedText("reply-open-callout-streamed.json")
        let half = try #require(text.range(of: "\nThen tag it."))
        let stamp = Self.wire(try #require(ReplyStreamingTestsHelpers.message().richUi))
        let computer = ChatListComputer([
            .person("May I merge?", message: 1), .chat(isWorking: true),
            .passage(String(text[..<half.lowerBound]), message: 2, writing: true, richUi: stamp),
        ])
        try await ComponentSamples.withRichMetrics {
            let screen = try ChatScreenSupport.makeScreen(client: computer)
            defer { screen.window.isHidden = true }
            @MainActor func words() -> String { ChatScreenSupport.words(in: screen.window).joined(separator: "\n") }
            try #require(await ChatScreenSupport.eventually { words().contains("Status:") })
            #expect(!words().contains("<Callout"), "\(words())")
            computer.put(.passage(text, message: 2, richUi: stamp), .chat(isWorking: false))
            try #require(await ChatScreenSupport.eventually {
                !Self.descendants(RichCalloutView.self, in: screen.window).isEmpty
            })
            #expect(!words().contains("<Callout"), "\(words())")
        }
    }

    /// The stored reply can be longer than what stood there. Its row takes the
    /// room for all of it, and the row after it stands below its last line.
    @Test(arguments: [false, true], [false, true])
    func aReplyThatGetsLongerHasRoomAboveTheNextRow(stamped: Bool, wasFinishedShort: Bool) async throws {
        let prefix = "The tide gauge is steady and the harbour chart is ready for the morning crew."
        let tail = "Before leaving, confirm that the outer channel is clear. The last reading goes in the harbour log."
        let reply = prefix + "\n\n" + tail
        let stamp = stamped ? Self.wire(try #require(ReplyStreamingTestsHelpers.message().richUi)) : nil
        let computer = ChatListComputer([.person("How is the harbour?", message: 1), .chat(isWorking: true)])
        try await ComponentSamples.withRichMetrics {
            let screen = try ChatScreenSupport.makeScreen(client: computer, paced: true, values: ChatTranscriptFixture.everything)
            let list = try #require(screen.controller.collectionView)
            let transcript = try #require(screen.controller.collectionController)
            defer {
                transcript.didMeasureToolTranscriptEntryForTesting = nil
                screen.window.isHidden = true
            }
            try #require(await ChatScreenSupport.eventually { screen.controller.drawnRows.contains { $0.id == "s:m1" } })
            computer.put(.passage(prefix, message: 2, writing: true, richUi: stamp))
            try #require(await ChatScreenSupport.eventually {
                ChatScreenSupport.inFlightText(in: screen.window)?.contains("morning") == true
            })
            #expect(Self.row(screen)?.isFinished == false)

            var shortFrame: CGRect?
            if wasFinishedShort {
                computer.put(.passage(prefix, message: 2, richUi: stamp))
                try #require(await ChatScreenSupport.eventually {
                    guard let row = Self.row(screen), row.isFinished else { return false }
                    return list.cellForItem(at: IndexPath(item: row.index, section: 0)) != nil
                })
                let index = try #require(Self.row(screen)).index
                shortFrame = try #require(list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
            }
            var measuredIDs: Set<String> = []
            transcript.didMeasureToolTranscriptEntryForTesting = { measuredIDs.insert($0) }
            computer.put(.passage(reply, message: 2, richUi: stamp), .arrival("A scheduled notice arrived.", message: 3))
            try #require(await ChatScreenSupport.eventually {
                screen.window.layoutIfNeeded()
                guard let row = Self.row(screen), row.isFinished,
                      let cell = list.cellForItem(at: IndexPath(item: row.index, section: 0)) else { return false }
                return Self.descendants(UITextView.self, in: cell).contains { $0.text.hasSuffix(tail) }
                    && ChatScreenSupport.rowTexts(in: screen.window).contains { $0.contains("A scheduled notice arrived.") }
            }, "rows: \(screen.controller.drawnRows.map(\.id))")

            let index = try #require(Self.row(screen)).index
            let entry = screen.controller.drawnRows[index]
            let cell = try #require(list.cellForItem(at: IndexPath(item: index, section: 0)))
            let frame = try #require(list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
            let next = try #require(list.layoutAttributesForItem(at: IndexPath(item: index + 1, section: 0))).frame
            let text = try #require(Self.descendants(UITextView.self, in: cell).first { $0.text.hasSuffix(tail) })
            let fitted = ceil(text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude)).height)
            var drawnHeight = fitted
            if stamped {
                drawnHeight = try #require(Self.descendants(RichReplyBodyView.self, in: cell).first).laidOutContentHeight
            }
            let required = drawnHeight + 2 * TranscriptRowView.outerVerticalPadding(for: entry)
                + (entry.drawsReplyBubble ? 2 * ChatReplyBubble.vertical : 0)
            if let shortFrame { #expect(required > shortFrame.height + 20) }
            #expect(fitted <= text.bounds.height + 1, "the last paragraph must fit inside its text view")
            #expect(abs(frame.height - cell.bounds.height) <= 0.5)
            #expect(abs(frame.height - required) <= 1,
                    "the row has \(frame.height) pt for \(required) pt of drawn content")
            #expect(next.minY >= frame.minY + required - 1,
                    "the next row at \(next.minY) pt overlaps text ending at \(frame.minY + required) pt")
            #expect(measuredIDs.contains(Self.replyID))
            #expect(!measuredIDs.contains("s:m1"), "the unchanged row above was measured again")
        }
    }
}

extension EngineTests.ReplyStreamingTests {
    @Test func storedRecordedDarkBadgeUsesTheComponentSnapshotPath() async throws {
        var message = try ReplyStreamingTestsHelpers.message()
        message.reasoning = []
        let entry = AlfonChatEntry.turn(message)
        let store = RichReplyStore()
        try await ComponentSamples.withRichMetrics {
            _ = await store.prepare([entry], width: 393)
            let prepared = try #require(store.prepared(for: message, entryID: entry.id, width: 393))
            let row = TranscriptRowView(frame: CGRect(
                x: 0, y: 0, width: 393, height: TranscriptRowView.height(entry: entry, width: 393, store: store)))
            row.render(entry: entry, rich: prepared) { _ in }
            let stored = ComponentSnapshots.render(row, style: .dark, margin: 16, scale: 3)
            let folder = URL(fileURLWithPath: "/private/tmp/rich-stream-renders", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #require(stored.pngData()).write(to: folder.appendingPathComponent("stored-row-99-dark.png"))

            let tree = #"{"m":"root","k":[{"c":"Badge","p":{"tone":"success"},"k":[{"t":"probes answered"}]}]}"#
            let box = try #require(await OccipitalEngine.shared.measureComponent(tree: tree, width: 361, network: .unknown))
            let badge = RichComponentViews.make(.badge(tone: .success, label: "probes answered"), box: box.size, state: box.state)
            badge.frame = CGRect(origin: .zero, size: box.size)
            let control = ComponentSnapshots.render(badge, style: .dark, margin: 16, scale: 3)
            try #require(control.pngData()).write(to: folder.appendingPathComponent("badge-control-dark.png"))
            @MainActor func greenPixels(_ image: UIImage, topPoints: CGFloat? = nil) throws -> Int {
                let cg = try #require(image.cgImage)
                let height = min(cg.height, Int((topPoints ?? image.size.height) * image.scale))
                let pixels = ComponentSnapshots.pixels(cg)
                return stride(from: 0, to: cg.width * height * 4, by: 4).filter { offset in
                    let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
                    return green > red + 10 && green > blue + 5 && green > 30 && pixels[offset + 3] > 0
                }.count
            }
            let header = try #require(RichReplyLayout.frames(segments: prepared.segments, width: 361).frames.first)
            #expect(try greenPixels(control) > 100, "the component control must show the dark success badge")
            #expect(try greenPixels(stored, topPoints: 16 + 12 + header.height) > 100,
                    "the stored row must show its inline success badge in dark appearance")
        }
    }
}
