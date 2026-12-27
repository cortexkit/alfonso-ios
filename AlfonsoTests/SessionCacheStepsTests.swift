import Foundation
import Testing
@testable import Alfonso

/// How `SessionCacheSteps` follows one session's feed.
///
/// Every test drives a `ScriptedFeedClient`, which serves a real feed in
/// miniature: rows in cursor order, and a filtered read that returns only the
/// rows after the cursor asked for. So a store that reads from the wrong place
/// gets the wrong rows, which is what lets these tests catch it. The single
/// session followed is `opencode`/`ses_demo01`, and a `ScriptedFeedClient.Row`
/// lets another producer's row sit in the same feed.
///
/// The sleeper records delays and only completes those the test permits, so
/// polling cannot race ahead of the test or spin on an instantaneous clock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SessionCacheStepsTests {
    /// A history reply built from astrocyte's published samples.
    ///
    /// The samples are whole frames (`{"result": ...}`), so each is unwrapped
    /// the way the transport hands a reply to the store: the result member
    /// through `FedManagementClient.decodeReply`, which keeps this operation's
    /// keys exactly as served. The envelope is retargeted to the session under
    /// test; the pinned samples themselves remain unchanged.
    static func history(
        _ sample: String = "reply-row-every-member"
    ) throws -> String {
        let frame = try #require(try JSONSerialization.jsonObject(
            with: UsageCacheStepsVectors.data(sample + ".json")) as? [String: Any])
        let result = try #require(frame["result"])
        let decoded = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": result]),
            method: FedOperation.usageCacheSteps.rawValue)
        var object = try #require(
            try JSONSerialization.jsonObject(with: decoded) as? [String: Any])
        object["harness"] = "opencode"
        object["session"] = "ses_demo01"
        return String(decoding: try JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The three step ids in `reply-row-every-member`, in the order the reply
    /// lists them: the history the default fixture answers with.
    static let historySteps = ["every-0", "every-1", "every-2"]

    /// A store over the scripted computer, allowing its initial feed read.
    private static func makeStore(
        _ client: ScriptedFeedClient, sleeps: Recorder = Recorder()
    ) -> (store: SessionCacheSteps, sleeps: Recorder) {
        client.allowFeedReads()
        let store = SessionCacheSteps(
            client: client, harness: "opencode", session: "ses_demo01",
            sleep: { duration in try await sleeps.record(duration) })
        return (store, sleeps)
    }

    /// Waits for the first feed read and the expected ready rows before a test
    /// changes the feed.
    private static func initiallyReady(
        _ store: SessionCacheSteps, _ client: ScriptedFeedClient, steps: [String]
    ) async -> Bool {
        await WatchTestSupport.eventually {
            !client.feedReads.isEmpty && store.state == .ready && store.steps.map(\.stepRef) == steps
        }
    }

    /// Runs the store until `condition` holds, then cancels it and waits for it
    /// to finish, so every test ends with nothing still running.
    private static func follow(
        _ store: SessionCacheSteps, until condition: @MainActor () async -> Bool
    ) async -> Bool {
        let run = Task { await store.run() }
        defer { run.cancel() }
        let reached = await WatchTestSupport.eventually(condition)
        run.cancel()
        await run.value
        return reached
    }

    /// The subscription opens before the first read, so a step committed while
    /// the first reads run is announced rather than lost.
    @Test func theSubscriptionOpensBeforeTheFirstRead() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(ScriptedWatch())])

        let (store, _) = Self.makeStore(client)
        _ = await Self.follow(store) { store.state == .ready }

        #expect(client.calls.map(\.method).prefix(3) == [
            FedOperation.usageStepsSubscribe.rawValue,
            FedOperation.usageCacheSteps.rawValue,
            FedOperation.usageStepsRead.rawValue,
        ])
        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_1"])
    }

    /// A notice says new steps exist up to its `through`, so the read starts
    /// where the last one stopped, not past the newest step it announces.
    @Test func aNoticeReadsFromTheHeldCursorSoEveryStepItCoversArrives() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        // Two steps are committed after the read, and one notice announces both.
        client.allowFeedReads()
        client.append(feed: [
            ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000),
            ScriptedFeedClient.Row("c0000112", "msg_3", at: 1_792_880_002_000),
        ])
        watch.send(.notice(Data(#"{"through":"c0000112"}"#.utf8)))
        let arrived = await WatchTestSupport.eventually { store.steps.count == 6 }
        run.cancel()
        await run.value

        #expect(arrived, "both steps the notice covers must arrive")
        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2", "msg_3"])
        #expect(client.feedReadCursors == [nil, "c0000110"],
                "the notice's read starts at the cursor held")
    }

    /// An equal notice is consumed without reading, before the terminal event.
    @Test func aNoticeThatAnnouncesNothingCostsNoRead() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))
        watch.send(.notice(Data(#"{"through":"c0000110"}"#.utf8)))
        watch.send(.ended(ManagementWatchEnd(
            reason: ManagementWatchEnd.moduleError, moduleErrorCode: "not_permitted")))
        #expect(await WatchTestSupport.eventually { store.state == .unavailable(.notPermitted) })
        run.cancel()
        await run.value
        #expect(client.feedReads.count == 1, "a notice with nothing new costs no read")
    }

    /// A filtered page can hold none of this session's rows while the feed moves
    /// on: the next read starts where that page stopped, so it never rescans
    /// another agent's rows.
    @Test func aFilteredReadDoesNotRescanOtherAgentsRows() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        // Only other agents' steps, up to c0001119.
        let otherAgents = (0..<20).map { index in
            ScriptedFeedClient.Row(
                String(format: "c%07d", 1_100 + index), "other_\(index)",
                at: 1_792_880_001_000 + Int64(index), harness: "codex", session: "ses_other")
        }
        client.script(feed: otherAgents)
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps))
        #expect(store.steps.map(\.stepRef) == Self.historySteps)

        // A step of this session lands after all of them.
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0001120", "msg_late", at: 1_792_880_002_000)])
        watch.send(.notice(Data(#"{"through":"c0001120"}"#.utf8)))
        #expect(await WatchTestSupport.eventually {
            store.steps.map(\.stepRef) == Self.historySteps + ["msg_late"]
        })

        // The empty page reached through, so the live read starts after all
        // twenty other-agent rows rather than scanning them again.
        #expect(client.feedReadCursors.last == "c0001119",
                "the read that brings the session's step starts after the other agents' rows")
        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_late"])

        run.cancel()
        await run.value
    }

    /// A notice is a small announcement: one read, and every read names the
    /// session so the rows returned are that session's.
    @Test func aNoticeCostsOneReadThatKeepsTheSessionFilter() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000)])
        watch.send(.notice(Data(#"{"through":"c0000111"}"#.utf8)))

        let read = await WatchTestSupport.eventually {
            client.feedReads.count == 2
                && store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2"]
        }
        #expect(read, "a notice costs one more read")
        run.cancel()
        await run.value
        let noticeRead = try #require(client.feedReads.last)
        #expect(noticeRead.body.contains(#""harness":"opencode""#))
        #expect(noticeRead.body.contains(#""session":"ses_demo01""#),
                "every read names the session, so no read can return another session's rows")
        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2"])
    }

    /// Both a final empty page's through and an intermediate empty page's next
    /// advance the cursor, even though neither contributes a visible row.
    @Test func emptyPagesStillAdvanceTheHeldCursorAndFollowNext() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row(
            "c0000110", "other_1", harness: "codex", session: "other")])
        client.setScanLimit(1)
        client.script(subscribes: [.watch(watch)])
        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps))

        client.allowFeedReads(2)
        client.append(feed: [
            ScriptedFeedClient.Row("c0000111", "other_2", harness: "codex", session: "other"),
            ScriptedFeedClient.Row("c0000112", "msg_2"),
        ])
        watch.send(.notice(Data(#"{"through":"c0000112"}"#.utf8)))
        #expect(await WatchTestSupport.eventually {
            store.steps.map(\.stepRef) == Self.historySteps + ["msg_2"]
        })

        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000113", "msg_3")])
        watch.send(.notice(Data(#"{"through":"c0000113"}"#.utf8)))
        #expect(await WatchTestSupport.eventually {
            store.steps.map(\.stepRef) == Self.historySteps + ["msg_2", "msg_3"]
        })
        run.cancel()
        await run.value
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000111", "c0000112"])
    }

    /// A notice arriving after a reply's snapshot but before it returns must
    /// cause one more read, without overlapping the read already in flight.
    @Test func noticesDuringAReadNeverOverlapReads() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2")])
        let gate = client.holdNextFeedRead()
        watch.send(.notice(Data(#"{"through":"c0000111"}"#.utf8)))
        #expect(await WatchTestSupport.eventually {
            client.feedReads.count == 2 && client.heldFeedReads == 1
        })

        // This commit cannot be in the held reply: its through is c0000111.
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000112", "msg_3")])
        watch.send(.notice(Data(#"{"through":"c0000112"}"#.utf8)))
        gate.release()
        #expect(await WatchTestSupport.eventually {
            store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2", "msg_3"]
                && client.activeFeedReads == 0
        })
        run.cancel()
        await run.value

        #expect(client.maximumConcurrentFeedReads == 1)
        #expect(client.subscribeAttempts == 1)
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000111"])
    }

    /// A `lagged` end reopens the subscription and reads from the cursor held.
    @Test func laggedReopensAndReadsFromTheHeldCursor() async throws {
        let client = ScriptedFeedClient()
        let first = ScriptedWatch()
        let second = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(first), .watch(second)])

        let (store, sleeps) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        // The step committed while the subscriber was falling behind.
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000)])
        first.send(.ended(ManagementWatchEnd(
            reason: ManagementWatchEnd.moduleError, moduleErrorCode: "lagged")))
        #expect(await WatchTestSupport.eventually { store.steps.count == 5 })
        #expect(await WatchTestSupport.eventually { client.subscribeAttempts == 2 })

        run.cancel()
        await run.value
        #expect(client.feedReadCursors.suffix(1) == ["c0000110"],
                "the flush after the reconnect starts at the cursor held")
        #expect(sleeps.waited.contains(SessionCacheSteps.reconnectReadDelay))
    }

    /// Expired rows are recovered from history, not by rereading at the
    /// refusal's through: that cursor already covers every committed row.
    @Test func cursorExpiredReloadsHistoryThenReadsFromTheRefusalsThrough() async throws {
        let client = ScriptedFeedClient()
        let history = try Self.history()
        var refreshed = try #require(try JSONSerialization.jsonObject(
            with: Data(history.utf8)) as? [String: Any])
        var steps = try #require(refreshed["steps"] as? [[String: Any]])
        steps.append([
            "cursor": 12, "step_ref": "msg_2", "occurred_at_ms": 1_792_880_001_000,
            "prompt": 42, "verdict": "stable", "prompt_dropped": false,
        ])
        refreshed["steps"] = steps
        client.script(history: [history, String(decoding: try JSONSerialization.data(
            withJSONObject: refreshed), as: UTF8.self)])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        let watch = ScriptedWatch()
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        client.allowFeedReads(2)
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2")])
        client.setKeepsFrom("c0000111")
        watch.send(.notice(Data(#"{"through":"c0000111"}"#.utf8)))
        #expect(await WatchTestSupport.eventually {
            client.feedReads.count == 3 && store.through == "c0000111"
                && store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2"]
        })
        run.cancel()
        await run.value

        #expect(client.calls.map(\.method) == [
            FedOperation.usageStepsSubscribe.rawValue, FedOperation.usageCacheSteps.rawValue,
            FedOperation.usageStepsRead.rawValue, FedOperation.usageStepsRead.rawValue,
            FedOperation.usageCacheSteps.rawValue, FedOperation.usageStepsRead.rawValue,
        ])
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000111"])
        let recovered = try #require(store.steps.last { $0.stepRef == "msg_2" })
        #expect(recovered.historyCursor == 12)
        #expect(recovered.cursor == nil, "the row was recovered from history, not the exhausted feed")
        #expect(store.state == .ready)
    }

    /// A filtered read refused `malformed` means the provider cannot filter, so
    /// the session is shown as unavailable and no unfiltered read is ever sent:
    /// those rows belong to every agent.
    @Test func malformedOnAFilteredReadShowsUnavailableAndSendsNoUnfilteredRead() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feedRefusals: [.code("malformed")])
        client.script(subscribes: [.watch(ScriptedWatch())])

        let (store, _) = Self.makeStore(client)
        await store.run()

        #expect(store.state == .unavailable(.cannotFilterBySession))
        #expect(store.steps.map(\.stepRef) == Self.historySteps, "no feed row may be shown")
        for read in client.feedReads {
            #expect(read.body.contains(#""harness":"opencode""#),
                    "every read names the session, so none is an unfiltered read")
            #expect(read.body.contains(#""session":"ses_demo01""#))
        }
        #expect(client.feedReads.count == 1, "the store stops rather than retrying a refusal")
    }

    /// The provider's `not_permitted` refusal means this computer does not
    /// accept the phone's route for the feed.
    @Test func notPermittedShowsUnavailable() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feedRefusals: [.code("not_permitted")])
        client.script(subscribes: [.watch(ScriptedWatch())])

        let (store, _) = Self.makeStore(client)
        await store.run()

        #expect(store.state == .unavailable(.notPermitted))
    }

    /// A refused subscription falls back to reading every five seconds, with
    /// the same filter, rather than giving up on the session.
    @Test func aRefusedSubscriptionFallsBackToReadingEveryFiveSeconds() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000100", "msg_0", at: 1_792_879_999_000)])
        client.script(subscribes: [.refused(reason: ManagementWatchEnd.notExposed)])

        client.allowFeedReads(2)
        let (store, sleeps) = Self.makeStore(client, sleeps: Recorder(allowedWaits: 2))
        let run = Task { await store.run() }
        defer { run.cancel() }
        let polled = await WatchTestSupport.eventually {
            client.feedReads.count == 3 && sleeps.count(of: .seconds(5)) == 3
                && store.state == .ready
        }
        run.cancel()
        await run.value

        #expect(polled, "the fallback waits five seconds between reads")
        #expect(client.subscribeAttempts == 1, "a refused subscription is not reopened")
        #expect(client.feedReads.count >= 3, "the fallback keeps reading")
        for read in client.feedReads {
            #expect(read.body.contains(#""session":"ses_demo01""#))
        }
        #expect(sleeps.waited.allSatisfy { $0 == SessionCacheSteps.pollInterval })
    }

    /// A watch the computer ends because it stops serving it leaves the store
    /// reading on a timer, not stopped with the session frozen on screen.
    @Test func aWatchEndedAsNotServedFallsBackToPolling() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        // Polling starts by reading history again, as it does on any computer
        // without a working subscription.
        client.script(history: [try Self.history(), try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])
        let (store, sleeps) = Self.makeStore(client, sleeps: Recorder(allowedWaits: 1))
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        client.allowFeedReads(2)
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000)])
        watch.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)))
        let polled = await WatchTestSupport.eventually {
            client.feedReads.count == 3 && store.steps.map(\.stepRef).last == "msg_2"
        }
        run.cancel()
        await run.value

        #expect(polled, "the store stopped reading after the watch ended")
        #expect(client.subscribeAttempts == 1, "a watch the computer stopped serving is not reopened")
        #expect(sleeps.waited.allSatisfy { $0 == SessionCacheSteps.pollInterval })
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000111"])
    }

    /// A computer whose catalog offers the feed read but not the subscription
    /// still shows the session, read every few seconds.
    @Test func aComputerWithoutTheSubscriptionStillReadsTheFeed() async throws {
        let client = ScriptedFeedClient()
        client.setNotOffered(.usageStepsSubscribe)
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.refused(reason: ManagementWatchEnd.notExposed)])
        let (store, _) = Self.makeStore(client, sleeps: Recorder(allowedWaits: 0))

        let ready = await Self.follow(store) {
            store.state == .ready && store.steps.map(\.stepRef) == Self.historySteps + ["msg_1"]
        }

        #expect(ready, "the session was shown as not offered")
        #expect(store.state != .unavailable(.notOffered))
    }

    /// After the subscription reconnects, the store reads again once the step a
    /// just-finished runner announced has had time to be committed.
    @Test func aReconnectReadsAgainAfterTheDelay() async throws {
        let client = ScriptedFeedClient()
        let first = ScriptedWatch()
        let second = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(first), .watch(second)])

        let (store, sleeps) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        // The step committed while the subscription was down.
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000)])
        // The provider stopping ends the watch with no error of its own.
        first.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        #expect(await WatchTestSupport.eventually { client.subscribeAttempts == 2 })
        #expect(await WatchTestSupport.eventually { store.steps.count == 5 })
        #expect(sleeps.waited.contains(SessionCacheSteps.reconnectReadDelay))

        run.cancel()
        await run.value
        #expect(client.feedReadCursors.suffix(1) == ["c0000110"])
    }

    /// Two watches ending without a notice switch to polling rather than an
    /// unbounded series of subscriptions that cannot deliver anything.
    @Test func repeatedEmptySubscriptionsFallBackToPolling() async throws {
        let client = ScriptedFeedClient()
        let first = ScriptedWatch()
        let second = ScriptedWatch()
        client.script(history: [try Self.history(), try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(first), .watch(second), .watch(ScriptedWatch())])
        let (store, sleeps) = Self.makeStore(client, sleeps: Recorder(allowedWaits: 2))
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))

        client.allowFeedReads()
        first.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        #expect(await WatchTestSupport.eventually { client.feedReads.count == 2 })
        client.allowFeedReads(2)
        second.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)))
        #expect(await WatchTestSupport.eventually {
            client.feedReads.count == 4 && sleeps.waited.contains(SessionCacheSteps.pollInterval)
        })
        run.cancel()
        await run.value
        #expect(client.subscribeAttempts == 3)
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000110", "c0000110"])
        #expect(sleeps.waited == [
            SessionCacheSteps.reconnectReadDelay, SessionCacheSteps.reconnectReadDelay,
            SessionCacheSteps.pollInterval,
        ])
    }

    /// Cancelling `run()` ends everything: the subscription is cancelled, no
    /// further read is sent, and a provider's `cancelled` answer is never a
    /// failure.
    @Test func cancellingRunEndsEverything() async throws {
        let client = ScriptedFeedClient()
        let watch = ScriptedWatch()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_1"]))
        let readsWhenReady = client.feedReads.count

        run.cancel()
        await run.value
        #expect(watch.readerStopped || watch.cancelCalled, "the subscription is closed")

        // The provider's answer to the cancel arrives afterwards and changes
        // nothing: no read follows it, and the state stays as the session was.
        watch.send(.ended(ManagementWatchEnd(
            reason: ManagementWatchEnd.moduleError, moduleErrorCode: "cancelled")))
        #expect(client.feedReads.count == readsWhenReady)
        #expect(store.state == .ready)
    }

    /// Coming back to the page reads only what happened meanwhile, not the
    /// history and the whole feed again.
    @Test func aLaterRunGoesOnWhereTheLastOneStopped() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_1")])
        let (store, _) = Self.makeStore(client)
        #expect(await Self.follow(store) { store.steps.count == 4 })

        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000)])
        client.allowFeedReads()
        #expect(await Self.follow(store) { store.steps.count == 5 })

        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_1", "msg_2"])
        #expect(client.historyReads.count == 1)
        #expect(client.feedReadCursors == [nil, "c0000110"])
    }

    /// The panel behind the creature needs one model name, so it asks for one step.
    @Test func thePanelReadsOneStepForTheModel() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        let panel = CreaturePanelModel(client: client, agentID: "agent_demo", harness: "opencode", session: "ses_demo01",
                                       runner: { nil }, modelNames: nil)
        await panel.panelOpened()
        #expect(panel.lastRun != nil)
        #expect(client.historyReads.map { $0.object["limit"] as? Int } == [1])
    }

    /// A feed with no row for the session still answers the history, and the
    /// session reads as ready rather than unavailable: it simply has no step in
    /// the feed.
    @Test func anEmptyFeedIsReady() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        // Only another agent's rows: nothing of this session's is in the feed.
        client.script(feed: [ScriptedFeedClient.Row(
            "c0000110", "other_1", harness: "codex", session: "ses_other")])
        client.script(subscribes: [.watch(ScriptedWatch())])

        let (store, _) = Self.makeStore(client)
        #expect(store.state == .loading)
        let run = Task { await store.run() }
        defer { run.cancel() }
        #expect(await WatchTestSupport.eventually { store.state == .ready })
        run.cancel()
        await run.value
        #expect(store.steps.map(\.stepRef) == Self.historySteps,
                "no other agent's row may be shown as this session's")
    }

    /// A computer whose catalog lacks the read shows the session as not
    /// available, without sending anything.
    @Test func aComputerWithoutTheReadsShowsNotOffered() async throws {
        let client = ScriptedFeedClient()
        client.setAvailable(false)

        let (store, _) = Self.makeStore(client)
        await store.run()
        #expect(store.state == .unavailable(.notOffered))
        #expect(client.calls.isEmpty)
    }

    /// A feed page's `next` is followed until it is null, and the pages' rows
    /// join the history's on step identity: the feed's row wins for the same
    /// step, because it is the newer one.
    @Test func pagesAreFollowedAndJoinHistoryOnStepIdentity() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        // Three one-row pages include two revisions of history's first step.
        // The last arrival wins even though its occurrence timestamp is older.
        client.script(feed: [
            ScriptedFeedClient.Row("c0000110", "every-0", prompt: 181_200),
            ScriptedFeedClient.Row("c0000111", "msg_2", at: 1_792_880_001_000),
            ScriptedFeedClient.Row("c0000112", "every-0", at: 1, prompt: 777),
        ])
        client.setPageLimit(1)
        client.allowFeedReads(2)
        client.script(subscribes: [.watch(ScriptedWatch())])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        let arrived = await WatchTestSupport.eventually {
            store.steps.count == 4 && store.steps.first?.cursor == "c0000112"
        }
        run.cancel()
        await run.value

        #expect(arrived, "all pages are read until next is null")
        #expect(client.feedReadCursors == [nil, "c0000110", "c0000111"],
                "the second page starts where the first one left off")
        #expect(store.steps.map(\.stepRef) == Self.historySteps + ["msg_2"],
                "the history's steps come first, then the feed's, the last row per step winning")
        let joined = try #require(store.steps.last { $0.stepRef == "every-0" })
        #expect(joined.cursor == "c0000112", "the last arrival supersedes both earlier versions")
        #expect(joined.historyCursor == nil)
        #expect(joined.prompt == 777)
        #expect(store.state == .ready)
    }

    /// A history step's cursor is astrocyte's durable integer, a different space
    /// from the feed's opaque `cN` cursor: it stays on the row, and a feed read
    /// never sends it as `after`.
    @Test func aHistoryCursorIsNeverSentAsAFeedCursor() async throws {
        let client = ScriptedFeedClient()
        client.script(history: [try Self.history()])
        client.script(feed: [ScriptedFeedClient.Row("c0000110", "msg_new")])
        let watch = ScriptedWatch()
        client.script(subscribes: [.watch(watch)])

        let (store, _) = Self.makeStore(client)
        let run = Task { await store.run() }
        defer { run.cancel() }
        try #require(await Self.initiallyReady(store, client, steps: Self.historySteps + ["msg_new"]))
        client.allowFeedReads()
        client.append(feed: [ScriptedFeedClient.Row("c0000111", "msg_later")])
        watch.send(.notice(Data(#"{"through":"c0000111"}"#.utf8)))
        #expect(await WatchTestSupport.eventually { store.steps.count == 5 })
        run.cancel()
        await run.value

        #expect(client.feedReadCursors == [nil, "c0000110"])
        let oldest = try #require(store.steps.first { $0.stepRef == "every-0" })
        #expect(oldest.historyCursor == 9, "the history's integer cursor stays on the row")
        #expect(oldest.cursor == nil)
        // The sample's cursors are 9, 10 and 11; no feed read may carry one.
        for read in client.feedReads {
            for historyCursor in [#""after":9"#, #""after":10"#, #""after":11"#] {
                #expect(read.body.contains(historyCursor) == false,
                        "a history cursor is never a feed cursor")
            }
        }
    }

    /// The fake fills limits with matches, follows the scanned position, and
    /// excludes expired rows even when a caller starts without a cursor.
    @Test func theFakeModelsFilteredLimitsAndRetention() async throws {
        let client = ScriptedFeedClient()
        client.script(feed: [
            ScriptedFeedClient.Row("a", "other_1", harness: "codex", session: "other"),
            ScriptedFeedClient.Row("b", "match_1"),
            ScriptedFeedClient.Row("c", "other_2", harness: "codex", session: "other"),
            ScriptedFeedClient.Row("d", "match_2"),
            ScriptedFeedClient.Row("e", "other_3", harness: "codex", session: "other"),
        ])
        client.allowFeedReads(5)
        let request = UsageStepsRequest.session("opencode", "ses_demo01", limit: 1)
        let first = try await client.usageStepsRead(request)
        #expect(first.rows.map(\.stepRef) == ["match_1"])
        #expect(first.next == "b")
        #expect(first.through == "e")

        let second = try await client.usageStepsRead(request.withAfter(first.next))
        #expect(second.rows.map(\.stepRef) == ["match_2"])
        #expect(second.next == "d")
        let last = try await client.usageStepsRead(request.withAfter(second.next))
        #expect(last.rows.isEmpty)
        #expect(last.next == nil)
        #expect(last.through == "e")

        client.setKeepsFrom("d")
        let retained = try await client.usageStepsRead(request)
        #expect(retained.rows.map(\.stepRef) == ["match_2"])
        do {
            _ = try await client.usageStepsRead(request.withAfter("b"))
            Issue.record("A cursor older than retention must be refused")
        } catch {
            #expect(error.usageStepsRefusalCode == "cursor_expired")
            #expect(error.usageStepsRefusalThrough == "e")
        }
    }
}

/// Records waits, completing only a bounded number. Later waits stay suspended
/// until cancellation, keeping timer-driven reads under the test's control.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    private var allowedWaits: Int

    init(allowedWaits: Int = 1) { self.allowedWaits = allowedWaits }

    func record(_ duration: Duration) async throws {
        let permitted = lock.withLock {
            recorded.append(duration)
            guard allowedWaits > 0 else { return false }
            allowedWaits -= 1
            return true
        }
        if !permitted { try await ScriptedFeedClient.ReadGate().wait() }
    }

    var waited: [Duration] { lock.withLock { recorded } }

    func count(of duration: Duration) -> Int { waited.count { $0 == duration } }
}
