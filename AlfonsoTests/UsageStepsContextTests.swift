import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct UsageStepsContextTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/usage-steps-context-v1-pretag")

    private struct Exchange {
        let method: String
        let params: NSDictionary
        let reply: Data
    }

    private func exchanges() throws -> [Exchange] {
        let bytes = try Data(contentsOf: Self.fixtures.appendingPathComponent("cases.json"))
        let cases = try #require(try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
        return try cases.map { entry in
            let request = try #require(entry["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let params = try #require(request["params"] as? NSDictionary)
            let reply = try #require(entry["reply"] as? [String: Any])
            return Exchange(method: method, params: params, reply: try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: reply), method: method))
        }
    }

    @Test func recordingMatchesProducerChecksum() throws {
        let sums = try Data(contentsOf: Self.fixtures.appendingPathComponent("SHA256SUMS"))
        let cases = try Data(contentsOf: Self.fixtures.appendingPathComponent("cases.json"))
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(digest(sums) == "50bd68eee79e32ffe0c2a0eadcb4dec4c2adfe6c3bc9a33e1fb70e2d505b8868")
        #expect(String(decoding: sums, as: UTF8.self) == "\(digest(cases))  cases.json\n")
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path)
        #expect(Set(names) == ["SHA256SUMS", "cases.json"])
    }

    @Test func recordedPagesKeepHistoryAndFeedPositionsSeparate() throws {
        let cases = try exchanges()
        try #require(cases.count == 7)
        func page(_ index: Int) throws -> UsageStepsContextReply {
            #expect(cases[index].method == FedOperation.usageStepsContext.rawValue)
            return try JSONDecoder().decode(UsageStepsContextReply.self, from: cases[index].reply)
        }
        let newest = try page(0)
        let earlier = try page(1)
        let whole = try page(3)
        let unmanaged = try page(4)
        let empty = try page(5)
        let before = try #require(newest.next)
        let operation = FedOperation.usageStepsContext.rawValue
        for (index, request) in [
            (0, UsageStepsContextRequest(harness: "pi", session: "chat", limit: 2)),
            (1, UsageStepsContextRequest(harness: "pi", session: "chat", limit: 500, before: before)),
            (3, UsageStepsContextRequest(harness: "pi", session: "chat", limit: nil)),
            (5, UsageStepsContextRequest(harness: "pi", session: "quiet", limit: nil)),
        ] {
            let wire = try FedManagementClient.wireParams(request.params, harness: "ck-app", sessionID: "ckios-x",
                                                          callerDirectory: "/ambient", method: operation).jsonData()
            let object = try #require(try JSONSerialization.jsonObject(with: wire) as? NSDictionary)
            #expect(object == cases[index].params)
        }
        #expect(FedManagementClient.moduleSource(for: operation).moduleID == "astrocyte")
        #expect(newest.steps.map(\.stepRef) == ["second", "third"])
        #expect(newest.earlierSteps && newest.through == "c3")
        #expect(newest.steps.first?.historyCursor == 3)
        #expect(newest.steps[1].historyCursor == nil)
        #expect(newest.steps.allSatisfy { $0.harness == "pi" && $0.session == "chat" && $0.cursor == nil })
        #expect(newest.steps.last?.model == nil && newest.steps.last?.provider == nil)
        #expect(earlier.steps.map(\.stepRef) == ["first"])
        #expect(!earlier.earlierSteps && earlier.next == nil && earlier.through == "c4")
        #expect(whole.steps.map(\.stepRef) == ["first", "second", "third", "fourth"])
        #expect(cases[4].params["origin"] as? String == "unmanaged")
        #expect(unmanaged.steps.map(\.stepRef) == ["outside"])
        #expect(empty.steps.isEmpty && empty.session == "quiet" && !empty.earlierSteps && empty.next == nil)

        let live = try JSONDecoder().decode(UsageStepsReply.self, from: cases[2].reply)
        #expect(cases[2].method == FedOperation.usageStepsRead.rawValue)
        #expect(cases[2].params["after"] as? String == newest.through)
        #expect(live.rows.map(\.cursor) == ["c5", "c6"])
    }

    private func row(_ cursor: String, _ id: String, at: Int64 = 4_000_000_000_000,
                     prompt: Int64 = 100, session: String = "chat") -> ScriptedFeedClient.Row {
        .init(cursor, id, at: at, prompt: prompt, harness: "pi", session: session)
    }

    private func start(_ client: ScriptedFeedClient, on watch: ScriptedWatch, session: String = "chat") -> (SessionCacheSteps, Task<Void, Never>) {
        client.script(subscribes: [.watch(watch)])
        client.allowFeedReads()
        let store = SessionCacheSteps(client: client, harness: "pi", session: session)
        return (store, Task { await store.run() })
    }

    private func notice(_ cursor: String, on watch: ScriptedWatch) {
        watch.send(.notice(Data(#"{"through":"\#(cursor)"}"#.utf8)))
    }

    @Test func olderPageDoesNotMoveTheLivePositionAndUpdatesReplaceHeldSteps() async throws {
        let cases = try exchanges()
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(context: [.reply(cases[0].reply), .reply(cases[1].reply)])
        client.script(feed: [row("c3", "second")])
        let (store, run) = start(client, on: watch)
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { store.through == "c3" && client.completedFeedReads == 1 })
        #expect(store.steps.map(\.stepRef) == ["second", "third"])
        #expect(store.hasEarlierSteps)
        #expect(client.calls.prefix(3).map(\.method) == [FedOperation.usageStepsContext, .usageStepsSubscribe, .usageStepsRead].map(\.rawValue))
        #expect(client.contextReads.first?.object["limit"] as? Int == 200)
        #expect(client.contextReads.first?.object["before"] == nil)

        await store.loadEarlier()
        #expect(store.steps.map(\.stepRef) == ["first", "second", "third"])
        #expect(!store.hasEarlierSteps && store.through == "c3")
        #expect(client.contextReads.last?.object["limit"] as? Int == 500)
        #expect((client.contextReads.last?.object["before"] as? String) == (cases[1].params["before"] as? String))

        client.allowFeedReads()
        client.append(feed: [row("c4", "unrelated", session: "another"), row("c5", "third"), row("c6", "fourth")])
        notice("c6", on: watch)
        try #require(await WatchTestSupport.eventually { store.through == "c6" })
        #expect(client.feedReadCursors == ["c3", "c3"])
        #expect(store.steps.map(\.stepRef) == ["first", "second", "third", "fourth"])
        #expect(store.steps[2].cursor == "c5" && store.steps[2].prompt == 100)
        #expect(client.contextProbes == 1 && client.historyReads.isEmpty)
        run.cancel()
        await run.value
    }

    /// Simulates a refreshed opening window with a different position for its older page.
    private let refreshed = Data(#"""
        {"harness":"pi","session":"chat","earlier_steps":true,"next":"fresh-older","through":"c6","steps":[
          {"step_ref":"third","occurred_at_ms":3999999999910,"prompt":100,"prompt_dropped":false,"verdict":"stable"},
          {"step_ref":"fourth","occurred_at_ms":3999999999990,"prompt":110,"prompt_dropped":false,"verdict":"stable"}
        ]}
        """#.utf8)

    @Test func anExpiredBeforeReopensTheWindowAndUsesItsNewPositions() async throws {
        let cases = try exchanges()
        let client = ScriptedFeedClient()
        client.script(context: [.reply(cases[0].reply), .refusal("cursor_expired"), .reply(refreshed), .reply(cases[1].reply)])
        client.script(feed: [row("c3", "second")])
        let (store, run) = start(client, on: ScriptedWatch())
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { client.completedFeedReads == 1 })

        client.allowFeedReads()
        client.append(feed: [row("c6", "fourth"), row("c7", "fifth")])
        await store.loadEarlier()
        try #require(await WatchTestSupport.eventually { store.through == "c7" })
        #expect(store.steps.map(\.stepRef) == ["third", "fourth", "fifth"])
        #expect(client.feedReadCursors == ["c3", "c6"])
        await store.loadEarlier()
        #expect(store.steps.map(\.stepRef) == ["first", "third", "fourth", "fifth"])
        #expect(client.contextReads.map { $0.object["before"] as? String } == [nil, cases[1].params["before"] as? String, nil, "fresh-older"])
        #expect(client.contextReads.allSatisfy { $0.object["session"] as? String == "chat" && $0.object["harness"] as? String == "pi" })
        #expect(client.contextProbes == 1 && client.historyReads.isEmpty)
        run.cancel()
        await run.value
    }

    @Test func anExpiredAfterUsesTheFreshWindowNotTheRefusalPosition() async throws {
        let cases = try exchanges()
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(context: [.reply(cases[0].reply), .reply(refreshed)])
        client.script(feed: [row("c3", "second")])
        let (store, run) = start(client, on: watch)
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { client.completedFeedReads == 1 })
        client.script(feedRefusals: [.code("cursor_expired", through: "c4")])
        client.allowFeedReads(2)
        client.append(feed: [row("c4", "gap"), row("c6", "fourth"), row("c7", "fifth")])
        notice("c7", on: watch)
        try #require(await WatchTestSupport.eventually { store.through == "c7" })
        #expect(client.feedReadCursors == ["c3", "c3", "c6"])
        #expect(client.contextReads.count == 2 && client.historyReads.isEmpty)
        #expect(store.steps.map(\.stepRef) == ["third", "fourth", "fifth"])
        run.cancel()
        await run.value
    }

    @Test func concurrentEarlierRequestsShareOneAttemptAndFailureCanBeRetried() async throws {
        let cases = try exchanges()
        let client = ScriptedFeedClient()
        let gate = ScriptedFeedClient.ReadGate()
        client.script(context: [.reply(cases[0].reply), .refusal("draining"), .reply(cases[1].reply, gate: gate)])
        client.script(feed: [row("c3", "second")])
        let (store, run) = start(client, on: ScriptedWatch())
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { client.completedFeedReads == 1 })

        await store.loadEarlier()
        #expect(store.earlierPageState == .failed && store.state == .ready)
        #expect(store.hasEarlierSteps && store.steps.count == 2)
        let retry = Task { await store.loadEarlier() }
        defer { retry.cancel(); gate.release() }
        try #require(await WatchTestSupport.eventually { client.contextReads.count == 3 })
        #expect(store.earlierPageState == .loading)
        await store.loadEarlier()
        #expect(client.contextReads.count == 3)
        gate.release()
        await retry.value
        #expect(store.earlierPageState == .idle && !store.hasEarlierSteps)
        #expect(store.steps.map(\.stepRef) == ["first", "second", "third"])
        run.cancel()
        await run.value
    }

    @Test(arguments: [false, true])
    func absentOrRefusedContextOperationUsesTheUnchangedLegacyRead(refuses: Bool) async throws {
        let client = ScriptedFeedClient()
        if refuses { client.script(context: [.refusal("not_permitted")]) }
        client.script(history: [ScriptedFeedClient.emptyHistory(harness: "pi", session: "chat", earlier: true)])
        client.script(feed: [row("c3", "legacy-feed")])
        let (store, run) = start(client, on: ScriptedWatch())
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { store.state == .ready })
        #expect(client.calls.suffix(3).map(\.method) == [FedOperation.usageStepsSubscribe, .usageCacheSteps, .usageStepsRead].map(\.rawValue))
        #expect(client.contextReads.count == (refuses ? 1 : 0))
        #expect(client.contextProbes == 1 && client.feedReadCursors == [nil])
        #expect(store.steps.map(\.stepRef) == ["legacy-feed"])
        #expect(store.hasEarlierSteps && !store.canLoadEarlier)
        run.cancel()
        await run.value
    }

    @Test func theCacheWindowUsesTheNumberOfHeldSteps() {
        #expect(SessionDiagnosticsPresentation.cacheWindow(count: 200, hasEarlierSteps: true) == "in the last 200 steps")
        #expect(SessionDiagnosticsPresentation.cacheWindow(count: 700, hasEarlierSteps: true) == "in the last 700 steps")
        #expect(SessionDiagnosticsPresentation.cacheWindow(count: 700, hasEarlierSteps: false) == nil)
    }

    @Test func aRecordedPromptOutsideThePageSizesAnUnmanagedChatWithoutAddingAStep() async throws {
        let cases = try exchanges()
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(context: [.reply(cases[6].reply)])
        client.script(feed: [row("c9", "failed-2", prompt: 0, session: "stops")])
        let (store, run) = start(client, on: watch, session: "stops")
        defer { run.cancel() }
        try #require(await WatchTestSupport.eventually { client.completedFeedReads == 1 })
        let fallback = try #require(store.latestPrompt)
        #expect(fallback.stepRef == "stopped" && fallback.estimated == ["input"])
        #expect(store.steps.map(\.stepRef) == ["failed-1", "failed-2"])
        #expect(store.steps.allSatisfy { $0.prompt == 0 })
        let size = try #require(SessionDiagnosticsPresentation.contextSize(store.steps, fallback: fallback))
        #expect(size.tokens == 64 && size.estimated)
        let layout = SessionContextCard.Layout(breakdown: .unmanaged, providerTotal: size.tokens, providerTotalIsEstimate: size.estimated)
        let view = UIView()
        layout.draw(in: view, width: 360)
        let labels = view.subviews.compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("≈64") && labels.contains("tokens in the last prompt"))

        client.allowFeedReads()
        client.append(feed: [row("c10", "newest", prompt: 120, session: "stops")])
        notice("c10", on: watch)
        try #require(await WatchTestSupport.eventually { store.through == "c10" })
        #expect(SessionDiagnosticsPresentation.contextSize(store.steps, fallback: fallback)?.tokens == 120)
        run.cancel()
        await run.value
    }
}
