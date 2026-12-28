import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    @Suite("Reply stamp aliases")
    @MainActor
    struct StampAliasTests {
        static let publishedDigest = "a6ea6f5d65a8e71f9794c1a19da76730fe3c83eb22387d3d2aeaa0d9fc440963"
        static let retiredDigest = "4e256f56bf6a6f69d85f0bd9a101fd53637784fd76f7e8c53447069fd1dd77f5"
        static let earlierDigest = "beb0904e8b402916d84d7609a8b06db30ac308f692dcc048db2dc1138cd0c986"
        static let templateDigest = "9a23139f4f1f48d6ed366a4a48b9221b1e5ac0ccd87473c0b241b8a37a876fbf"

        private static func recordedReply() throws -> AgentTranscriptMessage {
            let url = TestFolders.fixtures
                .appendingPathComponent("phone-reader-head-rich-v1/64-exact-read.json")
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            return try #require(AgentTranscriptDecoder.decode(result).messages.first)
        }

        @Test func startupDescriptorPublishesTheCurrentDigestWithoutTheRetiredAlias() throws {
            let catalog = try #require(PushAppDelegate.richUIVersion?.catalog)
            #expect(catalog.version == "1.0")
            #expect(catalog.digest == Self.publishedDigest)
            #expect(!catalog.aliases.contains(Self.earlierDigest))
            #expect(catalog.digest != Self.earlierDigest)
            #expect(!catalog.acceptsReplyDigest(Self.retiredDigest))
        }

        @Test func everyDescriptorAliasIsReplyOnly() throws {
            let json = #"{"executionDialect":"1.0","catalog":{"version":"1.0","digest":"primary","layout":"1","aliases":["earlier","another"]}}"#
            let descriptor = try JSONDecoder().decode(
                OccipitalVersionDescriptor.self, from: Data(json.utf8))
            #expect(descriptor.catalog.acceptsReplyDigest("primary"))
            #expect(descriptor.catalog.acceptsReplyDigest("earlier"))
            #expect(descriptor.catalog.acceptsReplyDigest("another"))
            #expect(!descriptor.catalog.acceptsReplyDigest("unknown"))
            let templateCatalog = OccipitalVersionDescriptor.Catalog(
                version: "1.1", digest: Self.templateDigest, layout: "1",
                aliases: [Self.earlierDigest])
            #expect(!templateCatalog.acceptsReplyDigest(Self.templateDigest))
            #expect(!templateCatalog.acceptsReplyDigest(Self.earlierDigest))
        }

        /// The library may stop reporting `aliases` once no stored reply needs
        /// them. A descriptor without the member must still decode, or every
        /// rich reply would fall back to plain text.
        @Test func aDescriptorWithoutAliasesStillDecodes() throws {
            let json = #"{"executionDialect":"1.0","catalog":{"version":"1.0","digest":"primary","layout":"1"}}"#
            let descriptor = try JSONDecoder().decode(
                OccipitalVersionDescriptor.self, from: Data(json.utf8))
            #expect(descriptor.catalog.aliases.isEmpty)
            #expect(descriptor.catalog.acceptsReplyDigest("primary"))
            #expect(!descriptor.catalog.acceptsReplyDigest("earlier"))
        }

        @Test func replyAliasesDoNotAdmitOtherCatalogsOrDialects() throws {
            let catalog = try #require(PushAppDelegate.richUIVersion?.catalog)
            for digest in [catalog.digest] + catalog.aliases {
                let stamp = RichReplyStamp(dialect: "1.0", catalogDigest: digest)
                #expect(RichReplyEligibility.validated(stamp, expectedDigest: catalog.digest) == stamp)
                #expect(RichReplyEligibility.validated(stamp, expectedDigest: nil) == nil)
                #expect(RichReplyEligibility.validated(stamp, expectedDigest: "unknown") == nil)
                #expect(RichReplyEligibility.validated(
                    RichReplyStamp(dialect: "1.1", catalogDigest: digest),
                    expectedDigest: catalog.digest) == nil)
            }
            for digest in [Self.templateDigest, "unknown"] {
                #expect(RichReplyEligibility.validated(
                    RichReplyStamp(dialect: "1.0", catalogDigest: digest),
                    expectedDigest: catalog.digest) == nil)
            }
        }

        /// A stored reply with a retired stamp uses the same readable export
        /// for its measured drawing, Copy and VoiceOver.
        @Test func retiredTableDrawsCopiesAndReadsItsLibraryExport() async throws {
            let message = try Self.recordedReply()
            #expect(message.richUi?.catalogDigest == Self.earlierDigest)
            #expect(message.text.contains("<Table"))
            let tableLines = [
                "check\tresult",
                "Read tool\tworks, and both forced schema failures were recorded",
                "ctx_search\tworks, returned no results for \"canary head\"",
                "peer_send\tworks, replies to ALF and THALAMUS were queued",
            ].joined(separator: "\n")
            let entry = AlfonChatEntry.turn(message)
            let store = RichReplyStore()
            #expect(store.unpreparedTurns(in: [entry], width: 393).count == 1)
            for width: CGFloat in [290, 402] {
                _ = await store.prepare([entry], width: width)
                let prepared = try #require(store.prepared(for: message, entryID: entry.id, width: width))
                #expect(prepared.plainTextOnly)
                let promised = TranscriptRowView.height(entry: entry, width: width, store: store)
                let row = TranscriptRowView()
                row.render(entry: entry, rich: prepared) { _ in }
                row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
                row.layoutIfNeeded()
                row.layoutIfNeeded()
                let descendants = MentionRenderTestsHelpers.descendants(row)
                let words = descendants.compactMap { ($0 as? UITextView)?.text }.joined(separator: "\n")
                #expect(words.contains("Session summary"))
                #expect(words.contains("probes answered"))
                #expect(words.contains("This session ran recorder and peer probes."))
                #expect(words.contains(tableLines), "the header and each row must stay on consecutive lines")
                #expect(!words.contains("[table: 3 rows]"))
                #expect(!words.contains("<Badge"))
                #expect(!words.contains("<Callout"))
                #expect(!words.contains("<Table"))
                #expect(promised > 0)
                let drawn = row.systemLayoutSizeFitting(
                    CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                #expect(abs(drawn - promised) < 0.5)
                let body = try #require(descendants.compactMap { $0 as? RichReplyBodyView }.first)
                let textView = try #require(descendants.compactMap { $0 as? SelectableMarkdownTextView }
                    .first { $0.text.contains(tableLines) })
                #expect(!body.isAccessibilityElement)
                #expect(!body.accessibilityElementsHidden)
                #expect(!textView.accessibilityElementsHidden)
                #expect(textView.copyTextOverride == nil)
                let pasteboard = UIPasteboard.withUniqueName()
                defer { UIPasteboard.remove(withName: pasteboard.name) }
                textView.copyDestination = TextCopyDestination(pasteboard: pasteboard)
                textView.selectedRange = NSRange(location: 0, length: textView.textStorage.length)
                textView.copy(nil)
                #expect(pasteboard.string == textView.text)
                #expect(pasteboard.string?.contains(tableLines) == true)
                #expect(pasteboard.string?.contains("<Table") == false)
            }
            let display = TranscriptInFlightDisplay(
                text: message.text, messageID: message.messageID ?? "recorded", richUi: message.richUi)
            let stream = RichReplyStream()
            #expect(stream.needsPreparation(display, width: 393))
            await stream.prepare(display, width: 393)
            #expect(stream.prepared(for: display, width: 393)?.plainTextOnly == true)
            await store.close()
        }

        @Test func retiredReplyFormatsMarkdownAndMeasuresTableRowsBeforeInsertion() async throws {
            var message = try Self.recordedReply()
            message.text = """
            **Session summary** and [the report](https://example.com/report).

            - Read the report
            - Check the result

            <Table data={[{check: "", result: "passed"}]} columns={["check", "result"]} />

            ```swift
            \tlet value = 2
            ```
            """
            let entry = AlfonChatEntry.turn(message)
            let store = RichReplyStore()
            let width: CGFloat = 402
            _ = await store.prepare([entry], width: width)
            let prepared = try #require(store.prepared(for: message, entryID: entry.id, width: width))
            let promised = TranscriptRowView.height(entry: entry, width: width, store: store)
            #expect(prepared.height > 0)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            row.render(entry: entry, rich: prepared) { _ in }
            row.layoutIfNeeded()
            let image = ComponentSnapshots.render(row, style: .light, margin: 0, scale: 3)
            let data = try #require(image.pngData())
            if let folder = try TestRenders.folder("retired-reply") {
                let name = ProcessInfo.processInfo.environment["ALFONSO_RETIRED_REPLY_RENDER"] ?? "retired-reply"
                try data.write(to: folder.appendingPathComponent("\(name).png"))
            }
            let descendants = MentionRenderTestsHelpers.descendants(row)
            let body = try #require(descendants.compactMap { $0 as? RichReplyBodyView }.first)
            #expect(abs(body.laidOutContentHeight - prepared.height) < 0.5)
            let drawn = row.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(drawn - promised) < 0.5)
            let text = try #require(descendants.compactMap { ($0 as? UITextView)?.attributedText }
                .first { $0.string.contains("Session summary") })
            let words = text.string as NSString
            #expect(!text.string.contains("**"))
            let bold = text.attribute(.font, at: words.range(of: "Session summary").location, effectiveRange: nil) as? UIFont
            #expect(bold?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
            let linkLocation = words.range(of: "the report").location
            try #require(linkLocation != NSNotFound)
            let link = text.attribute(.link, at: linkLocation, effectiveRange: nil)
            #expect((link as? URL)?.absoluteString == "https://example.com/report")
            let listLocation = words.range(of: "Read the report").location
            try #require(listLocation != NSNotFound)
            let list = text.attribute(.paragraphStyle, at: listLocation, effectiveRange: nil) as? NSParagraphStyle
            #expect(list.map { $0.headIndent > 0 } == true)
            #expect(text.string.contains("\ncheck\tresult\n\tpassed"))
            let code = descendants.compactMap { $0 as? AgentCodeBlockScrollView }
            #expect(code.count == 1)
            #expect(code.flatMap(MentionRenderTestsHelpers.descendants).contains { ($0 as? UILabel)?.text == "\tlet value = 2" })
            await store.close()
        }

        /// A retired table whose rows came from a tool's output can't read as
        /// its rows: the library never fetches that output for a retired
        /// reply. Its readable export gives one plain line instead, so no tag
        /// source reaches the screen, Copy or VoiceOver.
        @Test func retiredToolSourcedTableReadsAsOneLine() async throws {
            var message = try Self.recordedReply()
            message.text = "Sizes:\n\n<Table data={Parse($$tc(1), \"json\")} />\n"
            let entry = AlfonChatEntry.turn(message)
            let store = RichReplyStore()
            let width: CGFloat = 402
            _ = await store.prepare([entry], width: width)
            let prepared = try #require(store.prepared(for: message, entryID: entry.id, width: width))
            #expect(prepared.plainTextOnly)
            let row = TranscriptRowView()
            row.render(entry: entry, rich: prepared) { _ in }
            row.frame = CGRect(x: 0, y: 0, width: width,
                               height: TranscriptRowView.height(entry: entry, width: width, store: store))
            row.layoutIfNeeded()
            let body = try #require(MentionRenderTestsHelpers.descendants(row).compactMap { $0 as? AgentTurnBodyView }.first)
            let text = try #require(body.segmentViews.first as? SelectableMarkdownTextView)
            #expect(text.text == "Sizes:\nA table from a tool result is not shown.")
            #expect(!text.accessibilityElementsHidden)
            await store.close()
        }

        @Test func unknownCatalogStreamsTheSameTextForDrawingAndVoiceOver() async throws {
            let stamp = RichReplyStamp(dialect: "1.0", catalogDigest: Self.earlierDigest)
            let stream = RichReplyStream()
            let first = TranscriptInFlightDisplay(
                text: "Status: <Badge tone=\"success\">ready</Badge>\n\n",
                messageID: "plain-export-stream", richUi: stamp)
            #expect(!stream.grow(first, width: 393), "the library makes the readable text")
            await stream.prepare(first, width: 393)
            let chunk = try #require(stream.prepared(for: first, width: 393))
            #expect(chunk.plainTextOnly)
            let firstBody = RichReplyBodyView(prepared: chunk, width: 393 - 2 * TranscriptRowView.horizontalPadding)
            let firstText = MentionRenderTestsHelpers.descendants(firstBody).compactMap { ($0 as? UITextView)?.text }.joined()
            #expect(firstText.contains("Status: ready"))
            #expect(!firstText.contains("[ready]"))
            #expect(!firstText.contains("<Badge"))
            #expect(!firstBody.isAccessibilityElement)
            let firstProse = try #require(MentionRenderTestsHelpers.descendants(firstBody)
                .compactMap { $0 as? SelectableMarkdownTextView }.first)
            #expect(!firstProse.accessibilityElementsHidden)

            var final = first
            final.text += "<Callout tone=\"info\" title=\"Next\">\nKeep `*literal*` as code.\n</Callout>\n\n"
            await stream.prepare(final, width: 393)
            #expect(stream.evaluationsForTesting == 0, "a longer text is added to, not read again from its start")
            let prepared = try #require(stream.prepared(for: final, width: 393))
            #expect(prepared.plainTextOnly)
            let body = RichReplyBodyView(prepared: prepared, width: 393 - 2 * TranscriptRowView.horizontalPadding)
            body.frame.size = CGSize(width: 393 - 2 * TranscriptRowView.horizontalPadding, height: prepared.height)
            body.layoutIfNeeded()
            #expect(!body.isAccessibilityElement)
            let prose = try #require(MentionRenderTestsHelpers.descendants(body)
                .compactMap { $0 as? SelectableMarkdownTextView }.first)
            #expect(!prose.accessibilityElementsHidden)
            let visible = prose.text ?? ""
            #expect(visible.contains("Status: ready"))
            // The library adds a box's title when the whole reply is there.
            #expect(visible.contains("Keep literal as code."))
            #expect(!visible.contains("*literal*"))
            #expect(!visible.contains("<Callout"))
            #expect(abs(body.laidOutContentHeight - prepared.height) < 0.5)

            var unfamiliar = final
            unfamiliar.richUi = RichReplyStamp(dialect: "99.0", catalogDigest: Self.earlierDigest)
            #expect(!stream.needsPreparation(unfamiliar, width: 393))
        }

        @Test func anEmptyRevisionKeepsTheLastNonemptyMeasuredExport() {
            let store = RichReplyStore()
            let first = store.preparePlainText("exported words", text: "raw source", entryID: "live:retained", width: 393,
                network: .unknown, expectedDigest: Self.publishedDigest)
            let next = store.preparePlainText("", text: "raw source plus more", entryID: "live:retained", width: 393,
                network: .unknown, expectedDigest: Self.publishedDigest)
            #expect(next.sourceText == "raw source plus more")
            #expect(next.height == first.height)
            let body = RichReplyBodyView(prepared: next, width: 393 - 2 * TranscriptRowView.horizontalPadding)
            #expect(body.accessibilityLabel == "exported words")
            let visible = MentionRenderTestsHelpers.descendants(body).compactMap { ($0 as? UITextView)?.text }.joined()
            #expect(visible == "exported words")
        }
    }
}
