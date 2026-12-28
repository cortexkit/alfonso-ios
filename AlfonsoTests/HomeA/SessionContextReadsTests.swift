import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How the session details page reads Magic Context while it is open.
@MainActor
@Suite(.serialized)
struct SessionContextReadsTests {
    /// A views-form reply explaining versions and reporting missing records.
    static func cacheWhy(explaining versions: [UInt64], missing: [UInt64] = [])
        throws -> MagicContextFakeClient.Answer {
        .reply(try CacheWhyViewVectors.reply(versions: versions, missing: missing))
    }

func makeStore(_ client: MagicContextFakeClient, clock: ContextReadsClock) -> SessionContextReads {
        SessionContextReads(
            client: client, runner: "opencode", harness: "opencode", session: "ses",
            sleep: { clock.sleep($0) }, now: { clock.now })
    }

@Test func cancellingWhileRunnerIsUnknownDoesNotReadAfterConfirmation() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        let identity = PendingLink<String>()
        let store = SessionContextReads(client: client, runnerProvider: { identity.value }, harness: "opencode2", session: "s")
        let waiting = Task { await store.run() }
        try await drain()
        #expect(store.breakdown == .loading)
        #expect(client.calls(.sessionDataRead).isEmpty)
        waiting.cancel()
        await waiting.value
        identity.value = "thalamus-harness"
        try await drain()
        #expect(client.calls(.sessionDataRead).isEmpty)

        let reopened = Task { await store.run() }
        defer { reopened.cancel() }
        try await settle { if case .managed = store.breakdown { true } else { false } }
        #expect(client.calls(.sessionDataRead).count == 1)
        #expect(client.calls(.sessionDataRead).first?.params["session"] as? [String: String] == [
            "runner": "thalamus-harness", "harness": "opencode2", "session": "s",
        ])
    }

@Test(arguments: [("thalamus-harness", "opencode2"), ("thalamus-pi", "pi"), ("opencode", "opencode")])
    func detailsEligibilityAndSearchSendTheSameRunner(identity: (String, String)) async throws {
        let (runner, harness) = identity
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        client.script(.contextCacheWhy, [try Self.cacheWhy(explaining: [1])])
        client.script(.contextSearch, [.reply(try ChatSearchSamples.reply("context.search/no-hits.json"))])
        let store = SessionContextReads(client: client, runner: runner, harness: harness, session: "s")
        store.noteSteps([CacheStepRow(cause: "view_changed", viewVersion: 1,
                                      harness: harness, session: "s", stepRef: "bust", occurredAtMs: 1,
                                      prompt: 1_000, verdict: "bust", promptDropped: false)])
        let reading = Task { await store.run() }
        defer { reading.cancel() }
        try await settle { store.reasons[1] != nil }
        let availability = ChatSearchAvailability()
        await availability.read(client: client, runner: runner, harness: harness, session: "s")
        #expect(availability.isVisible)
        let search = ChatHistorySearch(client: client, runner: runner, harness: harness, session: "s", availability: availability)
        await search.search("needle")
        #expect(search.state == .ready)
        #expect(client.calls(.sessionDataRead).count == 2, "details and search eligibility each read the breakdown")
        #expect(client.calls(.contextCacheWhy).count == 1)
        #expect(client.calls(.contextSearch).count == 1)
        for call in client.calls {
            let params = call.method == FedOperation.contextSearch.rawValue
                ? try #require(call.params["scope"] as? [String: Any]) : call.params
            #expect(params["session"] as? [String: String] == ["runner": runner, "harness": harness, "session": "s"])
        }
    }

    /// Waits for the store's task to settle on `condition`.
    func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("the store never settled")
    }

    /// Lets the store's task run what it was woken for.
    func drain() async throws {
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
    }

@Test func theBreakdownIsReadOnOpenAndOnlyAgainForANewerStep() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        let clock = ContextReadsClock()
        let store = makeStore(client, clock: clock)
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        let task = Task { await store.run() }
        defer { task.cancel() }

        try await settle { if case .managed = store.breakdown { true } else { false } }
        #expect(client.calls(.sessionDataRead).count == 1)
        let sent = try #require(client.calls(.sessionDataRead).first?.params)
        #expect(sent["if_version"] == nil, "no version was served, so none is sent back")

        // The same steps again, or an older one, read nothing.
        clock.advance(.seconds(60))
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        try await drain()
        store.noteSteps([SessionContextReadsTestsHelpers.step("old", at: 0), SessionContextReadsTestsHelpers.step("a", at: 1)])
        try await drain()
        #expect(client.calls(.sessionDataRead).count == 1)

        // A newer step reads once more.
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1), SessionContextReadsTestsHelpers.step("b", at: 2)])
        try await settle { client.calls(.sessionDataRead).count == 2 }
        #expect(clock.sleeps.isEmpty, "a minute had passed, so nothing waited")
    }

@Test func breakdownReadsAreAtLeastFiveSecondsApart() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        let clock = ContextReadsClock()
        let store = makeStore(client, clock: clock)
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { client.calls(.sessionDataRead).count == 1 }

        clock.advance(.seconds(2))
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        try await settle { client.calls(.sessionDataRead).count == 2 }
        #expect(clock.sleeps == [.seconds(3)], "the read waited out the rest of the five seconds")
    }

@Test func anUnmanagedSessionReadsAsUnmanaged() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply("session_data.read/token-breakdown-unmanaged.json")])
        let store = makeStore(client, clock: ContextReadsClock())
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { store.breakdown == .unmanaged }
    }

    /// An imported chat says that it waits for a message, and is read again with the step that message brings. The same code
    /// without a reason is a short delay.
    /// Magic Context's own answers for such a chat, one for each read.
    @Test func theRecordedWaitsAreToldApartFromAStoreThatIsAway() throws {
        let samples = ServedSampleFolder(name: "mc-app-read-waiting-v1",
                                         manifest: "f99e6e58a5fdb16c0a8bf3e6c73e62b467dac9feba98b89cd0cb37925f34f780")
        try samples.checkManifest()
        for name in ["meta-waits", "token-breakdown-waits", "cache-why-waits"] {
            let method = try #require(try samples.object(name, ["request"])["method"] as? String)
            let answer = try JSONSerialization.data(withJSONObject: samples.object(name, ["response"]))
            let refusal = try #require(throws: (any Error).self, "\(name)") {
                try FedManagementClient.decodeReply(body: answer, method: method)
            }
            #expect(refusal.managementCode == "store_unavailable" && MagicContextReads.waitsForNextMessage(refusal), "\(name)")
        }
    }

@Test func anImportedChatWaitsForItsNextMessage() async throws {
        let client = MagicContextFakeClient()
        func refusal(_ detail: FedJSONValue?) -> MagicContextFakeClient.Answer {
            .refusal(ManagementCallError(message: "The session is ready with its next message.", code: "store_unavailable", detail: detail))
        }
        client.script(.sessionDataRead, [
            refusal(.object(["reason": .string("waits_for_next_message")])), refusal(nil), try SessionContextReadsTestsHelpers.breakdownReply(),
        ])
        let clock = ContextReadsClock()
        let store = makeStore(client, clock: clock)
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { store.breakdown == .waitsForNextMessage }
        #expect(ContextHeaderSummary.quietLine(store.breakdown) == "Context and Memory Manager takes over with your next message.")

        clock.advance(.seconds(60))
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        try await settle { store.breakdown == .failed }
        clock.advance(.seconds(60))
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1), SessionContextReadsTestsHelpers.step("b", at: 2)])
        try await settle { if case .managed = store.breakdown { true } else { false } }
    }

@Test func aLastingRefusalStopsFurtherViewReadsWithoutChangingSteps() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.refusal(try MagicContextSamples.refusal(
            MagicContextSamples.breakdownUnavailable, method: .sessionDataRead))])
        client.script(.contextCacheWhy, [.refusal(ManagementCallError(message: "unavailable", code: "app_op_unavailable"))])
        let store = makeStore(client, clock: ContextReadsClock())
        store.noteSteps([SessionContextReadsTestsHelpers.changedStep(1)])
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { store.breakdown == .unavailable(code: "app_op_unavailable") && store.reasonsUnavailable }
        #expect(store.reasons.isEmpty)

        // A lasting refusal stops lookups even when a different view arrives.
        store.noteSteps([SessionContextReadsTestsHelpers.changedStep(1), SessionContextReadsTestsHelpers.changedStep(2, verdict: "full_bust")])
        try await drain()
        #expect(client.calls(.contextCacheWhy).count == 1)
    }

    /// Distinct changed views are batched, and answered versions are not retried.
    @Test func onlyRewrittenViewsAreAskedAboutInDistinctBatchesOfAHundred() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        let busts = (0..<150).map { SessionContextReadsTestsHelpers.changedStep(UInt64($0), verdict: ["warning", "bust", "full_bust"][$0 % 3]) }
        var repeated = busts[0]
        repeated.stepRef = "same-view-another-step"
        var otherCause = SessionContextReadsTestsHelpers.changedStep(700)
        otherCause.cause = "cache_expired"
        let ignored = [SessionContextReadsTestsHelpers.step("calm", at: 151), SessionContextReadsTestsHelpers.changedStep(600, verdict: "stable"),
                       SessionContextReadsTestsHelpers.step("legacy-bust", at: 152, verdict: "bust"), otherCause]
        client.script(.contextCacheWhy, [
            try Self.cacheWhy(explaining: Array(0..<99) + [900], missing: [99]),
            try Self.cacheWhy(explaining: Array(100..<150)),
            try Self.cacheWhy(explaining: [200]),
        ])
        let store = makeStore(client, clock: ContextReadsClock())
        store.noteSteps(busts + [repeated] + ignored)
        let task = Task { await store.run() }
        defer { task.cancel() }

        try await settle { store.reasons.count == 149 }
        let asked = client.calls(.contextCacheWhy).map { call in
            call.params["views"] as? [UInt64] ?? []
        }
        #expect(asked.map(\.count) == [100, 50])
        #expect(Array(asked.joined()) == Array(0..<150))
        #expect(asked.allSatisfy { Set($0).count == $0.count && (1...100).contains($0.count) })
        #expect(store.reasons[99] == nil, "a missing version shows no reason")
        #expect(store.reasons[900] == nil, "an unrequested version cannot explain a visible step")
        #expect(client.calls(.contextCacheWhy).allSatisfy { $0.params["producers"] == nil })

        // A new bust is asked about alone.
        store.noteSteps(busts + [repeated] + ignored + [SessionContextReadsTestsHelpers.changedStep(200)])
        try await settle { client.calls(.contextCacheWhy).count == 3 }
        #expect(client.calls(.contextCacheWhy).last?.params["views"] as? [UInt64] == [200])
        try await settle { store.reasons[200] != nil }
    }

    /// A breakdown version, once served, goes back as `if_version`, and a
    /// reply saying nothing changed keeps the breakdown shown.
    @Test func anUnchangedReplyKeepsWhatIsShown() async throws {
        let client = MagicContextFakeClient()
        var served = try #require(
            MagicContextSamples.sample("session_data.read/token-breakdown-provider.json")["response"] as? [String: Any])
        served["version"] = "sd1:abc"
        let unchanged: [String: Any] = ["state": "unchanged", "version": "sd1:abc"]
        func answer(_ object: [String: Any]) throws -> MagicContextFakeClient.Answer {
            .reply(try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: ["result": object]),
                method: FedOperation.sessionDataRead.rawValue))
        }
        client.script(.sessionDataRead, [try answer(served), try answer(unchanged)])
        let clock = ContextReadsClock()
        let store = makeStore(client, clock: clock)
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { if case .managed = store.breakdown { true } else { false } }
        let shown = store.breakdown

        clock.advance(.seconds(10))
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        try await settle { client.calls(.sessionDataRead).count == 2 }
        try await drain()
        #expect(client.calls(.sessionDataRead).last?.params["if_version"] as? String == "sd1:abc")
        #expect(store.breakdown == shown)
    }

    /// Cancelling the page's task ends the store's run.
    @Test func cancellingThePageTaskEndsTheRun() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        let store = makeStore(client, clock: ContextReadsClock())
        let task = Task { await store.run() }
        try await settle { client.calls(.sessionDataRead).count == 1 }
        task.cancel()
        await task.value
        store.noteSteps([SessionContextReadsTestsHelpers.step("late", at: 9)])
        try await drain()
        #expect(client.calls(.sessionDataRead).count == 1)
    }
}

extension SessionContextReadsTests {
    @Test func runnerViewsJoinAndMissingVersionsAreNotRetried() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))])
        client.script(.contextCacheWhy, [.reply(try MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))])
        let clock = ContextReadsClock()
        let store = SessionContextReads(
            client: client, runner: "thalamus-harness", harness: "opencode2", session: "s",
            sleep: { clock.sleep($0) }, now: { clock.now })
        func step(_ view: UInt64, at: Int64) -> CacheStepRow {
            CacheStepRow(cause: "view_changed", viewVersion: view,
                         harness: "opencode2", session: "s", stepRef: "view-\(view)", occurredAtMs: at,
                         prompt: 80, verdict: "bust", promptDropped: false)
        }
        store.noteSteps([step(2, at: 30), step(8, at: 31)])
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { store.reasons[2] != nil && store.breakdown != .loading }
        guard case let .managed(row) = store.breakdown else {
            Issue.record("v4 must leave the mode-3 context managed")
            return
        }
        #expect(row.isManaged)
        #expect(store.reasons.count == 1)
        #expect(store.reasons[2]?.cause == "explicit_flush")
        #expect(store.reasons[8] == nil)
        #expect(client.calls(.contextCacheWhy).count == 1)
        let request = try #require(client.calls(.contextCacheWhy).first)
        #expect(request.params["session"] as? [String: String] == [
            "runner": "thalamus-harness", "harness": "opencode2", "session": "s",
        ])
        #expect(request.params["views"] as? [UInt64] == [2, 8])

        clock.advance(.seconds(10))
        store.noteSteps([step(2, at: 30), step(8, at: 31), step(3, at: 40)])
        try await settle { client.calls(.sessionDataRead).count == 2 }
        try await drain()
        #expect(client.calls(.contextCacheWhy).count == 2)
        #expect(client.calls(.contextCacheWhy).last?.params["views"] as? [UInt64] == [3])
        #expect(!store.reasonsUnavailable)
        #expect(store.reasons.count == 2)
    }

    /// The collection has no unchanged exchange. Construct one with the
    /// published opaque version to check that a reply without a row keeps it.
    @Test func v10UnchangedWithoutARowKeepsTheShownBreakdown() async throws {
        let ready = try MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead)
        let decoded = try MagicContextReads.tokenBreakdown(ready)
        let version = try #require(decoded.version)
        let body: [String: Any] = ["result": [
            "op": "session_data.read", "schema": 1, "section": "token_breakdown",
            "state": "unchanged", "version": version, "as_of_ms": Int64(1_700_000_000_000),
        ]]
        let unchanged = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: body), method: FedOperation.sessionDataRead.rawValue)
        let reply = try MagicContextReads.tokenBreakdown(unchanged)
        #expect(reply.isUnchanged)
        #expect(reply.row == nil)
        #expect(reply.version == version)

        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(ready), .reply(unchanged)])
        let clock = ContextReadsClock()
        let store = SessionContextReads(
            client: client, runner: "thalamus-harness", harness: "opencode2", session: "s",
            sleep: { clock.sleep($0) }, now: { clock.now })
        let task = Task { await store.run() }
        defer { task.cancel() }
        try await settle { store.breakdown != .loading }
        #expect(store.breakdown == .managed(try #require(decoded.row)))
        let shown = store.breakdown
        clock.advance(.seconds(10))
        store.noteSteps([CacheStepRow(harness: "opencode2", session: "s", stepRef: "m4", occurredAtMs: 40,
                                     prompt: 80, verdict: "stable", promptDropped: false)])
        try await settle { client.calls(.sessionDataRead).count == 2 }
        try await drain()
        let sent = try #require(client.calls(.sessionDataRead).last)
        var expected = try #require(MagicContextV10Samples.params("token-breakdown.json") as? [String: Any])
        expected["if_version"] = version
        #expect(NSDictionary(dictionary: sent.params) == NSDictionary(dictionary: expected))
        #expect(store.breakdown == shown)
    }
}
