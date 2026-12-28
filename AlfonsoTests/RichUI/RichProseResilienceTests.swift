import Foundation
import MermaidKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    @Suite("Rich prose resilience")
    @MainActor
    struct RichProseResilienceTests {
        static let threeBadges = "<Badge>one</Badge> <Badge>two</Badge> <Badge>three</Badge>"

        static let mixedReply = """
            The sample service is ready.

            Status: <Badge tone="success">healthy</Badge> on build `abc123` <Badge tone="info">protocol 1</Badge>, with <Badge tone="success">3 workers</Badge> and <Badge tone="warning">1 question</Badge>.

            <Styled>These figures come from the latest check.</Styled>

            <Callout tone="warning" title="Next step">
            Choose **message delivery** or **staging** before continuing.
            </Callout>

            <Chart kind="bar" data={[{check: "Build", seconds: 15}, {check: "Queue", seconds: 2}, {check: "Session", seconds: 4}]} x="check" y="seconds" />

            <Callout tone="info" title="Available tools">
            `reduce` <Badge tone="success">works</Badge> · `expand` by message <Badge tone="success">works</Badge> · `expand` by tag <Badge tone="warning">check index</Badge> · notes <Badge tone="danger">outdated</Badge>
            </Callout>

            <LinkCard href="https://example.com/service" title="Sample service" description="The service repository" />

            The check is complete.
            """

        static func prepare(_ source: String, width: CGFloat = 393) async throws -> RichReplyPrepared {
            let store = RichReplyStore()
            let message = try ReplyPreparationTestsHelpers.message(source, id: UUID().uuidString)
            let entry = AlfonChatEntry.turn(message)
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([entry], width: width)
            }
            #expect(!store.isLegacy(entry))
            return try #require(store.prepared(for: message, entryID: entry.id, width: width))
        }

        @Test func onlyTheTaggedFenceSelectsMermaidEvenWithIdenticalCode() async throws {
            let prepared = try await RichProseResilienceTestsHelpers.prepare("""
                ```mermaid title
                flowchart LR
                A --> B
                ```
                ```mermaid-js
                flowchart LR
                A --> B
                ```
                """)
            try #require(prepared.segments.count == 1)
            guard case let .prose(section) = prepared.segments[0] else {
                Issue.record("Expected one prose segment with two fences")
                return
            }
            try #require(section.parts.count == 2)
            guard case let .mermaid(tagged) = section.parts[0], case let .code(plain, _) = section.parts[1] else {
                Issue.record("Only the first block has the Mermaid language tag")
                return
            }
            #expect(tagged.source == plain.trimmingCharacters(in: .newlines))
            #expect(tagged.source == "flowchart LR\nA --> B")
        }

        @Test func threeInlineBadgesPrepareThroughTheEngine() async throws {
            let prepared = try await RichProseResilienceTestsHelpers.prepare(Self.threeBadges)
            guard case let .prose(section) = try #require(prepared.segments.first),
                  case let .text(text) = try #require(section.parts.first)
            else { Issue.record("Expected measured inline prose"); return }
            #expect(text.attachments.count == 3)
            #expect(text.string.string == "\u{FFFC} \u{FFFC} \u{FFFC}")
            #expect(text.height > 0)
        }

        @Test func mixedCatalogReplyPreparesAtPhoneWidthsInBothAppearances() async throws {
            let originalTraits = UITraitCollection.current
            defer { UITraitCollection.current = originalTraits }
            for style in [UIUserInterfaceStyle.light, .dark] {
                UITraitCollection.current = UITraitCollection(userInterfaceStyle: style)
                for width: CGFloat in [393, 320] {
                    let prepared = try await RichProseResilienceTestsHelpers.prepare(Self.mixedReply, width: width)
                    #expect(prepared.segments.count == 6)
                    #expect(prepared.height > 0 && prepared.height.isFinite)
                    let body = RichReplyBodyView(prepared: prepared, width: width - 2 * TranscriptRowView.horizontalPadding)
                    body.frame.size = CGSize(width: width - 2 * TranscriptRowView.horizontalPadding, height: prepared.height)
                    body.layoutIfNeeded()
                    #expect(abs(body.laidOutContentHeight - prepared.height) <= 1)
                    func checkTextFrames(_ view: UIView) {
                        guard !view.isHidden else { return }
                        if let text = view as? SelectableMarkdownTextView {
                            let fitted = text.sizeThatFits(CGSize(
                                width: text.bounds.width, height: .greatestFiniteMagnitude)).height
                            #expect(ceil(fitted) <= ceil(text.bounds.height) + 1)
                        }
                        view.subviews.forEach(checkTextFrames)
                    }
                    body.renderedSegmentViews.forEach(checkTextFrames)
                }
            }
        }
    }
}

extension EngineTests.RichProseResilienceTests {
    @Test func attachmentIndicesNeverBecomeStyledMarkers() async throws {
        let badges = (1...24).map { "<Badge>item \($0)</Badge>" }.joined(separator: " ")
        let prepared = try await RichProseResilienceTestsHelpers.prepare("<Styled tone=\"success\">Ready</Styled> " + badges)
        guard case let .prose(section) = try #require(prepared.segments.first),
              case let .text(text) = try #require(section.parts.first)
        else { Issue.record("Expected measured inline prose"); return }
        #expect(text.attachments.count == 24)
        #expect(text.tones == [.success])
        #expect(text.string.string == "Ready " + Array(repeating: "\u{FFFC}", count: 24).joined(separator: " "))
        let original = UITraitCollection.current
        defer { UITraitCollection.current = original }
        UITraitCollection.current = UITraitCollection(userInterfaceStyle: .dark)
        let rebuilt = try #require(RichProseBuilder.restring(text))
        #expect(rebuilt.string == text.string.string)
    }

    @Test func unsupportedQuoteLayoutDegradesWithoutDiscardingOtherParagraphs() async throws {
        let source = """
            Before <Badge tone="success">ready</Badge>.

            > A quoted fence:
            >
            > ```swift
            > let literal = "keep **these** words"
            > ```

            After <Badge tone="info">complete</Badge>.
            """
        let prepared = try await RichProseResilienceTestsHelpers.prepare(source)
        guard case let .prose(section) = try #require(prepared.segments.first)
        else { Issue.record("Expected measured prose"); return }
        let texts = section.parts.compactMap { part -> RichProseSection.RichProseText? in
            if case let .text(text) = part { return text }
            return nil
        }
        #expect(texts.flatMap(\.attachments).count == 2)
        let quote = try #require(texts.first { $0.string.string.contains("let literal") })
        #expect(quote.string.string.contains("keep **these** words"))
        #expect(quote.attachments.isEmpty)
        #expect(quote.height > 0)
        #expect(RichProseBuilder.restring(quote)?.string == quote.string.string)
    }
}

@MainActor
extension EngineTests.RichProseResilienceTests {
    private static let diagramSource = "flowchart TD\n  A[\"España & 東京\"] --> B[\"İstanbul\"]"
    private static var diagramFence: String { "```mermaid\n\(diagramSource)\n```" }

    private static func descendants<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        if let match = view as? V { return [match] }
        return view.subviews.flatMap { descendants(type, in: $0) }
    }

    @Test func aGrowingFenceStaysCodeUntilTheReplyIsFinished() async throws {
        let message = try ReplyPreparationTestsHelpers.message(Self.diagramFence)
        let display = ReplyStreamingTestsHelpers.display(message)
        let stream = RichReplyStream()
        let store = RichReplyStore()
        let entry = AlfonChatEntry.turn(message)
        let width: CGFloat = 393
        try await ComponentSamples.withRichMetrics {
            try #require(stream.grow(display, width: width))
            let live = try #require(stream.prepared(for: display, width: width))
            let body = RichReplyBodyView(prepared: live, width: width - 2 * TranscriptRowView.horizontalPadding)
            #expect(Self.descendants(AgentCodeBlockScrollView.self, in: body).count == 1)
            #expect(Self.descendants(ChatDiagramView.self, in: body).isEmpty)
            // Both are the same row, first with the words that are there so far.
            let growing = AlfonChatEntry.display(entry.id, display)
            store.adopt(live, for: growing)
            #expect(store.preparedForRow(growing, width: width)?.revisionID == live.revisionID)
            #expect(store.unpreparedTurns(in: [entry], width: width).map(\.id) == [entry.id])
            _ = await store.prepare([entry], width: width)
            let stored = try #require(store.preparedForRow(entry, width: width))
            let result = RichReplyBodyView(prepared: stored, width: body.intrinsicContentSize.width, reusing: body)
            #expect(Self.descendants(ChatDiagramView.self, in: result).count == 1)
            #expect(Self.descendants(AgentCodeBlockScrollView.self, in: result).isEmpty)
            #expect(result.accessibilityLabel?.contains("東京") == true)
            #expect(result.accessibilityCustomActions?.map(\.name) == ["Open diagram", "Copy diagram code"])
            #expect(result.accessibilityHint == "Opens the diagram full screen.")
            #expect(result.laidOutContentHeight == stored.height)
        }
        await store.close()
    }

    @Test func anUnfinishedRepeatCannotBorrowTheFirstDiagram() async throws {
        let source = Self.diagramFence + "\n\n```mermaid\n" + Self.diagramSource
        let prepared = try await RichProseResilienceTestsHelpers.prepare(source)
        let body = RichReplyBodyView(prepared: prepared, width: 393 - 2 * TranscriptRowView.horizontalPadding)
        let diagrams = Self.descendants(ChatDiagramView.self, in: body)
        let code = Self.descendants(AgentCodeBlockScrollView.self, in: body)
        try #require(diagrams.count == 1 && code.count == 1)
        #expect(diagrams[0].convert(diagrams[0].bounds, to: body).maxY <= code[0].convert(code[0].bounds, to: body).minY)
    }

    @Test func unsupportedAndOversizedFencesStayCopyableCode() async throws {
        let source = "```mermaid\nunsupportedDiagram\n A --> B\n```\n" + Self.diagramFence
        let prepared = try await RichProseResilienceTestsHelpers.prepare(source)
        let body = RichReplyBodyView(prepared: prepared, width: 393 - 2 * TranscriptRowView.horizontalPadding)
        #expect(Self.descendants(AgentCodeBlockScrollView.self, in: body).count == 1)
        #expect(Self.descendants(ChatDiagramView.self, in: body).map(\.diagram.source) == [Self.diagramSource])
        let huge = "```mermaid\nflowchart TD\n" + String(repeating: "A-->B\n", count: 4096) + "```"
        let drawings = await ChatDiagrams.Layout.shared.prepare(huge, width: 346)
        #expect(drawings == nil)
        let plain = AgentTurnBodyView()
        plain.render(text: huge, diagrams: drawings)
        #expect(plain.segmentViews.count == 1 && plain.segmentViews.first is AgentCodeBlockScrollView)
    }

    @Test func wideOriginalsReserveTheirScaledHeightInMarkdownAndRichRows() async throws {
        let column: CGFloat = 362
        let width = column + 2 * TranscriptRowView.horizontalPadding
        let sources = [AskAttachmentMarkdownDiagramTestsHelpers.rolloutFlow, AskAttachmentMarkdownDiagramTestsHelpers.rolloutSequence]
        for source in sources {
            let text = "```mermaid\n\(source)\n```"
            let markdown = AlfonChatEntry.turn(AgentTranscriptMessage(
                ordinal: 1, role: "assistant", messageID: UUID().uuidString, text: text, blockSummaries: []))
            let rich = try ReplyPreparationTestsHelpers.entry(text, id: UUID().uuidString)
            let store = RichReplyStore()
            try await ComponentSamples.withRichMetrics {
                _ = await store.prepare([markdown, rich], width: width)
            }
            for entry in [markdown, rich] {
                let prepared = try #require(store.preparedForRow(entry, width: width))
                let measured = TranscriptRowView.height(entry: entry, width: width, store: store)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: measured))
                row.render(entry: entry, rich: prepared) { _ in }
                row.layoutIfNeeded()
                let diagram = try #require(Self.descendants(ChatDiagramView.self, in: row).first)
                #expect(diagram.diagram.source == source)
                #expect(Self.descendants(AgentCodeBlockScrollView.self, in: row).isEmpty)
                let natural = diagram.diagram.light.size
                #expect(natural.width > column)
                #expect(diagram.frame.width == column)
                #expect(abs(diagram.frame.height - natural.height * column / natural.width) < 0.001)
                let frame = diagram.convert(diagram.bounds, to: row)
                let padding = TranscriptRowView.outerVerticalPadding(for: entry)
                #expect(abs(frame.minY - padding) < 0.001)
                #expect(measured == ceil(frame.height) + 2 * padding)
            }
            await store.close()
        }
    }

    @Test func aMarkdownReplyWithADiagramMeasuresAtEachWidthAndCopiesItsSource() async throws {
        let source = "Before\n\n" + Self.diagramFence + "\n\nAfter"
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", messageID: "diagram",
            text: source, blockSummaries: [], createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        let entry = AlfonChatEntry.turn(message)
        let store = RichReplyStore()
        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.diagram.\(UUID().uuidString)")
        let pasteboard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        for width: CGFloat in [393, 320, 744, 393] {
            let content = width - 2 * TranscriptRowView.horizontalPadding
            _ = await store.prepare([entry], width: width)
            let prepared = try #require(store.preparedForRow(entry, width: width))
            #expect(prepared.width == width && prepared.sourceText == source)
            let promised = TranscriptRowView.height(entry: entry, width: width, store: store)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            row.render(entry: entry, rich: prepared) { _ in }
            row.layoutIfNeeded()
            let markdown = try #require(Self.descendants(AgentTurnBodyView.self, in: row).first)
            let diagram = try #require(Self.descendants(ChatDiagramView.self, in: row).first)
            #expect(ceil(markdown.height(for: content)) == prepared.height)
            #expect(diagram.bounds.size == diagram.diagram.light.size)
            #expect(diagram.diagram.light.size.width <= content)
            #expect(diagram.diagram.dark.size == diagram.diagram.light.size)
            #expect(diagram.accessibilityLabel?.contains("İstanbul") == true)
            diagram.copyDestination = TextCopyDestination(pasteboard: pasteboard)
            #expect(diagram.copySource())
            #expect(pasteboard.string?.utf8.elementsEqual(Self.diagramSource.utf8) == true)
            for style in [UIUserInterfaceStyle.light, .dark] {
                let image = ComponentSnapshots.render(row, style: style, margin: 0, scale: 2)
                #expect(diagram.bounds.size == diagram.diagram.light.size)
                if let output = try TestRenders.folder("diagrams") {
                    let suffix = style == .light ? "light" : "dark"
                    try #require(image.pngData()).write(to: output.appendingPathComponent("offline-\(Int(width))-\(suffix).png"))
                }
            }
        }
        #expect(store.startedTaskCount == 3)
        await store.close()
    }
}
