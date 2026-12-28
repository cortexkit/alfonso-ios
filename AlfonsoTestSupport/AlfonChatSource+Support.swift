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

    static let directory = TestFolders.repository
        .appendingPathComponent("Alfonso/Projects")

    /// The source with the sentences of the area's catalog back in their places.
    static func read() throws -> String {
        try files.map {
            try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: directory.appendingPathComponent($0))
        }.joined(separator: "\n")
    }
}
