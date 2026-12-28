import Foundation
import MermaidKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum RichProseResilienceTestsHelpers {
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
}
