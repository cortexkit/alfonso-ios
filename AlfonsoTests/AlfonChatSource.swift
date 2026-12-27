import Foundation
import Testing

/// Source scans cover the entire chat surface, including absence checks, after
/// its whole members and supporting types move into area files.
enum AlfonChatSource {
    static let files = [
        "AlfonChatView.swift",
        "AlfonChatView+Sender.swift",
        "AlfonChatView+Search.swift",
        "AlfonChatView+Layout.swift",
        "AlfonChatView+List.swift",
        "AlfonChatView+Timeline.swift",
        "AlfonChatView+Rendering.swift",
        "AlfonChatView+Composer.swift",
        "AlfonChatView+MentionsCommands.swift",
        "AlfonChatView+Attachments.swift",
        "AlfonChatView+Thinking.swift",
        "AlfonChatView+Sending.swift",
        "AlfonChatView+Voice.swift",
        "AlfonChatView+CreaturePanel.swift",
        "AlfonChatView+Screen.swift",
        "AlfonChatView+Collection.swift",
        "AlfonChatView+RowContainers.swift",
        "AlfonChatView+Rows.swift",
        "AlfonChatView+Programs.swift",
        "AlfonChatView+Furniture.swift",
        "AlfonChatView+ToolDetails.swift",
        "AlfonChatView+ToolPages.swift",
        "AlfonChatView+Summarizer.swift",
        "ConversationScreenController.swift",
    ]

    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Alfonso/Projects")

    /// The source with the sentences of the area's catalog back in their places.
    static func read() throws -> String {
        try files.map {
            try UserFacingCopyTests.sourceWithCatalogCopy(at: directory.appendingPathComponent($0))
        }.joined(separator: "\n")
    }
}

struct AlfonChatSourceTests {
    @Test func everyChatAreaIsIncludedInSourceScans() throws {
        let actual = try FileManager.default.contentsOfDirectory(atPath: AlfonChatSource.directory.path)
            .filter { ($0.hasPrefix("AlfonChatView") && $0.hasSuffix(".swift")) || $0 == "ConversationScreenController.swift" }
        #expect(Set(actual) == Set(AlfonChatSource.files))
        #expect(AlfonChatSource.files.count == Set(AlfonChatSource.files).count)
    }
}
