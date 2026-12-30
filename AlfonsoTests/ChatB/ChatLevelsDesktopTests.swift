import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ChatLevelsDesktopTests {
    @Test func theSimpleReadDependsOnValuesNotTheLevelName() throws {
        let table = try ChatLevelTestSupport.table()
        var conversation = try values("conversation", in: table)
        #expect(conversation.showsNoWork)
        conversation.kinds["commands"]?.show = true
        #expect(!conversation.showsNoWork)
        conversation.kinds["commands"]?.show = false
        conversation.stretches = "open"
        #expect(!conversation.showsNoWork)
        #expect(try !values("activity", in: table).showsNoWork)
    }

    @Test func theThreeWidthsKeepTheStoryboardsPoints() throws {
        let table = try ChatLevelTestSupport.table()
        #expect(table.widths.map(\.points) == [560, 720, 960])
        try ChatLevelTestSupport.withDefaults { defaults in
            #expect(ChatLevelStore(defaults: defaults, table: table).width(for: "agent") == "comfortable")
        }
    }

    @Test func tuningSavesOneWholeSetAndResetLeavesNothingChanged() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            let table = try ChatLevelTestSupport.table()
            let levels = ChatLevelTuningStore(table: table, file: file)
            var tuned = try values("work", in: table)
            tuned.time = true
            #expect(levels.set(tuned, for: "work"))
            #expect(!levels.set(tuned, for: "work"))
            let disk = try Data(contentsOf: file)
            let json = try #require(JSONSerialization.jsonObject(with: disk) as? [String: [String: Any]])
            #expect(json.count == 1)
            let work = try #require(json["work"])
            let kinds = try #require(work["kinds"] as? [String: [String: Bool]])
            #expect(kinds["shell"]?["show"] == true)
            #expect(work["time"] as? Bool == true)

            let opened = ChatLevelTuningStore(table: table, file: file)
            #expect(opened.changed("work"))
            #expect(opened.values(for: "work") == tuned)
            #expect(try opened.values(for: "activity") == values("activity", in: table))
            #expect(opened.reset("work"))
            #expect(!opened.reset("work"))
            #expect(try Data(contentsOf: file) == Data("{}".utf8))
        }
    }

    @Test func damagedOrUnknownLevelsFilesApplyNoChanges() throws {
        try ChatLevelTestSupport.withTuningFile { file in
            let table = try ChatLevelTestSupport.table()
            let levels = ChatLevelTuningStore(table: table, file: file)
            var tuned = try values("work", in: table)
            tuned.time = true
            #expect(levels.set(tuned, for: "work"))
            let valid = try String(contentsOf: file, encoding: .utf8)
            let unknownLevel = try replacingFirst("{", with: #"{"custom": null,"#, in: valid)
            let unknownKind = try replacingFirst(#""shell""#, with: #""unknown""#, in: valid)
            let renamedSwitch = try replacingFirst(#""time""#, with: #""duration""#, in: valid)
            for text in [unknownLevel, unknownKind, renamedSwitch, #"{"work":{"time":true}}"#, "{"] {
                try Data(text.utf8).write(to: file)
                let opened = ChatLevelTuningStore(table: table, file: file)
                for level in table.levels {
                    #expect(!opened.changed(level.id))
                    #expect(opened.values(for: level.id) == level.values)
                }
            }
        }
    }

    @Test func eachLevelShowsWhatTheDesignSays() throws {
        let table = try ChatLevelTestSupport.table()
        let conversation = try values("conversation", in: table)
        #expect(conversation.bubbles)
        #expect(conversation.stretches == "hidden")
        #expect(table.kinds.allSatisfy { conversation.kinds[$0.id]?.show == false })

        let activity = try values("activity", in: table)
        #expect(activity.stretches == "collapsed")
        let shown = table.kinds.map(\.id).filter { activity.kinds[$0]?.show == true }
        #expect(shown == ["commands", "edits", "reads", "workers", "sent", "arrivals", "other"])
        #expect(!activity.seal && !activity.time && !activity.tokens)

        let work = try values("work", in: table)
        #expect(!work.bubbles && work.seal && !work.time)
        #expect(work.stretches == "older")
        #expect(work.kinds["housekeeping"]?.show == false)
        let thinking = try #require(work.kinds["thinking"])
        #expect(thinking.show && thinking.short)

        let everything = try values("everything", in: table)
        #expect(everything.time && everything.tokens && everything.seal)
        #expect(everything.stretches == "open")
        #expect(table.kinds.allSatisfy { kind in
            everything.kinds[kind.id]?.show == true && everything.kinds[kind.id]?.short == false
        })
        let apart = table.kinds.map(\.id).filter { everything.kinds[$0]?.group == false }
        #expect(apart == ["commentary", "sent", "arrivals"])
    }

    private func values(_ level: String, in table: ChatLevelsTable) throws -> ChatLevelsTable.Values {
        try #require(table.levels.first { $0.id == level }).values
    }

    private func replacingFirst(_ old: String, with new: String, in text: String) throws -> String {
        let range = try #require(text.range(of: old))
        return text.replacingCharacters(in: range, with: new)
    }
}
