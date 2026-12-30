import Foundation
import Testing
@testable import AlfonsoTestSupport

struct AlfonChatSourceTests {
    @Test func everyChatAreaIsIncludedInSourceScans() throws {
        let actual = try FileManager.default.contentsOfDirectory(atPath: AlfonChatSource.directory.path)
            .filter { ($0.hasPrefix("AlfonChatView") && $0.hasSuffix(".swift")) || ["ChatCompositionCache.swift", "ConversationScreenController.swift"].contains($0) }
        #expect(Set(actual) == Set(AlfonChatSource.files))
        #expect(AlfonChatSource.files.count == Set(AlfonChatSource.files).count)
    }
}
