import Foundation
import Testing
@testable import Alfonso

@MainActor
struct SummarizerReadsTests {
    @Test func noticesOnlyOweOneFreshReadAndClosingStopsTheWatch() async throws {
        let client = SummarizerHost(reply: try SummarizerSamples.reply("wrapup-running"))
        var values: [SummarizerState?] = []
        let reader = SummarizerReads(client: client) { values.append($0) }
        reader.show(SummarizerSamples.reference)
        defer { reader.show(nil) }
        try #require(await WatchTestSupport.eventually { values.count >= 2 })
        let readCount = await client.readCount
        let before = values
        #expect(await client.watchCount == 1)
        #expect(await client.requestsMatchReference)
        let body = try SummarizerSamples.watchNotice()
        #expect(try MagicContextReads.summarizerChanges(body) == [SummarizerSamples.reference])
        let unrelated = try #require(String(data: body, encoding: .utf8)).replacingOccurrences(of: "\"s\"", with: "\"another-session\"")
        client.summarizerWatch.send(.notice(Data(unrelated.utf8)))
        await WatchTestSupport.settle()
        #expect(await client.readCount == readCount)

        await client.holdSummarizerReplies(true)
        await client.answerSummarizer(try SummarizerSamples.reply("wrapup-finished"))
        client.summarizerWatch.send(.notice(body))
        try #require(await WatchTestSupport.eventually { await client.readCount > readCount })
        #expect(values == before, "a notice is not an answer")
        await client.holdSummarizerReplies(false)
        try #require(await WatchTestSupport.eventually { (values.last ?? nil)?.wrapup?.ended == "finished" })
        #expect(await client.readCount == readCount + 1)

        reader.show(nil)
        try #require(await WatchTestSupport.eventually { client.summarizerWatch.readerStopped })
        client.summarizerWatch.send(.notice(body))
        await WatchTestSupport.settle()
        #expect(await client.readCount == readCount + 1)
    }

    /// A read started and then closed in the same turn never reaches the
    /// computer.
    @Test func closingBeforeAReadStartsSendsNothing() async throws {
        let client = SummarizerHost(reply: try SummarizerSamples.reply("idle"), refuseWatch: true)
        let reader = SummarizerReads(client: client, pollInterval: .seconds(60)) { _ in }
        reader.show(SummarizerSamples.reference)
        reader.show(nil)
        // The read task runs after the close; its call would reach the host a
        // few actor hops later.
        await WatchTestSupport.settle()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await client.readCount == 0)
    }

    @Test func refusedWatchFallsBackToPollingUntilTheReaderCloses() async throws {
        let client = SummarizerHost(reply: try SummarizerSamples.reply("idle"), refuseWatch: true)
        let reader = SummarizerReads(client: client, pollInterval: .milliseconds(20)) { _ in }
        reader.show(SummarizerSamples.reference)
        defer { reader.show(nil) }
        try #require(await WatchTestSupport.eventually { await client.readCount >= 3 })
        #expect(await client.watchCount == 1)
        reader.show(nil)
        let reads = await client.readCount
        try await Task.sleep(for: .milliseconds(80))
        #expect(await client.readCount == reads)
        #expect(await client.watchCount == 1)
    }
}

actor SummarizerHost: ManagementClient {
    nonisolated let summarizerWatch = ScriptedWatch()
    private let refuseWatch: Bool
    private var reply: Data
    private var hold = false
    private let other: [String: Data]
    private var preview: Data?
    private let scheduledPreview: Data?
    private(set) var readCount = 0
    private(set) var watchCount = 0
    private(set) var requestsMatchReference = true

    init(reply: Data, refuseWatch: Bool = false, other: [String: Data] = [:],
         preview: Data? = nil, scheduledPreview: Data? = nil) {
        self.reply = reply
        self.refuseWatch = refuseWatch
        self.other = other
        self.preview = preview
        self.scheduledPreview = scheduledPreview
    }

    func answerSummarizer(_ data: Data) { reply = data }
    func answerPreview(_ data: Data) { preview = data }
    func holdSummarizerReplies(_ hold: Bool) { self.hold = hold }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.usageStepsContext.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.sessionDataRead.rawValue, params["section"] as? String == "summarizer" {
            let request = params["session"] as? [String: String]
            requestsMatchReference = requestsMatchReference && params.count == 2 && request == expectedReference
            readCount += 1
            while hold { try await Task.sleep(for: .milliseconds(5)) }
            return reply
        }
        if method == FedOperation.commandsPreview.rawValue, let preview { return preview }
        if method == FedOperation.commandsRun.rawValue, let scheduledPreview { preview = scheduledPreview }
        if let data = other[method] { return data }
        throw ManagementCallError(message: "Unexpected read \(method)")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.contextWatch.rawValue else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
        }
        watchCount += 1
        let sessions = params["sessions"] as? [[String: String]]
        requestsMatchReference = requestsMatchReference && params.count == 1 && sessions == [expectedReference]
        if refuseWatch { throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed) }
        return summarizerWatch
    }

    private var expectedReference: [String: String] {
        ["runner": "thalamus-harness", "harness": "opencode2", "session": "s"]
    }
}
