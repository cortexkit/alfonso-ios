import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

// The pipeline's applied behaviour: one door for every source, idempotent,
// order-tolerant, and reacting according to whether the reader is looking at
// the ask the change is about.

@Suite @MainActor struct LiveUpdateHubTests {

    private struct Rig {
        let client: LiveUpdateTestClient
        let toasts: ToastCenter
        let hub: LiveUpdateHub
        let store: AskListViewModel
    }

    /// Builds a hub wired to a scripted server and its store. The toast
    /// lifetime is long enough that no test races an expiry it did not ask
    /// for.
    private func rig(recordJSON: String = "null") -> Rig {
        let client = LiveUpdateTestClient(recordJSON: recordJSON)
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        let store = AskListViewModel(client: client)
        hub.attach(store: store)
        return Rig(client: client, toasts: toasts, hub: hub, store: store)
    }

    // MARK: Idempotence — the same change arriving twice

    @Test func theSameEventTwiceAppliesOnce() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))

        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))

        // One announcement, one fetch: push and poll both seeing the same
        // change must present once.
        #expect(rig.toasts.presentations == 1)
        #expect(await rig.client.getCalls == 1)
        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == true)
    }

    @Test func theSameChangeFromTwoSourcesPresentsOneToast() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))

        // The push arrives first...
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        let firstToast = rig.toasts.current?.id
        // ...and the poll observes the same change moments later, carrying the
        // same stamp (the ask's asked_at, which both sources read).
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))

        #expect(rig.toasts.current?.id == firstToast)
        #expect(rig.toasts.presentations == 1)
    }

    // MARK: Order tolerance — an older truth must not overwrite a newer one

    @Test func aStaleSettleLosesToAFetchedPendingRecord() async {
        // The server still holds a pending ask; an event claims it settled.
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", thread: [5_000]))
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        // The fetch wins: no auto-leave, no toast, the record stays.
        #expect(rig.store.goneAsk == nil)
        #expect(rig.toasts.current == nil)
        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == true)
    }

    @Test func anAnswerToAnOlderRevisionLeavesTheReopenedAskBannerInPlace() async throws {
        let reopened = #"{"requestID":"ask_a","question":"A test ask.","askedAt":1000,"revision":2}"#
        let rig = rig(recordJSON: reopened)
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        let banner = try #require(rig.toasts.current)

        await rig.client.setRecord(LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        #expect(await rig.client.getCalls == 2)
        #expect(rig.store.liveRecord(for: "ask_a")?.revision == 2)
        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == true)
        #expect(rig.toasts.current?.id == banner.id)
        #expect(rig.toasts.presentations == 1)
    }

    @Test func anEventOlderThanTheFetchedRecordIsDropped() async {
        // The fetched record's thread already carries stamp 5_000...
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", thread: [5_000]))
        rig.hub.focus("ask_a")
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        let fetches = await rig.client.getCalls

        // ...so a thread-update stamped BEFORE it — a late arrival from a
        // racing source — does nothing: no fetch, no announcement, no leave.
        await rig.hub.deliverAndWait(.askThreadAppended(requestID: "ask_a", eventAtMs: 4_999))
        #expect(await rig.client.getCalls == fetches)
        #expect(rig.toasts.current == nil)
        #expect(rig.store.goneAsk == nil)
    }

    @Test func aLaterTruthStillOverwritesAnEarlierOne() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", thread: [5_000]))
        await rig.hub.deliverAndWait(.askThreadAppended(requestID: "ask_a", eventAtMs: 5_000))

        // The server moves on; a newer event refetches and the newer record
        // lands.
        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == false)
        #expect(rig.store.isLocallyCompleted("ask_a"))
    }

    // MARK: The reaction rule

    @Test func aGoneFocusedAskSignalsTheLeaveWithAnExplanation() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        let gone = try #require(rig.store.goneAsk)
        #expect(gone.requestID == "ask_a")
        #expect(gone.explanation == "This ask was withdrawn.")
        // The toast says why, and carries no action: the reader is being taken
        // OFF this screen, not invited back to it.
        #expect(rig.toasts.current?.text == "This ask was withdrawn.")
        #expect(rig.toasts.current?.route == nil)
        // It names the ask that left, as every notice about an ask does.
        let subject = try #require(rig.toasts.current?.subject, "the notice didn't say which ask left")
        #expect(subject.requestID == "ask_a")
        #expect(subject.headline == "Withdrawn")
        #expect(subject.question == "A test ask.")
        // The ask left the pending list and is no longer answerable.
        #expect(rig.store.isLocallyCompleted("ask_a"))
    }

    /// The daemon records an answer and announces the settle — by push and by
    /// the next poll — while the answer's own reply is still travelling back.
    /// The pipeline observing that settle must know it is this device's own,
    /// or the reader is thrown off the ask they just answered with a toast
    /// saying someone else did it.
    @Test func thisDevicesOwnSettleIsNotAnnouncedWhileItsReplyIsInFlight() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.store.refresh()
        rig.hub.focus("ask_a")

        // Arm and send. The persist call parks on the wire.
        await rig.client.holdPersistReplies()
        rig.store.armAnswer("yes", requestID: "ask_a", expectedRevision: 1)
        let send = Task { @MainActor in
            _ = await rig.store.submitAnswer("yes", requestID: "ask_a", expectedRevision: 1)
        }
        // Wait until the call has actually left: the guard must already hold.
        var calls = 0
        for _ in 0..<200 where calls == 0 {
            calls = await rig.client.persistCalls
            if calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(calls == 1)

        // The settle lands from the pipeline before the reply returns.
        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 5_000))
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 5_000))

        #expect(rig.store.goneAsk == nil, "the reader was thrown off the ask they answered")
        #expect(rig.toasts.current == nil, "this device's own answer was announced as someone else's")

        await rig.client.releasePersistReply()
        await send.value
        #expect(rig.store.isLocallyCompleted("ask_a"))
    }

    @Test func aVanishedFocusedAskSaysItIsNoLongerOpen() async {
        let rig = rig(recordJSON: "null")
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        #expect(rig.store.goneAsk?.explanation == "This ask is no longer open.")
        #expect(rig.toasts.current?.text == "This ask is no longer open.")
    }

    /// The read finds no trace of the ask, but the phone held it: the notice
    /// still names the ask that left, from the copy the phone held.
    @Test func aVanishedFocusedAskIsNamedFromTheCopyHeld() async throws {
        let pending = LiveUpdateTestRecords.pending(id: "ask_a", session: "s")
        let rig = rig(recordJSON: pending)
        await rig.client.setPendingList(#"{"asks":["# + pending + "]}")
        await rig.store.refresh()
        try #require(rig.store.asks.contains { $0.requestID == "ask_a" }, "setup: the phone never held the ask")
        rig.hub.focus("ask_a")
        await rig.client.setRecord("null")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        let toast = try #require(rig.toasts.current)
        #expect(toast.text == "This ask is no longer open.")
        #expect(toast.subject?.headline == "No longer open")
        #expect(toast.subject?.question == "A test ask.", "the notice didn't name the ask the phone held")
        #expect(toast.route == nil)
    }

    /// Opening an ask puts away a notice about it: the reader is now where
    /// its news is, and the notice would cover the question.
    @Test func openingAnAskPutsAwayTheNoticeAboutIt() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        #expect(rig.toasts.current?.requestID == "ask_a", "setup: no notice about the ask")

        rig.hub.focus("ask_a")

        #expect(rig.toasts.current == nil, "the notice stayed over the ask it announced")
    }

    /// A notice about another ask is news the open page doesn't show, so it
    /// stays.
    @Test func openingAnAskLeavesTheNoticeAboutAnother() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))

        rig.hub.focus("ask_b")

        #expect(rig.toasts.current?.requestID == "ask_a", "opening one ask put away the news of another")
    }

    @Test func aChangeElsewhereToastsWithAnAction() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        // No focus: the reader is somewhere else.

        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))

        #expect(rig.toasts.current?.text == "New ask waiting.")
        // The View button opens the ask by its id, so it needs nothing from
        // the fleet: the ask's own id is the whole route.
        #expect(rig.toasts.current?.route == ToastRoute(ask: AskRoute(requestID: "ask_a")))
        #expect(rig.store.goneAsk == nil)
    }

    @Test func aFocusedChangeRefreshesWithoutAToast() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", thread: [5_000]))
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askThreadAppended(requestID: "ask_a", eventAtMs: 5_000))

        // Looking at it and it still exists: refreshed in place, nothing
        // announced, no leave signalled.
        #expect(rig.store.liveRecord(for: "ask_a")?.thread?.count == 1)
        #expect(rig.toasts.current == nil)
        #expect(rig.store.goneAsk == nil)
    }

    @Test func anOffscreenAnswerFromPushClearsItsBanner() async throws {
        let id = "ask_a"
        let pending = LiveUpdateTestRecords.pending(id: id)
        let rig = rig(recordJSON: pending)
        let bridge = LiveUpdateBridge()
        bridge.hub = rig.hub
        await rig.client.setPendingList("{\"asks\":[\(pending)]}")
        await rig.store.refresh()
        try #require(rig.store.asks.map(\.requestID) == [id])
        await rig.hub.deliverAndWait(.askAppeared(requestID: id, eventAtMs: 1_000))
        let banner = try #require(rig.toasts.current)
        try #require(banner.requestID == id)

        await rig.client.setRecord(LiveUpdateTestRecords.resolved(id: id, answeredAt: 9_000))
        _ = await bridge.deliverAndWait(.askResolved(requestID: id, eventAtMs: 999))
        #expect(rig.toasts.current?.id == banner.id, "a stale push cleared a pending ask's banner")
        #expect(rig.store.asks.map(\.requestID) == [id])

        let answer = try #require(LiveEvent.fromPushKind(
            PushPayloadKeys.kindAskResolved, requestID: id, eventAtMs: 8_000))
        _ = await bridge.deliverAndWait(answer)

        #expect(rig.store.asks.isEmpty)
        #expect(rig.store.liveRecord(for: id)?.answer == "An answer.")
        #expect(rig.store.goneAsk == nil)
        #expect(rig.toasts.current == nil, "the answered ask still has a banner")
        #expect(rig.toasts.presentations == 1, "the answer presented a new notice")

        // Even a follow-up newer than the push is stale against the fetched answer.
        _ = await bridge.deliverAndWait(answer)
        _ = await bridge.deliverAndWait(.askThreadAppended(requestID: id, eventAtMs: 8_999))
        #expect(await rig.client.getCalls == 2)
    }

    // MARK: Guards

    @Test func aSettleThisDeviceRecordedIsNotAnnouncedBack() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        // The reader answered here: the store already knows the ask completed.
        rig.store.applyLiveResolution(
            requestID: "ask_a",
            record: LiveUpdateTestRecords.decode(
                LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000)))
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        #expect(rig.store.goneAsk == nil)
        #expect(rig.toasts.current == nil)
    }

    @Test func aFailedRefetchIsNotASettle() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a"))
        await rig.client.setFailGets(true)
        rig.hub.focus("ask_a")

        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        // A read that failed says nothing about the ask: no leave, no toast.
        #expect(rig.store.goneAsk == nil)
        #expect(rig.toasts.current == nil)
    }

    @Test func aSettleIsAnnouncedOnceAcrossSources() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))

        // The push announces the settle...
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))
        #expect(rig.toasts.presentations == 1)

        // ...and the list poll's own observation of it, arriving with a newer
        // stamp, must not announce it again.
        let pollObservation = Int64(Date().timeIntervalSince1970 * 1_000) + 60_000
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: pollObservation))
        #expect(rig.toasts.presentations == 1)
    }

    @Test func defocusClearsAnUnneededGoneSignal() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        rig.hub.focus("ask_a")
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))
        #expect(rig.store.goneAsk != nil)

        rig.hub.defocus("ask_a")
        #expect(rig.store.goneAsk == nil)
    }

    @Test func aDraftPreservedExtendsTheGoneToast() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        rig.hub.focus("ask_a")
        await rig.hub.deliverAndWait(.askResolved(requestID: "ask_a", eventAtMs: 9_000))

        rig.hub.noteDraftPreserved(for: "ask_a")

        // The explanation is extended in place — the reader gets one notice,
        // not a second toast racing the first — and the kept note gets a line
        // of its own under the question.
        #expect(rig.toasts.current?.text
            == "This ask was withdrawn." + LiveUpdateWording.draftPreservedSuffix)
        #expect(rig.toasts.current?.subject?.note == LiveUpdateWording.draftKeptNote)
        #expect(rig.toasts.current?.subject?.question == "A test ask.", "extending the notice lost its ask")
    }

    @Test func eventsForDifferentAsksDoNotInteract() async {
        let client = LiveUpdateTestClient()
        await client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_a", session: "s"), forRequestID: "ask_a")
        await client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", askedAt: 500, session: "s"),
            forRequestID: "ask_b")
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        let store = AskListViewModel(client: client)
        hub.attach(store: store)

        // A high stamp on ask_a raises ask_a's watermark only: ask_b's later
        // event, stamped far lower, still passes and still refetches.
        await hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 9_000))
        await hub.deliverAndWait(.askAppeared(requestID: "ask_b", eventAtMs: 500))

        #expect(store.liveRecord(for: "ask_a") != nil)
        #expect(store.liveRecord(for: "ask_b") != nil)
        #expect(await client.getCalls == 2)
        // The two announcements read the same but open different asks, so
        // the second is new news and replaces the first. The records, not
        // the toast count, prove the watermarks stayed per-ask.
        #expect(toasts.presentations == 2)
        #expect(toasts.current?.route == ToastRoute(ask: AskRoute(requestID: "ask_b")))
    }

    // MARK: One fetch at a time, and failures that are not forgotten

    /// A change whose fetch failed is still announced when the other source
    /// reports it. Push and poll carry the same stamp for the same change, so if
    /// the failed fetch had recorded that stamp as known, the second report would
    /// be dropped as a duplicate and the reader would never hear of the ask.
    @Test func aChangeWhoseFetchFailedIsAnnouncedWhenReportedAgain() async {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.client.failNextGets(1)

        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        #expect(rig.toasts.current == nil)

        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        #expect(await rig.client.getCalls == 2, "the second report of the change was dropped")
        #expect(rig.toasts.current?.text == "New ask waiting.")
    }

    /// The open-detail poll does not read an ask while an event's read of it is
    /// still running: it waits behind that read and then makes its own.
    @Test func thePollDoesNotFetchAlongsideAnEventFetch() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        rig.hub.focus("ask_a")
        await rig.client.holdGets()

        rig.hub.deliver(.askThreadAppended(requestID: "ask_a", eventAtMs: 2_000))
        try await waitFor { await rig.client.getCalls == 1 }

        let poll = Task { @MainActor in await rig.hub.pollFocusedAsk("ask_a") }
        // Give a concurrent read every chance to start. A correct pipeline has
        // nothing to start, so this cannot be waited on positively.
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.client.getCalls == 1, "the poll read the ask while another read was running")

        await rig.client.releaseGets()
        await poll.value
        #expect(await rig.client.maxConcurrentGets == 1)
        // The poll still made its own read, after the event's one.
        #expect(await rig.client.getCalls == 2)
    }

    /// An event arriving while a read is running is not lost when that read fails:
    /// it arrived after the read started, so it gets a read of its own.
    @Test func anEventQueuedBehindAFailedFetchIsStillFetched() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.client.holdGets()
        await rig.client.failNextGets(1)

        rig.hub.deliver(.askThreadAppended(requestID: "ask_a", eventAtMs: 1_000))
        try await waitFor { await rig.client.getCalls == 1 }
        rig.hub.deliver(.askAppeared(requestID: "ask_a", eventAtMs: 2_000))

        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(await rig.client.getCalls == 2, "the event queued behind the failed read was dropped")
        #expect(rig.toasts.current?.text == "New ask waiting.")
    }

    @Test func anInactiveTriggerAppliesAfterActivationWithoutAToast() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        rig.hub.setActive(false)
        await rig.client.holdGets()
        rig.hub.deliver(.askResolved(requestID: "ask_a", eventAtMs: 9_000))
        try await waitFor { await rig.client.getCalls == 1 }

        rig.hub.setActive(true)
        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == false)
        #expect(rig.toasts.presentations == 0)

        await rig.client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", session: "s"), forRequestID: "ask_b")
        await rig.hub.deliverAndWait(.askAppeared(requestID: "ask_b", eventAtMs: 1_000))
        #expect(rig.store.liveRecord(for: "ask_b")?.isPending == true)
        #expect(rig.toasts.presentations == 1)
        #expect(rig.toasts.current?.subject?.requestID == "ask_b")
    }

    @Test func aFetchApplyingWhileInactiveUpdatesStateWithoutAToast() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        await rig.client.holdGets()
        rig.hub.deliver(.askResolved(requestID: "ask_a", eventAtMs: 9_000))
        try await waitFor { await rig.client.getCalls == 1 }

        rig.hub.setActive(false)
        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == false)
        #expect(rig.toasts.presentations == 0)
    }

    @Test func aFocusedAskKeepsItsGoneExplanationAcrossActivation() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        rig.hub.focus("ask_a")
        rig.hub.setActive(false)
        await rig.client.holdGets()
        rig.hub.deliver(.askResolved(requestID: "ask_a", eventAtMs: 9_000))
        try await waitFor { await rig.client.getCalls == 1 }

        rig.hub.setActive(true)
        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.store.goneAsk?.requestID == "ask_a")
        #expect(rig.store.goneAsk?.explanation == "This ask was answered elsewhere.")
        #expect(rig.toasts.current?.text == rig.store.goneAsk?.explanation)
        #expect(rig.toasts.current?.subject?.headline == "Answered elsewhere")
        #expect(rig.toasts.presentations == 1)

        rig.hub.noteDraftPreserved(for: "ask_a")
        #expect(rig.toasts.current?.text == "This ask was answered elsewhere." + LiveUpdateWording.draftPreservedSuffix)
        #expect(rig.toasts.current?.subject?.note == LiveUpdateWording.draftKeptNote)
    }

    @Test func aNewActiveTriggerQueuedBehindInactiveWorkKeepsItsActivation() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        rig.hub.setActive(false)
        await rig.client.holdGets()
        rig.hub.deliver(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        try await waitFor { await rig.client.getCalls == 1 }
        rig.hub.deliver(.askThreadAppended(requestID: "ask_a", eventAtMs: 2_000))
        rig.hub.setActive(true)
        rig.hub.deliver(.askAppeared(requestID: "ask_a", eventAtMs: 3_000))

        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(await rig.client.getCalls == 2)
        #expect(rig.toasts.presentations == 1)
        #expect(rig.toasts.current?.subject?.requestID == "ask_a")
    }

    @Test func anActiveTriggerCrossingAnActivationBoundaryAppliesWithoutAToast() async throws {
        let rig = rig(recordJSON: LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        await rig.client.holdGets()
        rig.hub.deliver(.askAppeared(requestID: "ask_a", eventAtMs: 1_000))
        try await waitFor { await rig.client.getCalls == 1 }

        rig.hub.setActive(false)
        rig.hub.setActive(true)
        await rig.client.releaseGets()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.store.liveRecord(for: "ask_a")?.isPending == true)
        #expect(rig.toasts.presentations == 0)
    }

    /// Polls a condition that becomes true through work on other tasks.
    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition never became true")
    }
}
