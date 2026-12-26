import Foundation
import Testing
@testable import Alfonso

@MainActor
struct ChatLevelTuningStoreTests {
    @Test func puttingBackTheLastValueRemovesTheWholeSet() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            let table = try ChatLevelTestSupport.table()
            let store = ChatLevelTuningStore(table: table, file: file)
            let baseline = try #require(store.values(for: "work"))
            #expect(!store.set(baseline, for: "work"))
            #expect(!FileManager.default.fileExists(atPath: file.path))

            var edited = baseline
            edited.time = true
            edited.lines = true
            #expect(store.set(edited, for: "work"))
            edited.time = baseline.time
            #expect(store.set(edited, for: "work"))
            #expect(store.changed("work"))
            edited.lines = baseline.lines
            #expect(store.set(edited, for: "work"))
            #expect(!store.changed("work"))
            #expect(try Data(contentsOf: file) == Data("{}".utf8))
            #expect(!ChatLevelTuningStore(table: table, file: file).changed("work"))
        }
    }

    @Test func resettingOneLevelKeepsTheOtherLevelsAndPicks() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            try ChatLevelTestSupport.withDefaults { defaults in
                let table = try ChatLevelTestSupport.table()
                let picks = ChatLevelStore(defaults: defaults, table: table)
                picks.pick("work", for: "A")
                picks.pick("activity", for: "B")
                picks.setWidth("focused", for: "A")
                let tuning = ChatLevelTuningStore(table: table, file: file)
                #expect(!tuning.changed("work"))
                let work = try #require(tuning.values(for: "work"))
                var tunedWork = work
                tunedWork.time = true
                var tunedActivity = try #require(tuning.values(for: "activity"))
                tunedActivity.lines = true
                #expect(tuning.set(tunedWork, for: "work"))
                #expect(tuning.set(tunedActivity, for: "activity"))
                #expect(tuning.reset("work"))

                let reopened = ChatLevelTuningStore(table: table, file: file)
                #expect(reopened.values(for: "work") == work)
                #expect(!reopened.changed("work"))
                #expect(reopened.values(for: "activity") == tunedActivity)
                #expect(reopened.changed("activity"))
                let reopenedPicks = ChatLevelStore(defaults: defaults, table: table)
                #expect(reopenedPicks.level(for: "A", computerSavviness: nil) == "work")
                #expect(reopenedPicks.level(for: "B", computerSavviness: nil) == "activity")
                #expect(reopenedPicks.width(for: "A") == "focused")
            }
        }
    }

    @Test func anUnreadableFileStaysIntactAndEditsLastForThisLaunchOnly() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            let table = try ChatLevelTestSupport.table()
            let initial = ChatLevelTuningStore(table: table, file: file)
            var activity = try #require(initial.values(for: "activity"))
            activity.time = true
            #expect(initial.set(activity, for: "activity"))
            let valid = try String(contentsOf: file, encoding: .utf8)
            // Keep every known field so the extra kind setting alone makes the file unusable.
            let unknown = valid.replacingOccurrences(of: #""collapse":true"#, with: #""future":true,"collapse":true"#)
            try #require(unknown != valid)

            let work = try #require(initial.values(for: "work"))
            var tunedWork = work
            tunedWork.time = true
            for bytes in [Data([0x7B, 0xFF]), Data(unknown.utf8)] {
                try bytes.write(to: file)
                let opened = ChatLevelTuningStore(table: table, file: file)
                #expect(!opened.changed("activity"))
                #expect(opened.values(for: "activity")?.time == false)
                #expect(!opened.changed("work"))
                #expect(try Data(contentsOf: file) == bytes)

                #expect(opened.set(tunedWork, for: "work"))
                #expect(opened.changed("work"))
                #expect(opened.values(for: "work") == tunedWork)
                #expect(try Data(contentsOf: file) == bytes)

                let reopened = ChatLevelTuningStore(table: table, file: file)
                #expect(reopened.values(for: "work") == work)
                #expect(!reopened.changed("work"))
                #expect(!reopened.changed("activity"))
                #expect(try Data(contentsOf: file) == bytes)
            }
        }
    }
}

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
