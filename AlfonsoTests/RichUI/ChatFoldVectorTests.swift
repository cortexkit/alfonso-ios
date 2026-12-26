import CryptoKit
import Foundation
import Testing
@testable import Alfonso

struct ChatFoldVectorTests {
    private typealias Object = [String: Any]
    private static let folder = EngineFixtures.root.deletingLastPathComponent().appendingPathComponent("chat-fold-v6")

    private func recordings(_ group: String, count: Int) throws -> [Object] {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("cases.json"))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        let examples = try #require(root[group] as? [Object])
        try #require(examples.count == count)
        return examples
    }

    private func json(_ item: Object, _ key: String) throws -> String {
        try EngineFixtures.json(#require(item[key]))
    }

    private func check(_ actual: String, against example: Object, _ key: String, name: String) throws {
        let result = try JSONSerialization.jsonObject(with: Data(actual.utf8))
        #expect(try EngineFixtures.json(result) == json(example, key), "\(name): \(key)")
    }

    @Test func recordingBytes() throws {
        let sums = try Data(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"))
        func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        #expect(hash(sums) == "5504db58e3a7b20c98239af0f26f7f38a66fff4222ad915fe4e8b85436ed9f45")
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("cases.json"))
        #expect(String(decoding: sums, as: UTF8.self).split(separator: "\n").contains("\(hash(data))  cases.json"))
    }

    @Test func messageItemsAndCallWording() throws {
        for example in try recordings("items", count: 17) {
            let name = try #require(example["name"] as? String)
            let items = try OccipitalChatRules.items(row: json(example, "row"), facts: json(example, "facts"))
            try check(items, against: example, "items", name: name)
        }
        for example in try recordings("words", count: 6) {
            let name = try #require(example["name"] as? String)
            let words = try OccipitalChatRules.words(json(example, "request"))
            try check(words, against: example, "words", name: name)
        }
    }

    @MainActor @Test func servedSummaryFollowsJustItsCallFromStartToResult() async throws {
        let folder = Self.folder.deletingLastPathComponent().appendingPathComponent("phone-reader-view-summary-v1")
        func read(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }
        func reply(_ name: String, _ operation: FedOperation, params: [String: any Sendable]? = nil) throws -> Data {
            let request = try ToolDisplayWire.object(read(name + ".request"))
            // The calls' records were asked for by a name that the app no longer uses.
            #expect(request["method"] as? String == (operation == .recordedObjects ? "session.tool_records" : operation.rawValue))
            if let params {
                #expect(try EngineFixtures.json(params) == json(request, "params"))
            }
            return try FedManagementClient.decodeReply(body: read(name), method: operation.rawValue)
        }
        let page = try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage))
        let rows = try #require(page["messages"] as? [Object])
        let samples = ChatListSample.page(rows.compactMap { AgentTranscriptDecoder.message(from: $0) })
        let calls = ChatListSample.read(samples).flatMap(\.message.toolCalls)
        let keys = try calls.map { try #require($0.callKey) }
        try #require(keys == ["call-read", "call-build"])
        let pins = Set(calls.compactMap(\.schemaPin))
        try #require(pins.count == 1 && calls.allSatisfy { $0.schemaPin != nil })
        var cache = ToolDisplayCache()
        let views = try reply("02-views", .displayViews, params: ToolDisplayRequest.views(Array(pins)))
        let missing = try cache.mergeViews(views, requested: pins)
        try #require(missing.isEmpty)
        let summaries = ToolRowSamples.display(cache).callSummaries
        let expected = try ToolDisplayWire.object(read("05-words"))
        let started = "03-records-started", finished = "04-records-one-ended"
        // Both calls share a view, but only the read's result names another file.
        for incoming in [started, finished] {
            let recorded = try ToolDisplayWire.object(reply(incoming, .recordedObjects))
            let records = try #require(recorded["calls"] as? [String: Object])
            let entries = samples.map { sample in
                guard let key = sample.content["callKey"] as? String, let facts = records[key] else { return sample }
                return sample.with(state: facts["record"] == nil ? "running" : nil, facts)
            }
            let drawing = await ChatListSample.drawing(entries) { $0.summaries = summaries }
            try #require(Set(drawing.records.keys) == Set(keys))
            let wording = ChatCallWording(summaries: summaries, records: drawing.records.compactMapValues(\.record),
                                          starts: drawing.records.compactMapValues(\.start))
            let answers = try #require(expected[incoming] as? Object)
            try #require(Set(answers.keys) == Set(keys))
            for (call, key) in zip(calls, keys) {
                let used = try #require(wording.used(for: call))
                let words = try #require(wording.words(for: call, from: used)?.json)
                try check(words, against: answers, key, name: incoming)
                let moving = try OccipitalChatRules.movingLine(words)
                let title = try JSONDecoder().decode(ChatMovingLine.self, from: Data(moving.utf8)).title
                if key == "call-build" {
                    #expect(title == "Running cargo build…")
                } else if incoming == started {
                    #expect(title == "Reading lexer.rs…")
                }
            }
        }
    }

    @Test func movingLineUsesTheLibraryForTheCountAndForAnUnknownTool() throws {
        let read = try #require(recordings("words", count: 6).first { $0["name"] as? String == "read" })
        let line = try OccipitalChatRules.movingLine(json(read, "words"))
        let decoded = try JSONDecoder().decode(ChatMovingLine.self, from: Data(line.utf8))
        #expect(decoded.title == "Reading fold.rs and 1 more…")
        #expect(ChatMovingLine(now: "Running", what: "Checking…").title == "Running Checking…")
        let unknown = ChatCallSummary(tool: "grep", view: nil, callKey: "only-key", cache: ToolDisplayCache())
        #expect(try OccipitalChatRules.movingTitle(for: unknown) == "Using grep…")
        #expect(try OccipitalChatRules.movingTitle(for: nil) == "Thinking…")
    }

    @Test func quotedAnswersUseTheSharedVisibilityRule() throws {
        let cases = try recordings("quotes", count: 2)
        try #require(Set(cases.compactMap { $0["name"] as? String }) == ["lone", "shared"])
        for example in cases {
            let name = try #require(example["name"] as? String)
            let hidden = try OccipitalChatRules.hiddenQuotes(json(example, "messages"))
            try check(hidden, against: example, "hidden", name: name)
            if name == "shared" {
                var messages = try #require(example["messages"] as? [Object])
                try #require(messages.count == 3)
                messages.removeLast()
                let before = try OccipitalChatRules.hiddenQuotes(EngineFixtures.json(messages))
                #expect(try JSONDecoder().decode([String].self, from: Data(before.utf8)) == ["s1"])
            }
        }
    }

    @Test func oneFoldPerConversationThroughEveryUpdate() throws {
        var updates = 0
        for example in try recordings("folds", count: 27) {
            let name = try #require(example["name"] as? String)
            let fold = try OccipitalChatRules.Fold(settings: json(example, "settings"))
            let steps = try #require(example["steps"] as? [Object])
            try #require(!steps.isEmpty)
            var choices: [String: Bool] = [:]
            var visible: [String] = []
            for step in steps {
                let result = try fold.update(json(step, "change"), choices: &choices)
                try check(result, against: step, "update", name: name)
                let update = try #require(step["update"] as? Object)
                let prefix = try #require(update["from"] as? Int)
                let suffix = try #require(update["entries"] as? [Object])
                try #require((0...visible.count).contains(prefix))
                visible.replaceSubrange(prefix..., with: try suffix.map { try #require($0["id"] as? String) })
                #expect(fold.projection.entries.map(\.id) == visible, "\(name): visible entries")
                updates += 1
            }
        }
        #expect(updates == 41)
    }
}
