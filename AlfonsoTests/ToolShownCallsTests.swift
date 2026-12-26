import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What the chat's entries say of the calls that are shown, and when the views
/// that draw them are asked for.
@MainActor @Suite(.serialized) struct ToolShownCallsTests {
    /// A tool whose calls have no view is drawn by the phone's own words, so
    /// a chat of such calls asks for nothing.
    @Test func aChatWhoseCallsHaveNoViewReadsNothingOfThem() async throws {
        let client = ToolDisplayFake(chat: ChatListComputer([
            .call("read", message: 1), .passage("legacy", message: 2), .chat(isWorking: false),
        ]))
        let screen = try ChatScreenSupport.makeScreen(client: client)
        defer { screen.controller.invalidateSessionRoute(); screen.window.isHidden = true }
        #expect(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).contains("legacy") })
        for operation in [FedOperation.displayViews, .displayTemplate, .sessionToolDetail] {
            #expect(await client.count(operation) == 0)
        }
    }

    @Test func theRecordedCommandShowsItsStartUntilItsRecordComes() async throws {
        let calls = try ToolLiveSamples.messages().flatMap(\.toolCalls)
        let call = try #require(calls.first)
        let key = try #require(call.callKey)
        try #require(key == "ck_test")
        func records(_ sample: String) throws -> [String: ToolCallRecord] {
            ToolCallRecordsReply.decode(try ToolLiveSamples.reply(sample, .recordedObjects)).calls
        }
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: ToolLiveSamples.harness, session: ToolLiveSamples.session)
        store.updateShownCalls(calls, freshDraw: true)
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        let beforeStart = store.recordRevision
        store.receive(records: try records("05-records-running"))
        #expect(store.cache.starts[key] != nil && store.cache.records[key] == nil)
        #expect(store.changedRecordKeys(since: beforeStart) == [key])
        let running = try #require(ToolCallTemplateInput.row(for: call, records: store.cache.recordsReply(for: key),
                                                             nowMs: 1, zone: "UTC"))
        #expect(try ToolLiveSamples.viewFacts(running) == #"{"completion":null,"record":null,"start":{"description":"Run the module tests"}}"#)
        let drawn = try #require(ToolCallTemplateInput.row(for: call, records: store.cache.recordsReply, nowMs: 1, zone: "UTC"))
        #expect(drawn.view == running.view)

        // The record takes the start record's place, and a late start loses.
        store.receive(records: try records("09-records-ended"))
        #expect(store.cache.starts[key] == nil)
        let ended = try #require(ToolCallTemplateInput.row(for: call, records: store.cache.recordsReply(for: key),
                                                           nowMs: 1, zone: "UTC"))
        #expect(try ToolLiveSamples.viewFacts(ended) == #"{"completion":null,"record":{"description":"Run the module tests","durationMs":61200,"exitCode":0,"outcome":"success"},"start":null}"#)
        let record = store.cache.records[key]
        store.receive(records: try records("05-records-running"))
        #expect(store.cache.records[key] == record && store.cache.starts[key] == nil)
        #expect(await client.requests.allSatisfy { $0.operation == FedOperation.displayViews.rawValue })
    }

    /// A call's record often comes a moment after its end. Its row waits for it
    /// and doesn't say in between that nothing was kept.
    @Test func aFinishedCallsRowWaitsForItsRecord() throws {
        let store = ToolDisplayStore(client: ToolDisplayFake(), harness: ToolLiveSamples.harness, session: ToolLiveSamples.session)
        var call = try #require(ToolLiveSamples.messages().flatMap(\.toolCalls).first)
        call.finishedAtMs = 10_000
        #expect(store.rowTiming(for: call).look(waiting: true, nowMs: 10_001) == .loading)
        #expect(store.rowTiming(for: call).look(waiting: true, nowMs: 15_000) == .notKept)
        #expect(store.rowTiming(for: call).look(waiting: false, nowMs: 15_000) == .filled)
        call.callKey = nil
        #expect(store.rowTiming(for: call).look(waiting: true, nowMs: 10_001) == .notKept, "no record can come for it")
    }

    /// A tool's maker is asked for its view when the tool is called for the
    /// first time, and nothing tells the app when it has come.
    @Test func aMissingViewIsAskedForAgainWheneverItsCallChanges() async throws {
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: ToolLiveSamples.harness, session: ToolLiveSamples.session)
        var call = try #require(ToolLiveSamples.messages().flatMap(\.toolCalls).first)
        let key = try #require(call.callKey), pin = try #require(call.schemaPin)
        call.phase = .running
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        func views() async -> Int { await client.count(.displayViews) }
        await client.enqueueBody(#"{"result":{"views":{}}}"#, for: .displayViews)
        store.updateShownCalls([call])
        try #require(await WatchTestSupport.eventually { await views() == 1 })

        // The same calls again, or another record, say nothing about it.
        await WatchTestSupport.settle()
        store.updateShownCalls([call])
        store.receive(records: ["ck_other": ToolCallRecord(["record": ["ok": true]])])
        store.updateShownCalls([call])
        await WatchTestSupport.settle()
        #expect(await views() == 1)

        // Its start record is served only once the view is there.
        await client.enqueueBody(#"{"result":{"views":{}}}"#, for: .displayViews)
        store.receive(records: [key: ToolCallRecord(["start": ["description": "Run the module tests"]])])
        store.updateShownCalls([call])
        try #require(await WatchTestSupport.eventually { await views() == 2 })
        await WatchTestSupport.settle()
        #expect(store.view(for: pin) == nil)

        // So does the next call of the tool, but no older one.
        var older = call, next = call
        (older.callKey, older.phase, next.callKey) = ("ck_older", nil, "ck_next")
        store.updateShownCalls([older, call])
        await WatchTestSupport.settle()
        #expect(await views() == 2)
        await client.enqueueBody(#"{"result":{"views":{}}}"#, for: .displayViews)
        store.updateShownCalls([older, call, next])
        try #require(await WatchTestSupport.eventually { await views() == 3 })
        await WatchTestSupport.settle()

        // At the latest it's asked for when the call ends.
        try await ToolLiveSamples.enqueue("02-views", for: .displayViews, on: client)
        call.phase = .answered
        store.updateShownCalls([older, call, next])
        #expect(await WatchTestSupport.eventually { store.view(for: pin) != nil })
        call.finishedAtMs = 2
        store.updateShownCalls([older, call, next])
        await WatchTestSupport.settle()
        #expect(await views() == 4, "a view that is there isn't asked for again")
    }
}

/// The recorded replies in `Fixtures/phone-reader-tool-live-v2`: one command's
/// start record and live output while it runs, then its record and detail.
@MainActor enum ToolLiveSamples {
    static let harness = "broca"
    static let session = "alfonso:head"
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-live-v2")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file + ".json")) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> [String: Any] {
        try ToolDisplayWire.object(FedManagementClient.decodeReply(body: data(file), method: operation.rawValue))
    }
    static func messages() throws -> [AgentTranscriptMessage] {
        AgentTranscriptDecoder.decode(try reply("01-page", .sessionTranscriptPage)).messages
    }
    static func enqueue(_ file: String, for operation: FedOperation, on client: ToolDisplayFake) async throws {
        await client.enqueueBody(String(decoding: try data(file), as: UTF8.self), for: operation)
    }
    /// The view without its `call` facts, which come from the transcript.
    static func viewFacts(_ input: ToolCallTemplateInput) throws -> String {
        var view = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
        view.removeValue(forKey: "call")
        return try #require(ToolCallJSON.encode(view))
    }
}
