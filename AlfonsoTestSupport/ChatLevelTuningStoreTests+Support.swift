import Foundation
import Testing
@testable import Alfonso

@MainActor
enum ChatLevelTestSupport {
    static func table() throws -> ChatLevelsTable {
        try #require(ChatLevelsTable.load(onFailure: { Issue.record("Could not load bundled chat tables: \($0)") }))
    }

    static func withDefaults(_ run: (UserDefaults) throws -> Void) throws {
        let suite = "ChatLevelsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try run(defaults)
    }

    static func withTuningFile(_ run: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try run(directory.appendingPathComponent("chat-levels.json"))
    }
}
