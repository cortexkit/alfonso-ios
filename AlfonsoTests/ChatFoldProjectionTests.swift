import Foundation
import Testing
@testable import Alfonso

struct ChatFoldProjectionTests {
    private typealias Projection = ChatFoldProjection

    private struct Examples: Decodable {
        struct Example: Decodable {
            struct Step: Decodable { let update: Projection.Update }
            let name: String
            let steps: [Step]
        }
        struct Merge: Decodable {
            enum Pick: String, Decodable { case open, shut }
            let name: String
            let fold: String
            let step: Int
            let before: [String]
            let picks: [String: Pick]
            let after: [String: Pick]
        }
        let folds: [Example]
        let picks: [Merge]
    }

    private func examples() throws -> Examples {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-fold-v6/cases.json")
        return try JSONDecoder().decode(Examples.self, from: Data(contentsOf: url))
    }

    @Test func recordedUpdatesReplaceEntriesRatherThanIndividualRows() throws {
        let cases = try examples().folds
        try #require(cases.count == 27)
        var updates = 0
        for example in cases {
            var projection = Projection()
            var choices: [String: Bool] = [:]
            for step in example.steps {
                let before = projection.entries
                let update = step.update
                try projection.apply(update, choices: &choices)
                #expect(projection.entries == Array(before.prefix(update.from)) + update.entries)
                updates += 1
            }
            let entries = projection.entries
            switch example.name {
            case "queued":
                #expect(entries.map(\.id) == ["p1", "run:ck_1", "p2"])
            case "late-start-record":
                #expect(entries.map(\.id) == ["p1", "run:ck_9"])
                guard case .stretch(let stretch) = entries.last else { Issue.record("Missing read"); continue }
                #expect(stretch.items == ["ck_9"] && stretch.phrases == ["Read 1 file"])
            case "apart-and-rides":
                #expect(entries.contains(.apart(id: "apart:ck_b", items: ["ck_b", "ride-b", "ck_c"])))
            case "several-at-once":
                try #require(entries.map(\.id) == ["p1", "run:ck_a", "r2#k0", "local-2"])
                guard case .stretch(let stretch) = entries[1] else { Issue.record("Missing work"); continue }
                #expect(stretch.phrases == ["Read 2 files", "Ran 1 command"])
                #expect(stretch.how == .line && !stretch.working && stretch.newest)
            default: break
            }
        }
        #expect(updates == 41)
    }

    @Test func aRekeyOrOlderPageMovesTheChoiceButAMergeKeepsTheDestination() throws {
        let cases = try examples().folds
        for (name, old, new) in [("pi-rename", "run:live_7#0", "run:m7#0"),
                                 ("older-page", "run:ck_1", "run:ck_0"),
                                 ("settings-change", "run:ck_d", "run:ck_a")] {
            let example = try #require(cases.first { $0.name == name })
            try #require(example.steps.count >= 2)
            for picked in [true, false] {
                var projection = Projection()
                var choices: [String: Bool] = [:]
                try projection.apply(example.steps[0].update, choices: &choices)
                let existing = projection.entries.contains { $0.id == new }
                #expect(existing == (name == "settings-change"))
                choices[old] = picked
                if existing { choices[new] = !picked }
                for step in example.steps.dropFirst() {
                    try projection.apply(step.update, choices: &choices)
                    #expect(choices == [new: existing ? !picked : picked])
                }
            }
        }
    }

    @Test func mergesKeepAnExplicitChoiceOrTakeOnlyTheEarliestPredecessor() throws {
        let cases = try examples()
        try #require(Set(cases.picks.map(\.name)) == ["existing-keeps-its-own", "existing-takes-the-joiner",
                                                     "new-takes-the-earliest", "new-earliest-had-none"])
        for merge in cases.picks {
            let example = try #require(cases.folds.first { $0.name == merge.fold })
            try #require(example.steps.indices.contains(merge.step))
            var projection = Projection()
            var choices: [String: Bool] = [:]
            for step in example.steps.prefix(merge.step) {
                try projection.apply(step.update, choices: &choices)
            }
            let ids = projection.entries.compactMap { entry -> String? in
                if case .stretch(let stretch) = entry { return stretch.id }
                return nil
            }
            try #require(ids == merge.before)
            choices = merge.picks.mapValues { $0 == .open }
            try projection.apply(example.steps[merge.step].update, choices: &choices)
            #expect(choices == merge.after.mapValues { $0 == .open }, "\(merge.name)")
        }
    }

    @Test func aRemovedStretchCannotLeaveItsChoiceOnALaterOne() throws {
        let example = try #require(try examples().folds.first { $0.name == "page-edge" })
        var choices: [String: Bool] = [:]
        var projection = Projection()
        try projection.apply(example.steps[0].update, choices: &choices)
        try #require(projection.entries.map(\.id) == ["run:ck_1", "r2#k0", "run:ck_3"])
        choices = ["run:ck_1": true, "run:ck_3": false, "thinking": true]
        // Derived truncation: no rename, just the last stretch disappearing.
        try projection.apply(.init(from: 2, entries: [], renamed: nil), choices: &choices)
        #expect(choices == ["run:ck_1": true, "thinking": true])
        try projection.apply(example.steps[0].update, choices: &choices)
        #expect(choices["run:ck_3"] == nil)
    }

    @Test func impossibleSuffixLeavesTheLastGoodResultAndChoicesUntouched() throws {
        let example = try #require(try examples().folds.first { $0.name == "pi-rename" })
        var projection = Projection()
        var choices = ["run:live_7#0": false]
        try projection.apply(example.steps[0].update, choices: &choices)
        let before = projection.entries
        for index in [-1, before.count + 1] {
            let broken = Projection.Update(from: index, entries: [], renamed: example.steps[1].update.renamed)
            #expect(throws: Projection.Failure.invalidPrefix) { try projection.apply(broken, choices: &choices) }
            #expect(projection.entries == before)
            #expect(choices == ["run:live_7#0": false])
        }
    }
}
