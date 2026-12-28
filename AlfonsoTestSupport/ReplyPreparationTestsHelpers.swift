import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ReplyPreparationTestsHelpers {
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
}
