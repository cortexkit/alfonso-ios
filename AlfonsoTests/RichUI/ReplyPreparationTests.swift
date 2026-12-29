import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    /// Nested in the serialized engine suite because preparation measures
    /// through the shared engine, and the replay of the language library's
    /// recorded call samples (EngineVectorTests) needs the fixed metrics in
    /// place. Every test restores them, the way the component tests do.
    @Suite("Rich reply rows")
    @MainActor
    struct ReplyPreparationTests {
        /// A realistic agent reply: inline badges, a callout with Markdown
        /// children and link cards between paragraphs.
        static let source = """
            The nightly run finished with one failure. <Badge tone="danger">1 failed</Badge> <Badge tone="success">17 passed</Badge>

            <Callout tone="warning" title="testPaging failed">
            The second page came back empty after its cursor expired. The fix is in `PageLoader.swift`: the cursor is now refreshed before the request.
            </Callout>

            The folders taking the most space:

            <LinkCard href="https://example.com/storage" title="Storage report" description="Caches account for 5 GB; work files account for 2 GB." />

            The café menu you asked about:

            <LinkCard href="https://limankahvesi.example/menu" title="Liman Kahvesi menu" description="Breakfast until noon, Turkish coffee, and the ferry-pier terrace in summer." />
            """

        static func digest() throws -> String {
            try #require(PushAppDelegate.richUIVersion?.catalog.digest)
        }

        /// A tagless report fixture: a paragraph, bullets starting with
        /// bold labels, and a closing paragraph. Shaped like the chat
        /// replies whose list items carry inline content directly.
        static let plainReport = """
I recorded TAMARISK's full set on the paired simulator: 50 files with checksums. One of its two fixes holds, and one doesn't show yet:

- **Live text works.** I sent a message to the Thalamus-hosted test head while a live watch was open. The watch carried the reply's reasoning and text as it was written, then a clean end, and stayed open until my recorder closed it.
- **The message id isn't echoed yet.** The send's receipt returned the id the phone minted. But the stored message on the newest page doesn't carry it, and neither does the refresh notice. Without it, the phone can't match its sent bubble to the stored message on these heads. I've sent TAMARISK the exact message and fields so it can check.

Claims and session details answered as expected. The switch build still needs that echo before it relies on Thalamus for these heads.
"""

        /// A tagged report fixture, with badges, a callout and link cards.
        static let taggedReport = """
The rich reply rows worker committed and delivered. It covers:
- **Rich rows:** a reply stamped with the tag language is prepared off the main thread, its height worked out before the row appears, and drawn with badges, callouts and link cards.
- **Fallback:** any reply that misses its time budget or fails falls back to today's Markdown.
- **Debug switch:** a switch in debug builds treats every reply as tagged, so I can test before runners stamp replies.

The linked reports still need a check. A single reply draws correctly, but the worker hasn't checked a chat with several links yet.

From the code I found one real problem to send back. The stamp isn't saved with the chat's on-device copy. A reopened chat would first draw these replies as plain Markdown, then redraw them as rich rows when the computer answers, which changes their height and jumps the chat.

The build is installing on the paired simulator now. Below is a test reply with tags, so I can open my own chat there with the switch on and see the rows drawn for real. On your phone it shows as plain text.

The nightly run finished with one failure. <Badge tone="danger">1 failed</Badge> <Badge tone="success">17 passed</Badge>

<Callout tone="warning" title="testPaging failed">
The second page came back empty after its cursor expired. The fix is in `PageLoader.swift`: the cursor is now refreshed before the request.
</Callout>

The folders taking the most space:

<LinkCard href="https://example.com/storage" title="Storage report" description="Caches account for 5 GB; work files account for 2 GB." />

The café menu you asked about:

<LinkCard href="https://limankahvesi.example/menu" title="Liman Kahvesi menu" description="Breakfast until noon, Turkish coffee, and the ferry-pier terrace in summer." />
"""

        /// Ordinary Markdown shapes agent replies use, without tags.
        static let corpus: [(name: String, text: String)] = [
            ("bold-bullets", """
The check finished with two findings:

- **First:** the cursor expired on the second page, so the loader refreshes it before every request now.
- **Second:** the receipt echoes the minted id, so the bubble matches its stored turn.

Both are covered by new tests.
"""),
            ("inline-code-and-link", """
Two things to read:

- Run `PageLoader.swift` through the cursor check; see [the loader notes](https://example.com/loader-notes) for why.
- The `refresh()` call now happens before `request()`, never after.
"""),
            ("headings-and-fence", """
## What changed

The loader refreshes the cursor before the request:

```swift
cursor.refresh()
let page = try await loader.request(cursor)
```

The old code requested first and refreshed after, which expired the page.
"""),
            ("nested-list", """
The rollout has three steps:

- Point the head at the new build.
  - Confirm the version string.
  - Confirm the digest matches.
- Send a probe message and watch the reply land.

1. First the pairing check passes.
2. Then the send check passes.
"""),
            ("task-list", """
Before switching heads:

- [x] Confirm the version string.
- [ ] Send a probe message.
"""),
            ("quote", """
The runner's own words:

> The cursor expired on the second page, so refresh it first.

That matches what the trace showed.
"""),
            ("markdown-table", """
The two heaviest folders:

| Folder | Size |
|---|---|
| `~/Library/Caches` | 5 GB |
| `~/Work` | 2 GB |

Clearing the caches is safe.
"""),
        ]

        static func message(
            _ text: String = source, id: String = "msg-rich-1",
            digest: String? = nil, network: String? = "unknown"
        ) throws -> AgentTranscriptMessage {
            let resolved: String
            if let digest { resolved = digest } else { resolved = try Self.digest() }
            // A fresh recorded time: an hour-old unfinished turn draws the
            // abandonment line, which these tests do not measure.
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            return AgentTranscriptMessage(
                ordinal: 1, role: "assistant", messageID: id, text: text,
                blockSummaries: [],
                richUi: RichReplyStamp(dialect: "1.0", catalogDigest: resolved),
                network: network,
                createdAtMs: nowMs)
        }

        static func entry(
            _ text: String = source, id: String = "msg-rich-1",
            digest: String? = nil, network: String? = "unknown"
        ) throws -> AlfonChatEntry {
            .turn(try message(text, id: id, digest: digest, network: network))
        }

        static func controller(width: CGFloat) -> (
            TranscriptCollectionController, TranscriptCollectionView,
            TranscriptExactFlowLayout
        ) {
            let layout = TranscriptExactFlowLayout()
            layout.estimatedItemSize = .zero
            let collection = TranscriptCollectionView(
                frame: CGRect(x: 0, y: 0, width: width, height: 800),
                collectionViewLayout: layout)
            let controller = TranscriptCollectionController()
            collection.delegate = controller
            controller.install(on: collection)
            return (controller, collection, layout)
        }

        static func version(revision: Int = 0) -> ChatDrawVersion {
            ChatDrawVersion(number: 1 * 1_000 + revision)
        }

        /// Every non-ok execution falls back: the timeout, the closed chat
        /// and each library error status all read as "draw the Markdown
        /// row". The library is panic-free and its entries catch unwinds,
        /// so panic and internal have no live trigger; their mapping is
        /// what this pins.
        @Test func everyFailedExecutionFallsBack() {
            for status in [
                OccipitalStatus.invalidArgument, .refused, .rejected,
                .measureError, .panic, .sessionState, .internalError,
            ] {
                let execution = OccipitalExecution(
                    calls: [OccipitalCall(status: status, response: nil)])
                #expect(!RichReplyStore.isRichExecution(execution), "\(status)")
            }
            #expect(!RichReplyStore.isRichExecution(OccipitalExecution(legacy: .timeout)))
            #expect(!RichReplyStore.isRichExecution(OccipitalExecution(legacy: .closedChat)))
            #expect(RichReplyStore.isRichExecution(
                OccipitalExecution(calls: [OccipitalCall(status: .ok, response: "{}")])))
            #expect(!RichReplyStore.isRichExecution(OccipitalExecution(calls: [])))
        }

        /// A measuring error in the engine path falls back to Markdown for
        /// that turn, and the shared engine keeps its fixed metrics after.
        @Test func measureErrorFallsBackToMarkdown() async throws {
            let entry = try ReplyPreparationTestsHelpers.entry()
            let engine = OccipitalEngine.shared
            await engine.setMetricsProvider { NaNMetrics() }
            let store = RichReplyStore()
            let settled = await store.prepare([entry], width: 393)
            await engine.setMetricsProvider { OccipitalFixedMetrics() }
            #expect(settled == [entry.id])
            #expect(store.isLegacy(entry))
            let markdown = TranscriptRowView.height(entry: entry, width: 393)
            #expect(TranscriptRowView.height(entry: entry, width: 393, store: store) == markdown)
        }

        private struct NaNMetrics: OccipitalMetricsProvider {
            func lineHeight(style: OccipitalTextStyle) -> Double { .nan }
            func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double { .nan }
            func width(text: String, style: OccipitalTextStyle) -> Double { .nan }
        }

        /// A preparation past the time budget falls back to the Markdown
        /// row for that turn, and stays there for the rest of the session:
        /// preparing again after the workers recover does not revive it.
        @Test func budgetMissFallsBackAndStaysDown() async throws {
            let store = RichReplyStore()
            let first = try ReplyPreparationTestsHelpers.entry(id: "msg-rich-budget-1")
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([first], width: 393)
            }
            #expect(store.prepared(
                for: Self.firstTurn(first), entryID: first.id, width: 393) != nil)

            let occupancy = Occupancy()
            let one = Task { await OccipitalEngine.shared.exerciseWorker { occupancy.block() } }
            let two = Task { await OccipitalEngine.shared.exerciseWorker { occupancy.block() } }
            let limit = ContinuousClock.now.advanced(by: .seconds(30))
            while occupancy.snapshot() < 2 && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(occupancy.snapshot() == 2)
            let late = try ReplyPreparationTestsHelpers.entry(id: "msg-rich-budget-2")
            _ = await store.prepare([late], width: 393)
            _ = await one.value
            _ = await two.value
            #expect(store.isLegacy(late))
            #expect(store.prepared(
                for: Self.firstTurn(late), entryID: late.id, width: 393) == nil)
            let markdown = TranscriptRowView.height(entry: late, width: 393)
            #expect(TranscriptRowView.height(entry: late, width: 393, store: store) == markdown)

            // Preparing again after the workers recover does not revive
            // it: the turn rests on its fallback for the rest of this
            // chat session.
            occupancy.release.signal()
            occupancy.release.signal()
            _ = await store.prepare([late], width: 393)
            #expect(store.isLegacy(late))
        }

        private static func firstTurn(_ entry: AlfonChatEntry) -> AgentTranscriptMessage {
            guard case let .turn(message) = entry else { fatalError("not a turn") }
            return message
        }

        private final class Occupancy: @unchecked Sendable {
            private let lock = NSLock()
            private var starts = 0
            let release = DispatchSemaphore(value: 0)

            func block() {
                lock.lock()
                starts += 1
                lock.unlock()
                release.wait()
            }

            func snapshot() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return starts
            }
        }

        /// The row's height is prepared before the snapshot applies: after
        /// preparing and updating, the layout asks for exactly the prepared
        /// height.
        @Test func heightIsPreparedBeforeTheSnapshotApplies() async throws {
            let width: CGFloat = 393
            let (controller, collection, layout) = ReplyPreparationTestsHelpers.controller(width: width)
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([entry], width: width)
            }
            let prepared = try #require(controller.richPrepared(for: entry, width: width))
            controller.update(
                entries: [entry], version: Self.version(),
                topInset: 0, bottomInset: 0,
                scrollToNewestRequest: 0)
            let size = controller.collectionView(
                collection, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0))
            // The row pads its one body with its outer padding, so the
            // committed height is the prepared body plus that padding.
            #expect(size.height == prepared.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry))
            #expect(size.height == TranscriptRowView.height(entry: entry, width: width, store: controller.richReplies))
        }

        /// A chat that opens measures its rows before all of its replies have their layout. Here the Markdown body shows the tags of
        /// every badge in many lines, the layout has its badges in one or two, and the row ends where its words end.
        @Test(arguments: [false, true])
        func aReplyMeasuredBeforeItsLayoutIsMeasuredAgain(whileTheChatOpens: Bool) async throws {
            let width: CGFloat = 393
            let (controller, collection, layout) = ReplyPreparationTestsHelpers.controller(width: width)
            let entry = try ReplyPreparationTestsHelpers.entry(
                (1...10).map { "<Badge tone=\"success\">\($0)</Badge>" }.joined(separator: " "))
            let asMarkdown = TranscriptRowView.height(entry: entry, width: width)
            func update(_ revision: Int) {
                controller.update(entries: [entry], version: Self.version(revision: revision), topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
            }
            func rowHeight() -> CGFloat {
                controller.collectionView(collection, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0)).height
            }
            if !whileTheChatOpens {
                update(0)
                #expect(rowHeight() == ceil(asMarkdown))
            }
            try await ComponentSamples.withRichMetrics {
                if whileTheChatOpens {
                    await controller.prepareHeightsGradually(for: [entry], width: width)
                } else {
                    _ = await controller.prepareRichRows([entry], width: width)
                }
            }
            update(1)
            let prepared = try #require(controller.richPrepared(for: entry, width: width))
            #expect(rowHeight() == ceil(prepared.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry)))
            #expect(rowHeight() < asMarkdown / 2)
        }

        /// A reply in a bubble is prepared at the bubble's narrower text width,
        /// and its height comes from that preparation: the one its row draws.
        @Test func aBubbledReplyIsMeasuredFromThePreparationItDraws() async throws {
            let width: CGFloat = 402
            let (controller, _, _) = ReplyPreparationTestsHelpers.controller(width: width)
            guard case .turn(var message) = try ReplyPreparationTestsHelpers.entry() else { Issue.record("expected a turn"); return }
            message.drawsReplyBubble = true
            let entry = AlfonChatEntry.turn(message)
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([entry], width: ChatReplyBubble.preparationWidth(width))
            }
            let drawn = try #require(controller.richPrepared(for: entry, width: width))
            #expect(drawn.width == ChatReplyBubble.preparationWidth(width))
            let promised = TranscriptRowView.height(entry: entry, width: width, store: controller.richReplies)
            #expect(promised == drawn.height + 12 + ChatReplyBubble.vertical * 2)
        }

        /// A turn the store won't prepare draws as Markdown, so it measures as
        /// Markdown, even when a preparation of the same words is still held
        /// under its id at another width (one remains when the words streamed
        /// in live under the same id before the stored turn arrived). Measuring
        /// from that one made the row shorter than the words it drew, so they
        /// ran past the bubble's bottom.
        @Test func aTurnThatStaysMarkdownIgnoresAnotherWidthsPreparation() async throws {
            let width: CGFloat = 402
            let (controller, _, _) = ReplyPreparationTestsHelpers.controller(width: width)
            let stamped = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([stamped], width: width)
            }
            #expect(controller.richPrepared(for: stamped, width: width) != nil)
            guard case .turn(var message) = stamped else { Issue.record("expected a turn"); return }
            message.richUi = nil
            message.drawsReplyBubble = true
            let entry = AlfonChatEntry.turn(message)
            #expect(controller.richPrepared(for: entry, width: width) == nil)
            let markdown = TranscriptRowView.height(entry: entry, width: width)
            #expect(TranscriptRowView.height(entry: entry, width: width, store: controller.richReplies) == markdown)
        }

        /// A preparation can settle for a row the next snapshot no longer
        /// holds: the chat moved to another agent, a filter hid the row, or
        /// the stored turn replaced it under another id. Asking the snapshot
        /// to reconfigure that missing row raised UIKit's inconsistency
        /// exception and ended the app (TestFlight 386 crash report, after
        /// answering an ask and moving to another agent).
        @Test func aSettledReplyWhoseRowIsGoneIsNotReconfigured() async throws {
            let width: CGFloat = 393
            let (controller, collection, _) = ReplyPreparationTestsHelpers.controller(width: width)
            let gone = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([gone], width: width)
            }
            let remaining = try ReplyPreparationTestsHelpers.entry("Another reply.", id: "msg-rich-2")
            controller.update(
                entries: [remaining], version: Self.version(),
                topInset: 0, bottomInset: 0,
                scrollToNewestRequest: 0)
            #expect(collection.numberOfItems(inSection: 0) == 1)
        }

        /// A laid-out rich row draws at its committed height, and applying
        /// the same snapshot again changes nothing.
        @Test func laidOutHeightEqualsTheCommittedOne() async throws {
            let width: CGFloat = 393
            let (controller, collection, layout) = ReplyPreparationTestsHelpers.controller(width: width)
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([entry], width: width)
            }
            let prepared = try #require(controller.richPrepared(for: entry, width: width))
            controller.update(
                entries: [entry], version: Self.version(),
                topInset: 0, bottomInset: 0,
                scrollToNewestRequest: 0)
            let promised = TranscriptRowView.height(entry: entry, width: width, store: controller.richReplies)
            #expect(promised == prepared.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry))
            let row = TranscriptRowView(frame: .zero)
            row.render(entry: entry, rich: controller.richPrepared(for: entry, width: width)) { _ in }
            row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
            row.layoutIfNeeded()
            let drawn = row.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(promised - drawn) < 0.5, "promised \(promised), drew \(drawn)")
            controller.update(
                entries: [entry], version: Self.version(revision: 1),
                topInset: 0, bottomInset: 0,
                scrollToNewestRequest: 0)
            let again = controller.collectionView(
                collection, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0))
            #expect(again.height == promised)
        }

        /// The height cache key carries the catalog key and the width: the
        /// same turn at two widths prepares twice with different keys, and
        /// the key names the catalog the row was measured under.
        @Test func cacheKeyCarriesTheCatalogKeyAndTheWidth() async throws {
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: 393)
                _ = await store.prepare([entry], width: 320)
            }
            let digest = try ReplyPreparationTestsHelpers.digest()
            let wide = try #require(store.prepared(
                for: Self.firstTurn(entry), entryID: entry.id, width: 393))
            let narrow = try #require(store.prepared(
                for: Self.firstTurn(entry), entryID: entry.id, width: 320))
            #expect(wide.cacheKey != narrow.cacheKey)
            #expect(wide.cacheKey.contains(digest), "\(wide.cacheKey)")
            // The widths the library measured under: the row width less the
            // row's own margins on both sides.
            #expect(wide.cacheKey.contains("361"), "\(wide.cacheKey)")
            #expect(narrow.cacheKey.contains("288"), "\(narrow.cacheKey)")
            #expect(wide.height != narrow.height)
            // Preparing again at a prepared width measures nothing new.
            var keys: String?
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: 393)
                keys = store.prepared(
                    for: Self.firstTurn(entry), entryID: entry.id, width: 393)?.cacheKey
            }
            #expect(keys == wide.cacheKey)
        }

        /// Reply fixtures shaped like real chat replies: a paragraph, a
        /// bullet list whose items start with bold labels, and a paragraph
        /// with no tags at all — and the same kind of prose followed by
        /// tags. List items carry their inline content directly, not
        /// wrapped in a paragraph, so both shapes must prepare as rich.
        @Test func realWorldProsePreparesAsRich() async throws {
            for (index, text) in [Self.plainReport, Self.taggedReport].enumerated() {
                let store = RichReplyStore()
                let entry = try ReplyPreparationTestsHelpers.entry(text, id: "msg-rich-real-\(index)")
                try await ComponentSamples.withRichMetrics {
                    _ = await store.prepare([entry], width: 393)
                }
                let prepared = try #require(store.prepared(
                    for: Self.firstTurn(entry), entryID: entry.id, width: 393))
                #expect(!store.isLegacy(entry))
                // The tagless report is one prose section; the tagged one
                // also carries component blocks.
                if index == 0 {
                    #expect(prepared.segments.count == 1)
                } else {
                    #expect(prepared.segments.count > 1)
                }
            }
        }

        /// Lines that a Fonso wrote below each other stay below each other, in the reply and in what VoiceOver and Copy get from it.
        @Test func aWrittenLineBreakStaysOne() async throws {
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry("1\n2\n3\n\n- top\n  bottom\n\n> first\n> second", id: "msg-rich-lines")
            try await ComponentSamples.withRichMetrics { _ = await store.prepare([entry], width: 393) }
            let prepared = try #require(store.prepared(for: Self.firstTurn(entry), entryID: entry.id, width: 393))
            let drawn = prepared.segments.compactMap { segment -> String? in
                guard case let .prose(section) = segment else { return nil }
                return section.parts.compactMap { if case let .text(text) = $0 { text.string.string } else { nil } }.joined(separator: "\n")
            }.joined(separator: "\n").replacing("\u{2028}", with: "\n")
            for lines in ["1\n2\n3", "top\nbottom", "first\nsecond"] {
                #expect(drawn.contains(lines), "\(drawn)")
            }
        }

        /// Ordinary Markdown agent replies, each of which must prepare as
        /// rich: a refusal on any of these fails the test, so rich
        /// preparation keeps working for exactly the replies it exists for.
        @Test func corpusOfOrdinaryMarkdownPreparesAsRich() async throws {
            for (name, text) in Self.corpus {
                let store = RichReplyStore()
                let entry = try ReplyPreparationTestsHelpers.entry(text, id: "msg-rich-corpus-" + name)
                try await ComponentSamples.withRichMetrics {
                    _ = await store.prepare([entry], width: 393)
                }
                #expect(store.prepared(
                    for: Self.firstTurn(entry), entryID: entry.id, width: 393) != nil, "\(name)")
                #expect(!store.isLegacy(entry), "\(name)")
            }
        }

        /// A chat that was left keeps its replies' stamps. Opened again
        /// without the computer, it draws them with their components at once:
        /// Markdown first would have another height, and the chat would jump.
        @Test func aReopenedChatDrawsItsRichRepliesAtOnce() async throws {
            let digest = try ReplyPreparationTestsHelpers.digest()
            let conversation: [ChatListSample] = [
                .person("What did the nightly run find?", message: 1),
                .passage(ReplyPreparationTestsHelpers.source, message: 2, richUi: ["dialect": "1.0", "catalogDigest": digest]),
                .chat(isWorking: false),
            ]
            let copies = ChatListCopies.scratch
            let session = UUID().uuidString
            try await ComponentSamples.withRichMetrics {
                @MainActor func rich(_ screen: ChatScreenSupport.Screen) -> RichReplyPrepared? {
                    guard let row = screen.controller.drawnRows.first(where: { $0.id == "e:passage:m2#0" }) else { return nil }
                    return screen.controller.collectionController.richPrepared(
                        for: row, width: screen.controller.collectionView.bounds.width)
                }
                let first = try ChatScreenSupport.makeScreen(
                    client: ChatListComputer(conversation), session: session, copies: copies)
                try #require(await ChatScreenSupport.eventually { rich(first) != nil })
                let height = try #require(rich(first)).height
                first.window.isHidden = true
                first.window.rootViewController = nil
                await first.controller.list.close()

                let silent = ChatListComputer(conversation)
                silent.refuse("runner_unavailable")
                // The copy is written when the chat is closed, a moment later.
                try #require(await Self.isKept(session, of: silent, in: copies))
                let second = try ChatScreenSupport.makeScreen(client: silent, session: session, copies: copies)
                defer { second.window.isHidden = true }
                var withoutComponents = 0
                second.controller.onTranscriptRedrawForTesting = {
                    if !second.controller.drawnRows.isEmpty, rich(second) == nil { withoutComponents += 1 }
                }
                try #require(await ChatScreenSupport.eventually { !second.controller.drawnRows.isEmpty })
                #expect(withoutComponents == 0)
                #expect(rich(second)?.height == height)
                #expect(rich(second)?.plainTextOnly == false)
            }
        }

        private static func isKept(_ session: String, of computer: ChatListComputer, in copies: ChatListCopies) async -> Bool {
            let key = ChatListCopies.Key(computer: computer.computerID, harness: ConversationHarness.chat, session: session)
            for _ in 0..<400 {
                if await copies.has(key) { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return false
        }

        /// Overlapping refreshes share one preparation: the engine calls run
        /// once per (turn, words, width) however many refreshes overlap
        /// while the first preparation is still running.
        @Test func concurrentPreparesShareOneEnginePreparation() async throws {
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry(ReplyPreparationTestsHelpers.source, id: "msg-rich-shared")
            try await ComponentSamples.withRichMetrics {
                async let first = store.prepare([entry], width: 393)
                async let second = store.prepare([entry], width: 393)
                let (a, b) = await (first, second)
                #expect(a == [entry.id] && b == [entry.id])
            }
            #expect(store.startedTaskCount == 1)
            #expect(!store.isLegacy(entry))
            #expect(store.prepared(
                for: Self.firstTurn(entry), entryID: entry.id, width: 393) != nil)
        }

        /// A reused cell lays out its rebuilt content while the content
        /// view still has the previous entry's size; that passing state
        /// must never trip the wire. Scrolls rich and plain rows of
        /// different heights through one window-mounted list so cells are
        /// reused across entries, and asserts the wire stays quiet.
        @Test func reusedCellsAcrossHeightsNeverTrip() async throws {
            var trips: [String] = []
            RichReplyTripwire.onTrip = { trips.append($0) }
            defer { RichReplyTripwire.onTrip = nil }
            let width: CGFloat = 393
            let (controller, collection, layout) = ReplyPreparationTestsHelpers.controller(width: width)
            guard let scene = await UIApplication.shared.connectedScenes.first as? UIWindowScene else {
                Issue.record("no window scene to mount in")
                return
            }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            defer { window.resignKey() }
            let tall = String(repeating: "A long plain reply that wraps many lines. ", count: 40)
            func plain(_ text: String, id: String, at ms: Int64) -> AlfonChatEntry {
                .turn(AgentTranscriptMessage(
                    ordinal: 1, role: "assistant", messageID: id, text: text,
                    blockSummaries: [], createdAtMs: ms))
            }
            var entries: [AlfonChatEntry] = []
            for index in 0..<4 {
                entries.append(plain(tall, id: "msg-plain-tall-\(index)", at: 1_790_000_000_000 + Int64(index)))
                entries.append(try ReplyPreparationTestsHelpers.entry(ReplyPreparationTestsHelpers.source, id: "msg-rich-reuse-\(index)"))
                entries.append(plain("Short. \(index)", id: "msg-plain-short-\(index)", at: 1_790_000_100_000 + Int64(index)))
            }
            _ = await controller.richReplies.prepare(entries, width: width)
            window.addSubview(collection)
            collection.sticksToBottom = false
            controller.update(
                entries: entries, version: Self.version(),
                topInset: 0, bottomInset: 0,
                scrollToNewestRequest: 0)
            collection.layoutIfNeeded()
            for _ in 0..<3 {
                collection.contentOffset = CGPoint(x: 0, y: max(collection.contentSize.height - collection.bounds.height, 0))
                collection.layoutIfNeeded()
                collection.contentOffset = .zero
                collection.layoutIfNeeded()
            }
            #expect(trips.isEmpty, "\(trips)")
            collection.removeFromSuperview()
        }

        /// A body whose content disagrees with its committed height trips:
        /// the same tampered model that the reuse test would wave through
        /// on frames alone is caught against its own number.
        @Test func wrongPreparedHeightTrips() async throws {
            var trips: [String] = []
            RichReplyTripwire.onTrip = { trips.append($0) }
            defer { RichReplyTripwire.onTrip = nil }
            let width: CGFloat = 393
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: width)
            }
            guard case let .turn(message) = entry,
                  let prepared = store.prepared(
                      for: message, entryID: entry.id, width: width)
            else {
                Issue.record("no preparation to tamper with")
                return
            }
            let tampered = RichReplyPrepared(
                entryID: prepared.entryID, sourceText: prepared.sourceText, width: prepared.width,
                cacheKey: prepared.cacheKey, segments: prepared.segments, height: prepared.height - 60)
            guard let scene = await UIApplication.shared.connectedScenes.first as? UIWindowScene else {
                Issue.record("no window scene to mount in")
                return
            }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            defer { window.resignKey() }
            let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: width, height: tampered.height + 12))
            cell.render(entry: entry, rich: tampered) { _ in }
            window.addSubview(cell)
            cell.layoutIfNeeded()
            #expect(trips.count == 1, "\(trips)")
            cell.removeFromSuperview()
        }

        @Test func servedCurrentCatalogReplyDrawsAllFourComponentsAtTheMeasuredHeight() async throws {
            let url = TestFolders.fixtures
                .appendingPathComponent("phone-reader-head-rich-v3/01-newest-page.json")
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            let page = AgentTranscriptDecoder.decode(result)
            let message = try #require(page.messages.first { $0.role == "assistant" })
            #expect(message.richUi?.catalogDigest == (try ReplyPreparationTestsHelpers.digest()))

            let width: CGFloat = 402
            let entry = AlfonChatEntry.turn(message)
            let store = RichReplyStore()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: width)
            }
            let prepared = try #require(store.prepared(for: message, entryID: entry.id, width: width))
            #expect(!prepared.plainTextOnly)
            let measured = TranscriptRowView.height(entry: entry, width: width, store: store)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: measured))
            row.render(entry: entry, rich: prepared) { _ in }
            row.layoutIfNeeded()
            let descendants = MentionRenderTestsHelpers.descendants(row)
            let body = try #require(descendants.compactMap { $0 as? RichReplyBodyView }.first)
            let textViews = descendants.compactMap { $0 as? SelectableMarkdownTextView }
            let badgeLine = try #require(textViews.first { $0.textStorage.string.contains("The nightly backup finished.") })
            let badgeRange = (badgeLine.textStorage.string as NSString).range(of: "\u{FFFC}")
            try #require(badgeRange.location != NSNotFound)
            let badge = try #require(badgeLine.textStorage.attribute(.attachment, at: badgeRange.location,
                effectiveRange: nil) as? NSTextAttachment)
            #expect(badge.image != nil)
            #expect(body.accessibilityLabel?.contains("[3 of 3 copied]") == true)

            let styledLine = try #require(textViews.first { $0.textStorage.string.contains("Sizes come from the copy run") })
            let styledRange = (styledLine.textStorage.string as NSString).range(of: "Sizes come from the copy run")
            let styledColor = try #require(styledLine.textStorage.attribute(.foregroundColor,
                at: styledRange.location, effectiveRange: nil) as? UIColor)
            #expect(styledColor.resolvedColor(with: styledLine.traitCollection)
                .isEqual(RichTone.muted.ink.resolvedColor(with: styledLine.traitCollection)))

            let callout = try #require(descendants.compactMap { $0 as? RichCalloutView }.first)
            #expect(callout.component == .callout(tone: .warning, title: "One folder was slow", description: nil))
            let link = try #require(descendants.compactMap { $0 as? RichLinkCardView }.first)
            #expect(link.component == .linkCard(href: "https://example.com/backups/nightly", title: "Nightly backup report", description: nil))
            #expect(abs(body.laidOutContentHeight - prepared.height) < 0.5)
            let drawn = row.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(drawn - measured) < 0.5)
            await store.close()
        }

        @Test func servedUnknownCatalogReplyUsesMeasuredMarkdownAndCopiesItsWords() async throws {
            let url = TestFolders.fixtures
                .appendingPathComponent("phone-reader-head-rich-v4/01-newest-page.json")
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            let rows = try #require(result["messages"] as? [[String: Any]])
            let served = try #require(rows.first { $0["messageId"] as? String == "m2" })
            let message = try #require(AgentTranscriptDecoder.message(from: served))
            let stamp = try #require(message.richUi)
            #expect(stamp.catalogDigest == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
            #expect(stamp.catalogDigest != (try ReplyPreparationTestsHelpers.digest()))
            #expect(message.text.contains("<Badge"))

            let width: CGFloat = 402
            let entry = AlfonChatEntry.turn(message)
            let (controller, collection, layout) = ReplyPreparationTestsHelpers.controller(width: width)
            try await ComponentSamples.withRichMetrics {
                _ = await controller.richReplies.prepare([entry], width: width)
            }
            let prepared = try #require(controller.richPrepared(for: entry, width: width))
            #expect(prepared.plainTextOnly && prepared.height > 0)
            let promised = TranscriptRowView.height(entry: entry, width: width, store: controller.richReplies)
            controller.update(entries: [entry], version: Self.version(),
                              topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
            let itemSize = controller.collectionView(collection, layout: layout,
                sizeForItemAt: IndexPath(item: 0, section: 0))
            #expect(itemSize.height == promised)
            #expect(promised == ceil(prepared.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry)))

            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            row.render(entry: entry, rich: prepared) { _ in }
            row.layoutIfNeeded()
            let descendants = MentionRenderTestsHelpers.descendants(row)
            let rich = try #require(descendants.compactMap { $0 as? RichReplyBodyView }.first)
            #expect(abs(rich.laidOutContentHeight - prepared.height) < 0.5)
            let drawn = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(drawn - promised) < 0.5)

            let markdown = try #require(descendants.compactMap { $0 as? AgentTurnBodyView }.first)
            let textViews = MentionRenderTestsHelpers.descendants(markdown).compactMap { $0 as? SelectableMarkdownTextView }
            let text = try #require(textViews.first?.attributedText)
            func range(_ phrase: String, in text: NSAttributedString) throws -> NSRange {
                let result = (text.string as NSString).range(of: phrase)
                try #require(result.location != NSNotFound)
                return result
            }
            let bold = try range("nightly backup", in: text)
            let boldFont = text.attribute(.font, at: bold.location, effectiveRange: nil) as? UIFont
            #expect(boldFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
            #expect(text.string.contains("The nightly backup finished. 3 of 3 copied"))
            #expect(!text.string.contains("\u{FFFC}"))
            for item in ["Photos took 14 min, twice as long as last week.", "Documents and mail were quick."] {
                let line = try range(item, in: text)
                let style = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
                #expect(style.map { $0.headIndent > 0 } == true)
            }
            let inline = try range("14 min", in: text)
            let inlineFont = try #require(text.attribute(.font, at: inline.location, effectiveRange: nil) as? UIFont)
            #expect(MarkdownInlineCodeStyle.isMonospaced(inlineFont))
            let table = try #require(descendants.compactMap { $0 as? AgentTableBlockScrollView }.first)
            let cells = MentionRenderTestsHelpers.descendants(table).compactMap { $0 as? UILabel }
            #expect(cells.compactMap(\.text) == ["Folder", "Time", "Photos", "14 min", "Mail", "2 min"])
            let cellY = cells.map { $0.convert($0.bounds, to: table).midY }
            try #require(cellY.count == 6)
            #expect(cellY[0] == cellY[1] && cellY[2] == cellY[3] && cellY[4] == cellY[5])
            #expect(cellY[0] < cellY[2] && cellY[2] < cellY[4])
            let end = try #require(textViews.last?.attributedText)
            let link = try range("the backup report", in: end)
            #expect(end.attribute(.link, at: link.location, effectiveRange: nil) as? URL
                == URL(string: "https://example.com/backups/nightly"))

            let code = try #require(descendants.compactMap { $0 as? AgentCodeBlockScrollView }.first)
            let codeLines = MentionRenderTestsHelpers.descendants(code).compactMap { ($0 as? UILabel)?.text }
            #expect(codeLines == ["folder\tminutes\nphotos\t14"])

            let pasteboard = UIPasteboard.withUniqueName()
            defer { UIPasteboard.remove(withName: pasteboard.name) }
            var copied: [String] = []
            for view in textViews {
                view.copyDestination = TextCopyDestination(pasteboard: pasteboard)
                view.selectedRange = NSRange(location: 0, length: view.textStorage.length)
                view.copy(nil)
                let words = try #require(pasteboard.string)
                #expect(words == view.text)
                copied.append(words)
            }
            table.copyDestination = TextCopyDestination(pasteboard: pasteboard)
            table.copyTable()
            let copiedTable = try #require(pasteboard.string)
            let copiedRows = copiedTable.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            try #require(copiedRows.count == 4)
            #expect(copiedRows[0] == ["Folder", "Time"])
            #expect(Array(copiedRows.suffix(2)) == [["Photos", "14", "min"], ["Mail", "2", "min"]])
            let copiedWords = (copied + [copiedTable]).joined(separator: "\n")
            #expect(copiedWords.contains("3 of 3 copied"))
            for source in ["<", ">", "**", "- Photos", "[the backup report]", "`", "|"] {
                #expect(!copiedWords.contains(source))
            }
            await controller.richReplies.close()
        }

        /// A prepared row reads as one text: the reply's words with each
        /// component in its text form, the same words the Markdown row it
        /// replaces would have read.
        @Test func richRowExposesItsWordsToAccessibility() async throws {
            let width: CGFloat = 393
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: width)
            }
            guard case let .turn(message) = entry,
                  let prepared = store.prepared(
                      for: message, entryID: entry.id, width: width)
            else {
                Issue.record("no preparation to read")
                return
            }
            let promised = TranscriptRowView.height(entry: entry, width: width, store: store)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            row.render(entry: entry, rich: prepared) { _ in }
            row.layoutIfNeeded()
            func bodies(in view: UIView) -> [RichReplyBodyView] {
                var found: [RichReplyBodyView] = []
                if let body = view as? RichReplyBodyView { found.append(body) }
                return found + view.subviews.flatMap(bodies(in:))
            }
            let body = try #require(bodies(in: row).first)
            #expect(body.isAccessibilityElement)
            let label = try #require(body.accessibilityLabel)
            #expect(label.contains("The nightly run finished with one failure."))
            #expect(label.contains("[1 failed]"))
            #expect(label.contains("[17 passed]"))
            #expect(label.contains("testPaging failed"))
            #expect(label.contains("PageLoader.swift"))
            #expect(label.contains("Storage report"))
            #expect(label.contains("Liman Kahvesi menu"))
            func accessible(in view: UIView) -> [UIView] {
                view.subviews.flatMap { sub in
                    (sub.isAccessibilityElement ? [sub] : []) + accessible(in: sub)
                }
            }
            #expect(accessible(in: body).isEmpty)
        }

        /// A realistic chat stretch at 393 pt, in light and dark: a user
        /// question, the rich reply, and a Markdown follow-up, written as
        /// images for a person to review.
        @Test func writesChatStretchRenders() async throws {
            let width: CGFloat = 393
            let store = RichReplyStore()
            let entry = try ReplyPreparationTestsHelpers.entry()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: width)
            }
            let prepared = try #require(store.prepared(
                for: Self.firstTurn(entry), entryID: entry.id, width: width))
            let promised = TranscriptRowView.height(entry: entry, width: width, store: store)
            // The row pads its one body with its outer padding, so the
            // committed height is the prepared body plus that padding.
            #expect(promised == prepared.height + 2 * TranscriptRowView.outerVerticalPadding(for: entry))

            let folder = URL(fileURLWithPath: "/private/tmp/rich-ui-rows", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for style in [UIUserInterfaceStyle.light, .dark] {
                // Fresh times, so no abandonment line intrudes on the review.
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let asked = AgentTranscriptMessage(
                    ordinal: 0, role: "user", messageID: "msg-rich-q",
                    text: "What did the nightly run find, and what is taking the space?",
                    blockSummaries: [], createdAtMs: nowMs)
                let followUp = AgentTranscriptMessage(
                    ordinal: 2, role: "assistant", messageID: "msg-rich-follow",
                    text: "Clearing the caches is safe; leave `~/Work` alone.",
                    blockSummaries: [], createdAtMs: nowMs)
                let rows: [(AlfonChatEntry, RichReplyPrepared?)] = [
                    (.turn(asked), nil), (entry, prepared), (.turn(followUp), nil),
                ]
                // Each row renders on its own, exactly as the laid-out row
                // test draws it, and the images stack into the stretch: a
                // column assembled first snapshots its component views
                // blank, an artifact of snapshotting a hierarchy that has
                // never committed, which never happens on screen.
                var images: [[UIImage]] = []
                for (rowEntry, rich) in rows {
                    let height = TranscriptRowView.height(entry: rowEntry, width: width, store: store)
                    let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
                    row.render(entry: rowEntry, rich: rich) { _ in }
                    row.layoutIfNeeded()
                    images.append([ComponentSnapshots.render(row, style: style, margin: 16, scale: 3)])
                }
                let image = ComponentSnapshots.grid(images, scale: 3)
                let name = style == .light ? "chat-stretch-light" : "chat-stretch-dark"
                try image.pngData()?.write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }
}

extension EngineTests.ReplyPreparationTests {
    @Test func richProseUsesTheReplyBaselineRhythmAfterRestyling() async throws {
        func block(_ kind: String, _ text: String) -> RichJSON {
            .object([("m", .string(kind)), ("k", .array([.object([("t", .string(text))])]))])
        }
        let blocks: [RichJSON] = [
            block("p", ReplySpacingTestLayout.introduction),
            block("p", "From the screenshot:"),
            .object([("m", .string("list")), ("k", .array([
                block("li", "First item"),
                block("li", ReplySpacingTestLayout.wrappingItem),
                block("li", "Last item"),
            ]))]),
            block("h", "Next steps"),
            block("p", "The closing paragraph gives the reader a place to continue."),
        ]
        let part = try #require(await RichProseBuilder.textPart(
            blocks, width: 393, citationBase: 1, measure: { _ in nil }))
        let view = SelectableMarkdownTextView()
        view.setLinkedText(part.string)
        try ReplySpacingTestLayout.assertPitches(in: view, width: 393)
        #expect(ceil(view.sizeThatFits(CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude)).height) == part.height)
        let original = ReplySpacingTestLayout.baselines(in: view, width: 393)
        view.setLinkedText(try #require(RichProseBuilder.restring(part)))
        #expect(ReplySpacingTestLayout.baselines(in: view, width: 393) == original)
        #expect(ceil(view.sizeThatFits(CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude)).height) == part.height)
    }
}
