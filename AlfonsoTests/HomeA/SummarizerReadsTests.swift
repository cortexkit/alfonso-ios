import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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
