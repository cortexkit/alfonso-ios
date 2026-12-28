import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

// The pipeline's pure halves: the poll diff that turns snapshot changes into
// events, the seam that turns a sealed payload into one, and the words the
// reactions use. The halves that touch a client and a store are covered beside
// the hub; these need neither.

@Suite struct LiveEventPipelineTests {

    // MARK: Poll diff

    private func asks(_ jsons: [String]) -> [AskRequest] {
        jsons.map(LiveUpdateTestRecords.decode)
    }

    @Test func anUnchangedSnapshotProducesNoEvents() {
        let snapshot = asks([LiveUpdateTestRecords.pending(id: "ask_a")])
        let events = AskPollDiff.events(before: snapshot, after: snapshot)
        #expect(events.isEmpty)
    }

    @Test func aNewRowIsAnAppearance() {
        let before = asks([LiveUpdateTestRecords.pending(id: "ask_a")])
        let after = asks([
            LiveUpdateTestRecords.pending(id: "ask_a"),
            LiveUpdateTestRecords.pending(id: "ask_b", askedAt: 7_777),
        ])
        let events = AskPollDiff.events(before: before, after: after)
        #expect(events == [.askAppeared(requestID: "ask_b", eventAtMs: 7_777)])
    }

    @Test func aMissingRowIsASettle() {
        let before = asks([
            LiveUpdateTestRecords.pending(id: "ask_a"),
            LiveUpdateTestRecords.pending(id: "ask_b"),
        ])
        let after = asks([LiveUpdateTestRecords.pending(id: "ask_b")])
        let events = AskPollDiff.events(before: before, after: after)
        guard case let .askResolved(requestID, eventAtMs)? = events.first, events.count == 1
        else {
            Issue.record("expected one askResolved, got \(events)")
            return
        }
        #expect(requestID == "ask_a")
        // A row leaving the list carries no resolution timestamp, so the
        // observation time stands in; it must at least be the present.
        #expect(eventAtMs >= 1_700_000_000_000)
    }

    @Test func aGrownThreadIsAnAppend() {
        let before = asks([LiveUpdateTestRecords.pending(id: "ask_a", thread: [1_000])])
        let after = asks([LiveUpdateTestRecords.pending(id: "ask_a", thread: [1_000, 9_000])])
        let events = AskPollDiff.events(before: before, after: after)
        // The stamp is the appended entry's own — the same quantity the
        // producer stamps a thread_update event with.
        #expect(events == [.askThreadAppended(requestID: "ask_a", eventAtMs: 9_000)])
    }

    @Test func aThreadAppearingWhereNoneWasIsAnAppend() {
        let before = asks([LiveUpdateTestRecords.pending(id: "ask_a")])
        let after = asks([LiveUpdateTestRecords.pending(id: "ask_a", thread: [4_000])])
        let events = AskPollDiff.events(before: before, after: after)
        #expect(events == [.askThreadAppended(requestID: "ask_a", eventAtMs: 4_000)])
    }

    @Test func severalChangesProduceSeveralEvents() {
        let before = asks([
            LiveUpdateTestRecords.pending(id: "ask_a"),
            LiveUpdateTestRecords.pending(id: "ask_b"),
        ])
        let after = asks([
            LiveUpdateTestRecords.pending(id: "ask_b", thread: [2_000]),
            LiveUpdateTestRecords.pending(id: "ask_c", askedAt: 3_000),
        ])
        let events = AskPollDiff.events(before: before, after: after)
        #expect(events.contains(.askThreadAppended(requestID: "ask_b", eventAtMs: 2_000)))
        #expect(events.contains(.askAppeared(requestID: "ask_c", eventAtMs: 3_000)))
        #expect(events.contains {
            if case let .askResolved(requestID, _) = $0 { return requestID == "ask_a" }
            return false
        })
        #expect(events.count == 3)
    }

    // MARK: The push seam

    @Test func theDeployedKindsMapToOneEventEach() {
        #expect(LiveEvent.fromPushKind("delivery", requestID: "ask_1", eventAtMs: 10)
            == .askAppeared(requestID: "ask_1", eventAtMs: 10))
        #expect(LiveEvent.fromPushKind("thread_update", requestID: "ask_1", eventAtMs: 10)
            == .askThreadAppended(requestID: "ask_1", eventAtMs: 10))
        #expect(LiveEvent.fromPushKind("ask_resolved", requestID: "ask_1", eventAtMs: 10)
            == .askResolved(requestID: "ask_1", eventAtMs: 10))
    }

    @Test func unknownKindsAndEmptyIdsAreRefused() {
        #expect(LiveEvent.fromPushKind("retraction", requestID: "ask_1", eventAtMs: 10) == nil)
        #expect(LiveEvent.fromPushKind("something_newer", requestID: "ask_1", eventAtMs: 10) == nil)
        #expect(LiveEvent.fromPushKind("delivery", requestID: "", eventAtMs: 10) == nil)
    }

    @Test func anOpenedSealReadsAsOneEvent() throws {
        let plaintext = Data(
            #"{"askId":"ask_9","kind":"thread_update","eventAtMs":1234}"#.utf8)
        #expect(LiveEvent.fromSealedPlaintext(plaintext)
            == .askThreadAppended(requestID: "ask_9", eventAtMs: 1_234))
    }

    @Test func aSealWithoutAStampStillRoutes() throws {
        // The stamp orders events; it is not what makes them safe. A payload
        // missing one still only triggers a refetch, so it routes rather than
        // being dropped.
        let plaintext = Data(#"{"askId":"ask_9","kind":"delivery"}"#.utf8)
        #expect(LiveEvent.fromSealedPlaintext(plaintext)
            == .askAppeared(requestID: "ask_9", eventAtMs: 0))
    }

    @Test func aRetractIsNotALiveEvent() throws {
        // Withdrawals have their own handler, predating the pipeline; the seam
        // must not adopt one.
        let plaintext = Data(#"{"askId":"ask_9","kind":"retraction","eventAtMs":5}"#.utf8)
        #expect(LiveEvent.fromSealedPlaintext(plaintext) == nil)
    }

    @Test func aPayloadMissingItsIdIsRefused() throws {
        let plaintext = Data(#"{"kind":"delivery","eventAtMs":5}"#.utf8)
        #expect(LiveEvent.fromSealedPlaintext(plaintext) == nil)
    }

    @Test func garbagePlaintextIsRefused() throws {
        #expect(LiveEvent.fromSealedPlaintext(Data("not json".utf8)) == nil)
        #expect(LiveEvent.fromSealedPlaintext(Data()) == nil)
    }

    // MARK: Record stamps

    @Test func aRecordStampsAsItsNewestFact() {
        let pending = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 1_000, thread: [1_500, 2_500]))
        #expect(LiveEventStamp.of(pending) == 2_500)

        let resolved = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "ask_a", askedAt: 1_000, answeredAt: 9_000))
        #expect(LiveEventStamp.of(resolved) == 9_000)

        let bare = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.pending(id: "ask_a", askedAt: 3_000))
        #expect(LiveEventStamp.of(bare) == 3_000)
    }

    // MARK: Wording

    @Test func theGoneExplanationNamesHowAnAskSettled() {
        #expect(LiveUpdateWording.goneExplanation(for: nil) == "This ask is no longer open.")
        #expect(LiveUpdateWording.goneExplanation(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", answeredAt: 5)))
            == "This ask was answered elsewhere.")
        #expect(LiveUpdateWording.goneExplanation(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", canceledAt: 5)))
            == "This ask was withdrawn.")
        #expect(LiveUpdateWording.goneExplanation(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", autoProceededAt: 5)))
            == "This ask proceeded without an answer.")
    }

    /// The gone notice's headline says the same as its sentence, in a word or
    /// two.
    @Test func theGoneHeadlineNamesHowAnAskSettled() {
        #expect(LiveUpdateWording.goneHeadline(for: nil) == "No longer open")
        #expect(LiveUpdateWording.goneHeadline(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", answeredAt: 5))) == "Answered elsewhere")
        #expect(LiveUpdateWording.goneHeadline(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", canceledAt: 5))) == "Withdrawn")
        #expect(LiveUpdateWording.goneHeadline(for: LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", autoProceededAt: 5))) == "Went ahead without an answer")
    }

    @Test func elsewhereAnnouncementsFollowTheEventAndTheRecord() {
        let pending = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "a"))
        #expect(LiveUpdateWording.elsewhereAnnouncement(
            for: pending, trigger: .askAppeared(requestID: "a", eventAtMs: 1))
            == "New ask waiting.")
        #expect(LiveUpdateWording.elsewhereAnnouncement(
            for: pending, trigger: .askThreadAppended(requestID: "a", eventAtMs: 1))
            == "New follow-up on an ask.")
        // A settle event whose refetch comes back pending carried an older
        // truth; the fetch wins and nothing is announced.
        #expect(LiveUpdateWording.elsewhereAnnouncement(
            for: pending, trigger: .askResolved(requestID: "a", eventAtMs: 1)) == nil)
        #expect(LiveUpdateWording.elsewhereAnnouncement(for: pending, trigger: nil) == nil)

        let withdrawn = LiveUpdateTestRecords.decode(
            LiveUpdateTestRecords.resolved(id: "a", canceledAt: 5))
        #expect(LiveUpdateWording.elsewhereAnnouncement(
            for: withdrawn, trigger: .askResolved(requestID: "a", eventAtMs: 5))
            == "An ask was withdrawn.")
    }

    // MARK: Toast routes

    /// Every ask toast can open its ask, whichever agent raised it: the home
    /// screen opens an ask by its id alone. An ask from an agent that is on
    /// no board, or that names no session, gets a route all the same.
    @Test func everyAskToastOpensItsAsk() {
        for session in ["session_agent", "session_other", nil] {
            let record = LiveUpdateTestRecords.decode(
                LiveUpdateTestRecords.pending(id: "ask_1", session: session))
            #expect(ToastRoute.forRecord(record) == ToastRoute(ask: AskRoute(requestID: "ask_1")))
        }
    }
}
