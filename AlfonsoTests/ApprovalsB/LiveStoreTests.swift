import Foundation
import Observation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

// The store half of the pipeline: records merge on their stamp, a settle
// prunes and blocks, and a part-typed draft survives the auto-leave.

@Suite @MainActor struct LiveStoreTests {
    @Test func oldSettledAskPayloadsDoNotAccumulateWithoutABound() {
        let model = store()
        for index in 0..<512 {
            let id = "old-\(index)"
            model.applyLiveResolution(requestID: id, record: LiveUpdateTestRecords.decode(
                LiveUpdateTestRecords.resolved(id: id, answeredAt: Int64(2_000 + index))))
        }
        #expect(model.liveRecord(for: "old-511") != nil)
        #expect(model.liveRecords.count == 128)
        #expect(model.isLocallyCompleted("old-0"))
    }

    /// A chat card can show an ask the store released to stay within its
    /// limit. Reading it again for the card must bring it back, not be turned
    /// away as no newer than the record released.
    @Test func aReleasedAskComesBackWhenATranscriptCardReadsIt() async {
        let client = LiveUpdateTestClient()
        let model = store(client: client)
        let released = LiveUpdateTestRecords.resolved(id: "old-0", answeredAt: 2_000)
        for index in 0..<200 {
            let id = "old-\(index)"
            model.applyLiveResolution(requestID: id, record: LiveUpdateTestRecords.decode(
                LiveUpdateTestRecords.resolved(id: id, answeredAt: Int64(2_000 + index))))
        }
        #expect(model.liveRecord(for: "old-0") == nil, "the oldest closed ask should have been released")
        await client.setRecord(released, forRequestID: "old-0")

        await model.resolveTranscriptAsk("old-0")

        #expect(model.liveRecord(for: "old-0") != nil)
        #expect(!model.closedTranscriptAsks.contains("old-0"))
    }


    private func store(client: LiveUpdateTestClient = LiveUpdateTestClient()) -> AskListViewModel {
        AskListViewModel(client: client)
    }

    // MARK: Merging fetched records

    @Test func aRecordMergesOnItsStamp() {
        let store = store()
        let newer = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000, thread: [9_000]))
        let older = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000))

        store.applyLiveRecord(newer)
        store.applyLiveRecord(older)

        // The older truth arriving late does not overwrite the newer one.
        #expect(store.liveRecord(for: "ask_a")?.thread?.count == 1)
    }

    @Test func aNewerRecordOverwritesAnOlderOne() {
        let store = store()
        let older = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000))
        let newer = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000, thread: [9_000]))

        store.applyLiveRecord(older)
        store.applyLiveRecord(newer)

        #expect(store.liveRecord(for: "ask_a")?.thread?.count == 1)
    }

    @Test func applyingTheSameRecordTwiceEqualsApplyingItOnce() {
        let store = store()
        let record = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000, thread: [2_000]))

        store.applyLiveRecord(record)
        let once = store.liveRecords
        store.applyLiveRecord(record)

        #expect(store.liveRecords == once)
    }

    @Test func reapplyingTheFetchedListRowDoesNotNotifyObservers() async throws {
        let client = LiveUpdateTestClient(
            pendingJSON: "{\"asks\":[" + LiveUpdateTestRecords.pending(id: "ask_a") + "]}")
        let store = AskListViewModel(client: client)
        await store.refresh()
        let row = try #require(store.asks.first)
        let changes = LockedValue(0)

        withObservationTracking {
            _ = store.asks
            _ = store.liveRecords
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        store.applyLiveRecord(row)

        #expect(changes.withLock { $0 } == 0)
    }

    @Test func aPendingRecordRefreshesItsRowInTheList() async {
        let client = LiveUpdateTestClient(
            pendingJSON: "{\"asks\":[" + LiveUpdateTestRecords.pending(id: "ask_a") + "]}")
        let store = AskListViewModel(client: client)
        await store.refresh()
        #expect(store.asks.count == 1)

        let fresher = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", thread: [3_000]))
        store.applyLiveRecord(fresher)

        #expect(store.asks.first?.thread?.count == 1)
    }

    // MARK: Settles

    @Test func aSettlePrunesTheListAndBlocksFurtherAnswers() async {
        let client = LiveUpdateTestClient(
            pendingJSON: "{\"asks\":[" + LiveUpdateTestRecords.pending(id: "ask_a") + "]}")
        let store = AskListViewModel(client: client)
        await store.refresh()
        #expect(store.asks.count == 1)

        let resolved = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        store.applyLiveResolution(requestID: "ask_a", record: resolved)

        #expect(store.asks.isEmpty)
        #expect(store.isLocallyCompleted("ask_a"))
        #expect(store.canAnswer(resolved) == false)
        // The resolved record is kept so a screen opening the ask afterwards
        // shows how it ended.
        #expect(store.liveRecord(for: "ask_a")?.isPending == false)
    }

    @Test func aGoneSignalIsScopedAndAcknowledged() {
        let store = store()
        store.markFocusedAskGone(requestID: "ask_a", explanation: "This ask was withdrawn.")

        #expect(store.goneAsk?.requestID == "ask_a")
        // A different ask acknowledging does not clear it...
        store.acknowledgeGone(requestID: "ask_b")
        #expect(store.goneAsk != nil)
        // ...its own ask does.
        store.acknowledgeGone(requestID: "ask_a")
        #expect(store.goneAsk == nil)
    }

    // MARK: Draft preservation

    @Test func aPartTypedDraftIsPreservedTrimmed() {
        let store = store()
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 2_000))
        store.preserveDraft(for: ask, clarification: "  what about the canary?  ", answer: nil)

        let draft = store.preservedDraft(requestID: "ask_a")
        #expect(draft?.clarification == "what about the canary?")
        #expect(draft?.answer == nil)
    }

    @Test func whitespaceOnlyTextPreservesNothing() {
        let store = store()
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 2_000))
        store.preserveDraft(for: ask, clarification: "   ", answer: "\n")
        #expect(store.preservedDraft(requestID: "ask_a") == nil)
    }

    @Test func aPreservedDraftSurvivesRestartOnItsOwnComputer() throws {
        let folder = ReviewVectors.temporaryURL("ask-drafts")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 2_000))
        let client = ReviewTestClient([], computer: "studio")
        let first = AskListViewModel(client: client, askDrafts: AskDraftStore(directory: folder))
        first.preserveDraft(for: ask, clarification: "  Is QA ready? ", answer: "Ship it")

        let restarted = AskDraftStore(directory: folder)
        let studio = AskListViewModel(client: client, askDrafts: restarted)
        let office = AskListViewModel(client: ReviewTestClient([], computer: "office"), askDrafts: restarted)
        let draft = PreservedDraft(question: ask.question, clarification: "Is QA ready?", answer: "Ship it")
        #expect(studio.preservedDraft(requestID: "ask_a") == draft)
        #expect(studio.preservedDraft(requestID: "ask_a") == draft, "reading does not consume a kept draft")
        #expect(office.preservedDraft(requestID: "ask_a") == nil)
    }

    // MARK: Local activity

    @Test func aClarificationMarksTheAskAsLocalActivity() async {
        let client = ClarifyingClient()
        let store = AskListViewModel(client: client)
        await store.refreshClarificationAvailability()

        _ = await store.requestClarification(requestID: "ask_a", requestText: "Which service?")

        #expect(store.hasLocalActivity("ask_a"))
    }
}

/// Serves a clarification round-trip and nothing else.
private actor ClarifyingClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.request_clarification":
            let text = (params["requestText"] as? String) ?? ""
            let reply: [String: Any] = [
                "requestID": (params["requestID"] as? String) ?? "",
                "thread": [["who": "user", "text": text, "atMs": 1_000]],
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        default:
            throw ManagementCallError(message: "\(method): not supported")
        }
    }
}
