import AvatarKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ChatRowRenderExportTestsHelpers {
    static let threeLineChatDraft = "Walk past the bakery and keep going until you see the garden. Wait by the gate."

    /// The rows that the chat's fold makes of `messages` at a level.
    static func rows(of messages: [AgentTranscriptMessage], values: ChatLevelsTable.Values) -> [AlfonChatEntry] {
        let entries = ChatListSample.entries(messages).compactMap { ChatListEntry($0.raw) }
        var fold = ChatListFold()
        return fold.update(ChatListShown(entries), changedFrom: 0, chat: nil,
                           input: .init(table: ChatLevelWiring.fixtureTable, values: values)).rows
    }
}
