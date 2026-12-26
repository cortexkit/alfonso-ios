import Foundation
import Testing
@testable import Alfonso

/// A client whose `work.graph` calls wait until the test answers them, so a
/// test decides the order replies arrive in.
final class GatedWorkGraphClient: ManagementClient, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Data, any Error>?] = []
    var available = true

    var callCount: Int { lock.withLock { waiting.count } }

    func isOperationAvailable(_ method: String) async -> Bool { available }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting.append(continuation) }
        }
    }

    /// Answers call `index` (0 for the first call made) with `data`.
    func reply(_ index: Int, with data: Data) { take(index)?.resume(returning: data) }

    func fail(_ index: Int, with error: any Error) { take(index)?.resume(throwing: error) }

    private func take(_ index: Int) -> CheckedContinuation<Data, any Error>? {
        lock.withLock {
            guard waiting.indices.contains(index) else { return nil }
            defer { waiting[index] = nil }
            return waiting[index]
        }
    }

    /// Waits until `count` calls have been made.
    @MainActor
    func waitForCalls(_ count: Int) async {
        for _ in 0..<10_000 where callCount < count { await Task.yield() }
    }
}

/// A reply for the gated client: the live consult sample with its version
/// and states replaced, so tests can tell which reply was applied.
enum WorkGraphReplies {
    static func reply(version: String, state: String = "running", firstLabel: String? = nil,
                      dropLast: Bool = false) throws -> Data {
        let base = try JSONSerialization.jsonObject(with: WorkGraphSamples.replyData("live-consult"))
        var graph = try #require(base as? [String: Any])
        graph["version"] = version
        graph["state"] = state
        var nodes = try #require(graph["nodes"] as? [[String: Any]])
        if let firstLabel { nodes[0]["label"] = firstLabel }
        if dropLast { nodes.removeLast() }
        graph["nodes"] = nodes
        return try JSONSerialization.data(withJSONObject: graph)
    }
}

@MainActor
struct WorkGraphModelTests {
    private func model(_ client: some ManagementClient) -> WorkGraphModel {
        let model = WorkGraphModel(workID: "ct_wg_live", client: client)
        model.setVisible(true)
        return model
    }

    /// Answers each poll as it is made.
    private func answeredPoll(_ model: WorkGraphModel, _ client: GatedWorkGraphClient,
                              index: Int, with data: Data) async {
        let task = Task { await model.poll() }
        await client.waitForCalls(index + 1)
        client.reply(index, with: data)
        await task.value
    }

    @Test func pollsOnlyWhileVisibleActiveAndTheRunIsLive() async throws {
        let client = GatedWorkGraphClient()
        let model = WorkGraphModel(workID: "ct_wg_live", client: client)
        #expect(!model.shouldPoll, "off screen")
        model.setVisible(true)
        #expect(model.shouldPoll, "unread and on screen")
        model.setAppActive(false)
        #expect(!model.shouldPoll, "in the background")
        model.setAppActive(true)

        await answeredPoll(model, client, index: 0, with: try WorkGraphReplies.reply(version: "a"))
        #expect(model.shouldPoll, "running")
        await answeredPoll(model, client, index: 1, with: try WorkGraphReplies.reply(version: "b", state: "pending"))
        #expect(model.shouldPoll, "pending")
        await answeredPoll(model, client, index: 2, with: try WorkGraphReplies.reply(version: "paused", state: "paused"))
        #expect(model.shouldPoll, "paused work can resume")
        await answeredPoll(model, client, index: 3, with: try WorkGraphReplies.reply(version: "resumed"))
        #expect(model.shouldPoll, "resumed")
        for (index, state) in ["done", "failed", "cancelled", "skipped", "future_state"].enumerated() {
            await answeredPoll(model, client, index: 4 + index * 2,
                               with: try WorkGraphReplies.reply(version: "end-\(state)", state: state))
            #expect(!model.shouldPoll, "\(state) has ended")
            await answeredPoll(model, client, index: 5 + index * 2,
                               with: try WorkGraphReplies.reply(version: "live-\(state)"))
            #expect(model.shouldPoll)
        }
    }

    /// The loop reads at once, waits `pollInterval` between reads, and ends
    /// by itself once the run has ended.
    @Test(.timeLimit(.minutes(1))) func theLoopPollsEveryThreeSecondsUntilTheRunEnds() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        var waits: [Duration] = []
        model.sleep = { waits.append($0) }
        #expect(WorkGraphModel.pollInterval == .seconds(3))

        let loop = Task { await model.makePollingLoop()() }
        await client.waitForCalls(1)
        client.reply(0, with: try WorkGraphReplies.reply(version: "a"))
        await client.waitForCalls(2)
        client.reply(1, with: try WorkGraphReplies.reply(version: "b"))
        await client.waitForCalls(3)
        client.reply(2, with: try WorkGraphReplies.reply(version: "c", state: "done"))
        await loop.value

        #expect(client.callCount == 3)
        #expect(waits == [.seconds(3), .seconds(3)])
        #expect(model.graph?.version == "c")
    }

    @Test(.timeLimit(.minutes(1))) func theLoopDoesNothingOffScreenOrInTheBackground() async {
        let client = GatedWorkGraphClient()
        let hidden = WorkGraphModel(workID: "ct_wg_live", client: client)
        await hidden.makePollingLoop()()
        let background = model(client)
        background.setAppActive(false)
        await background.makePollingLoop()()
        #expect(client.callCount == 0)
    }

    /// Leaving the screen ends the loop after the read under way.
    @Test(.timeLimit(.minutes(1))) func theLoopStopsWhenTheScreenGoesAway() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        model.sleep = { _ in }
        let loop = Task { await model.makePollingLoop()() }
        await client.waitForCalls(1)
        model.setVisible(false)
        client.reply(0, with: try WorkGraphReplies.reply(version: "a"))
        await loop.value
        #expect(client.callCount == 1)
    }

    /// A reply whose version matches the held graph's changes nothing, even
    /// if its steps differ; a new version replaces the graph.
    @Test func onlyANewVersionIsApplied() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        await answeredPoll(model, client, index: 0, with: try WorkGraphReplies.reply(version: "a"))
        #expect(model.graph?.nodes.first?.label == "Classify")

        await answeredPoll(model, client, index: 1,
                           with: try WorkGraphReplies.reply(version: "a", firstLabel: "Renamed"))
        #expect(model.graph?.nodes.first?.label == "Classify", "same version, nothing applied")

        await answeredPoll(model, client, index: 2,
                           with: try WorkGraphReplies.reply(version: "b", firstLabel: "Renamed"))
        #expect(model.graph?.nodes.first?.label == "Renamed")
        #expect(model.graph?.version == "b")
    }

    /// Steps are merged by id, and the reply stands for the whole graph: a
    /// step it no longer names leaves the chart.
    @Test func stepsAreMergedByIdAndTheReplyIsTheWholeGraph() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        await answeredPoll(model, client, index: 0, with: try WorkGraphReplies.reply(version: "a"))
        let ids = try #require(model.graph?.nodes.map(\.id))
        #expect(ids.count == 6)
        await answeredPoll(model, client, index: 1,
                           with: try WorkGraphReplies.reply(version: "b", firstLabel: "Classified", dropLast: true))
        #expect(model.graph?.nodes.map(\.id) == Array(ids.dropLast()))
        #expect(model.graph?.nodes.first?.label == "Classified")
    }

    /// A reply to an older read that arrives after a newer read's reply
    /// never replaces it.
    @Test func aLateReplyToAnOlderReadIsDropped() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        let older = Task { await model.poll() }
        await client.waitForCalls(1)
        let newer = Task { await model.poll() }
        await client.waitForCalls(2)

        client.reply(1, with: try WorkGraphReplies.reply(version: "newer", firstLabel: "Newer"))
        await newer.value
        client.reply(0, with: try WorkGraphReplies.reply(version: "older", firstLabel: "Older"))
        await older.value

        #expect(model.graph?.version == "newer")
        #expect(model.graph?.nodes.first?.label == "Newer")
    }

    /// A late failure of an older read doesn't mark a newer, successful read
    /// as failed.
    @Test func aLateFailureOfAnOlderReadIsDropped() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        let older = Task { await model.poll() }
        await client.waitForCalls(1)
        let newer = Task { await model.poll() }
        await client.waitForCalls(2)
        client.reply(1, with: try WorkGraphReplies.reply(version: "newer"))
        await newer.value
        client.fail(0, with: ManagementCallError(message: "work.graph: timed out"))
        await older.value
        #expect(!model.lastPollFailed)
        #expect(model.graph?.version == "newer")
    }

    /// A failed read keeps the graph last read and says so; the next good
    /// read clears the notice.
    @Test func aFailedPollKeepsTheLastGraphAndSaysSo() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        await answeredPoll(model, client, index: 0, with: try WorkGraphReplies.reply(version: "a"))

        let failing = Task { await model.poll() }
        await client.waitForCalls(2)
        client.fail(1, with: ManagementCallError(message: "work.graph: connection lost"))
        await failing.value

        #expect(model.lastPollFailed)
        #expect(model.graph?.version == "a")
        #expect(model.graph?.nodes.count == 6)
        #expect(model.shouldPoll, "a passing failure keeps the reads going")
        #expect(WorkGraphPresentation.readNotice(
            hasGraph: model.graph != nil, lastPollFailed: model.lastPollFailed, refusal: model.refusal)
            == "Couldn't refresh. This shows how the run looked when last read.")

        await answeredPoll(model, client, index: 2, with: try WorkGraphReplies.reply(version: "a"))
        #expect(!model.lastPollFailed, "an unchanged reply still proves the read works")
    }

    /// A refusal prefrontal will repeat stops the reads and says why.
    @Test func aRefusalStopsTheReads() async throws {
        let client = GatedWorkGraphClient()
        let model = model(client)
        let task = Task { await model.poll() }
        await client.waitForCalls(1)
        client.fail(0, with: ManagementCallError(
            message: "work.graph: work_not_found: no consult or campaign has that id", code: "work_not_found"))
        await task.value
        #expect(model.refusal == .workNotFound)
        #expect(!model.shouldPoll)
        #expect(model.graph == nil)
        #expect(WorkGraphPresentation.readNotice(
            hasGraph: false, lastPollFailed: model.lastPollFailed, refusal: model.refusal)
            == WorkGraphRefusal.workNotFound.sentence)
    }

    @Test func aComputerWithoutTheReadIsNotAsked() async {
        let client = GatedWorkGraphClient()
        client.available = false
        let model = model(client)
        await model.poll()
        #expect(model.phase == .unavailable)
        #expect(!model.shouldPoll)
        #expect(client.callCount == 0)
    }
}
