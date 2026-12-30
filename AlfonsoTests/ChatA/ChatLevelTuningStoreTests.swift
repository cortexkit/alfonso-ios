import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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

    /// A level that somebody changed is stored whole. It still takes over that work notes stay in their place, once.
    @Test func aChangedLevelTakesOverThatNotesStayInTheirPlaceOnlyOnce() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            try ChatLevelTestSupport.withDefaults { settings in
                let grouped = try Self.table(notesGrouped: true), inPlace = try Self.table(notesGrouped: false)
                let before = ChatLevelTuningStore(table: grouped, file: file, settings: settings)
                var work = try #require(before.values(for: "work"))
                work.time.toggle()
                #expect(before.set(work, for: "work"))
                #expect(!settings.bool(forKey: ChatLevelTuningStore.notesInPlaceKey), "the library still groups them")

                let after = ChatLevelTuningStore(table: inPlace, file: file, settings: settings)
                work.kinds["commentary"]?.group = false
                #expect(after.values(for: "work") == work, "everything else stays as it was set")
                #expect(!after.changed("activity"))

                // A later choice to group the notes is kept.
                work.kinds["commentary"]?.group = true
                #expect(after.set(work, for: "work"))
                let later = ChatLevelTuningStore(table: inPlace, file: file, settings: settings)
                #expect(later.values(for: "work") == work)
            }
        }
    }

    private static func table(notesGrouped: Bool) throws -> ChatLevelsTable {
        try #require(ChatLevelsTable.load(readResource: { resource in
            let data = try ChatLevelsTable.readBundledResource(resource)
            guard resource == .levels, var table = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let levels = table["levels"] as? [[String: Any]] else { return data }
            table["levels"] = levels.map { level in
                var level = level, defaults = level["defaults"] as? [String: [String: Any]] ?? [:]
                defaults["commentary"]?["group"] = notesGrouped
                level["defaults"] = defaults
                return level
            }
            return try JSONSerialization.data(withJSONObject: table)
        }, onFailure: { Issue.record("Could not load the changed table: \($0)") }))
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
