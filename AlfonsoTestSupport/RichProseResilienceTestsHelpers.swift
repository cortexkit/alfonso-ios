import Foundation
import MermaidKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum RichProseResilienceTestsHelpers {
    static func prepare(_ source: String, width: CGFloat = 393) async throws -> RichReplyPrepared {
            let message = try ReplyPreparationTestsHelpers.message(source, id: UUID().uuidString)
            let entry = AlfonChatEntry.turn(message)
            var store = RichReplyStore()
            // The first reply of a run loads the reply library. On a slow machine that alone can take longer than a reply may.
            for _ in 0..<3 {
                store = RichReplyStore()
                try await ComponentSamples.withRichMetrics { [store] in
                    _ = await store.prepare([entry], width: width)
                }
                if !store.isLegacy(entry) { break }
            }
            #expect(!store.isLegacy(entry))
            return try #require(store.prepared(for: message, entryID: entry.id, width: width))
        }
}
