import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct RelayedMessageTests {
    private func sample(_ name: String = "01-opencode2-newest-page") throws -> [String: Any] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-relayed-v1")
        let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(envelope["result"] as? [String: Any])
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @Test func gatewayRowNeverDrawsASentBubble() throws {
        let rows = try #require(sample()["messages"] as? [[String: Any]])
        let raw = try #require(rows.first { $0["ordinal"] as? Int == 2 })
        let message = try #require(AgentTranscriptDecoder.message(from: raw))
        let row = TranscriptRowView()
        row.render(entry: .turn(message)) { _ in }
        let views = descendants(row)
        #expect(views.contains { $0 is MarkedMessageRowView })
        #expect(!views.contains { $0 is UserMessageBubbleView })
    }
}
