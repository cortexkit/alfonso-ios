import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A call whose view serves a `summary` is counted in its stretch's line by
/// the shared library's words, as the desktop counts it; every other call
/// keeps the phone's own words. Replayed from `phone-reader-view-summary-v1`:
/// a read and a build of the made-up tool `command`, served through
/// Occipital's real handlers.
@MainActor
struct ChatCallWordingTests {
    private typealias F = ChatFoldFixtures
    private static let folder = EngineFixtures.root.deletingLastPathComponent()
        .appendingPathComponent("phone-reader-view-summary-v1")

    private struct Replay {
        let calls: [AgentToolCall]
        var cache = ToolDisplayCache()
        let keys: [String]
    }

    private func read(_ name: String) throws -> Data {
        try Data(contentsOf: Self.folder.appendingPathComponent(name + ".json"))
    }

    private func reply(_ name: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: read(name), method: operation.rawValue)
    }

    private func replay(views: Bool = true) throws -> Replay {
        let page = try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(page).messages.flatMap(\.toolCalls)
        let keys = try calls.map { try #require($0.callKey) }
        try #require(keys == ["call-read", "call-build"])
        var replay = Replay(calls: calls, keys: keys)
        if views {
            let pins = Set(calls.compactMap(\.schemaPin))
            try #require(replay.cache.mergeViews(reply("02-views", .displayViews), requested: pins).isEmpty)
        }
        return replay
    }

    private func land(_ name: String, in replay: inout Replay) throws {
        let records = try ToolDisplayWire.object(reply(name, .recordedObjects))
        replay.cache.mergeRecords(.decode(records), requested: Set(replay.keys))
    }

    private func wording(_ replay: Replay) -> ChatCallWording {
        let display = ToolRowSamples.display(replay.cache)
        return ChatCallWording(summaries: display.callSummaries, records: replay.cache.records, starts: replay.cache.starts)
    }

    private func items(_ replay: Replay) -> [ChatFold.Item] {
        replay.calls.enumerated().map { .call(ChatFold.Call(id: "c\($0.offset)", source: $0.element)) }
    }

    private func phrases(_ fold: ChatFold) throws -> [String] {
        let stretches = fold.rows.compactMap { row -> ChatFold.Stretch? in
            if case .stretch(let stretch) = row { return stretch }
            return nil
        }
        return try #require(stretches.first).summary.phrases
    }

    @Test func aServedSummaryWordsTheStretchFromStartToRecord() throws {
        let table = try F.table()
        let values = try F.values("work", in: table)
        var replay = try replay()
        try land("03-records-started", in: &replay)
        let running = ChatFold(items(replay), values: values, table: table, wording: wording(replay))
        #expect(try phrases(running) == ["Read 1 file", "Ran"])
        try land("04-records-one-ended", in: &replay)
        let ended = ChatFold(items(replay), values: values, table: table, wording: wording(replay))
        // The record names both files, so the read counts them both.
        #expect(try phrases(ended) == ["Read 2 files", "Ran"])
    }

    @Test func aCallWithNoServedSummaryKeepsThePhonesWords() throws {
        let table = try F.table()
        let values = try F.values("work", in: table)
        var replay = try replay(views: false)
        try land("04-records-one-ended", in: &replay)
        let fold = ChatFold(items(replay), values: values, table: table, wording: wording(replay))
        #expect(try phrases(fold) == ["Called command 2 times"])
    }

    @Test func theLibrarysKindDecidesWhetherTheLevelShowsTheCall() throws {
        let table = try F.table()
        var values = try F.values("work", in: table)
        values.kinds["reads"]?.show = false
        values.kinds["commands"]?.show = true
        var replay = try replay()
        try land("04-records-one-ended", in: &replay)
        let fold = ChatFold(items(replay), values: values, table: table, wording: wording(replay))
        // The read counts as reading, which this level hides; the build
        // counts as a command, which it shows.
        #expect(try phrases(fold) == ["Ran"])
    }

    /// Automations' own summaries, as Chat Views serves them: two
    /// flow calls, four programs, and two calls that only read on in a
    /// program's large result. The phone's table would call them "Set 2 timers"
    /// and "Ran 6 programs".
    @Test func automationsCallsAreCountedInTheirProvidersWords() throws {
        let folder = Self.folder.deletingLastPathComponent().appendingPathComponent("phone-reader-basal-tool-views-v3")
        func reply(_ name: String, _ operation: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: Data(contentsOf: folder.appendingPathComponent(name + ".json")),
                                                method: operation.rawValue)
        }
        let page = try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(page).messages.flatMap(\.toolCalls)
        let keys = try calls.map { try #require($0.callKey) }
        try #require(keys == ["flow-list", "flow-enable", "program-failed", "program-ok", "program-held",
                              "program-large", "result-read", "result-missing"])
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(reply("02-views", .displayViews), requested: Set(calls.compactMap(\.schemaPin)))
        cache.mergeRecords(.decode(try ToolDisplayWire.object(reply("03-records", .recordedObjects))), requested: Set(keys))
        let replay = Replay(calls: calls, cache: cache, keys: keys)
        let table = try F.table()
        let fold = ChatFold(items(replay), values: try F.values("everything", in: table), table: table, wording: wording(replay))
        #expect(try phrases(fold) == ["Checked flows", "Changed 1 flow", "Ran 4 programs", "Read 2 result parts"])
    }

    @Test func aFoldWhoseWordsChangedIsBuiltAgainNotExtended() throws {
        let table = try F.table()
        let values = try F.values("work", in: table)
        var replay = try replay()
        try land("03-records-started", in: &replay)
        let started = wording(replay)
        let fold = ChatFold(items(replay), values: values, table: table, wording: started)
        #expect(fold.wordsStillHold(under: started))
        try land("04-records-one-ended", in: &replay)
        #expect(!fold.wordsStillHold(under: wording(replay)))

        // A view that arrives after the fold counted its calls by the
        // phone's words rewords them too.
        var unserved = try self.replay(views: false)
        try land("04-records-one-ended", in: &unserved)
        let own = ChatFold(items(unserved), values: values, table: table, wording: wording(unserved))
        #expect(!own.wordsStillHold(under: wording(replay)))
        #expect(own.wordsStillHold(under: wording(unserved)))
    }
}
