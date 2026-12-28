import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct ReviewCursorTests {
    private func seed(_ store: ReviewReadStore, cursor: String?) throws -> DocumentReview {
        let receipt = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"])
        try store.save(review: receipt.review, cursor: cursor, at: ReviewVectors.location)
        return receipt.review
    }

    @Test func unaryCursorRoundTripPersistsAndRoundIdsStartOneFullRead() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        let initial = try seed(store, cursor: "<review-1>:1")
        let updated = try ReviewVectors.decode(ReviewRoundReceipt.self, "second-round.json", ["round", "reply"]).review
        let empty = ReviewWatchPage(review: initial.id, cursor: "<review-1>:2", events: [], more: false)
        // Prefrontal reports a later round by its note ids only. No pinned review
        // sample (AlfonsoTests/Fixtures/reviews-v1) carries a round event, so
        // this page is written in the shape prefrontal sends, with prefrontal's opaque
        // cursor form.
        let roundPage = Data(#"""
            {"review":"<review-1>","cursor":"<review-1>:2","more":false,
             "events":[{"kind":"round","atMs":1,"body":{"round":2,"notes":["n4"]}}]}
            """#.utf8)
        let client = ReviewTestClient([
            .data(roundPage),
            .data(try JSONEncoder().encode(updated)), .data(try JSONEncoder().encode(empty)),
        ])
        let clock = ReviewPollClock()
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store, sleep: { try await clock.sleep($0) })
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { model.cursor == "<review-1>:2" }
        #expect(model.review == updated)
        #expect(await client.calls.map(\.method) == [FedOperation.reviewWatch.rawValue, FedOperation.reviewGet.rawValue])
        #expect(await client.subscriptions == 0)
        let restartedStore = try ReviewReadStore(url: url)
        let restarted = ReviewScreenModel(location: ReviewVectors.location, client: client, store: restartedStore)
        #expect(restarted.review == updated && restarted.cursor == "<review-1>:2")
        await model.receivedPush(review: "<review-1>")
        let last = try #require(await client.calls.last)
        #expect(last.params["cursor"] as? String == "<review-1>:2")
        #expect(await client.calls.count == 3)
    }

    @Test func initialReadOmitsTheCursorAndPersistsOpaqueTokensExactly() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        let review = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"]).review
        let token = "rv_token:A_b-9/opaque=="
        let page = try JSONEncoder().encode(ReviewWatchPage(review: review.id, cursor: token, events: [], more: false))
        let client = ReviewTestClient([.data(page), .data(try JSONEncoder().encode(review)), .data(page)])
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store)
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { model.cursor == token }
        #expect(try #require(await client.calls.first).params["cursor"] == nil)
        let restarted = try ReviewReadStore(url: url)
        #expect(restarted.record(for: ReviewVectors.location)?.cursor == token)
        await model.receivedPush(review: review.id)
        #expect(try #require(await client.calls.last).params["cursor"] as? String == token)
    }

    @Test func replyIdsMergeOnceAndOnlyNewerStatesWin() throws {
        var review = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"]).review
        let page = try ReviewVectors.decode(ReviewWatchPage.self, "agent-reply.json", ["watch", "reply"])
        let reply = try #require(page.events.first { $0.kind == "reply" })
        #expect(try review.merge(reply))
        #expect(try review.merge(reply))
        #expect(review.notes[1].replies.count == 1)
        #expect(review.notes[1].replies[0].text == "Three is the minimum we need.")
        // A round arrives as note ids only, which a merge can't apply. Written
        // in prefrontal's event shape, since no pinned review sample carries a round
        // event.
        let round = try JSONDecoder().decode(
            ReviewWatchPage.Event.self, from: Data(#"{"kind":"round","atMs":1,"body":{"round":2,"notes":["n4"]}}"#.utf8))
        #expect(!((try review.merge(round))))
        let done = ReviewWatchPage.Event(kind: "state", atMs: .milliseconds(2000), body: .object([
            "note": .string("n2"), "state": .string("wont_fix"), "reason": .string("intentional"),
            "by": .object(["kind": .string("agent"), "id": .string("<head-agent-id>")]),
        ]))
        let older = ReviewWatchPage.Event(kind: "state", atMs: .milliseconds(1000), body: .object([
            "note": .string("n2"), "state": .string("open"), "reason": .null, "by": .object(["kind": .string("user")]),
        ]))
        #expect(try review.merge(done))
        #expect(try review.merge(older))
        #expect(review.notes[1].state == .wontFix)
        #expect(review.notes[1].reason == "intentional")
        #expect(review.notes[1].stateBy?.id == "<head-agent-id>")
        let reopen = ReviewWatchPage.Event(kind: "state", atMs: .milliseconds(3000), body: older.body)
        #expect(try review.merge(reopen))
        #expect(review.notes[1].state == .open && review.notes[1].reason == nil)
    }

    /// Every reason prefrontal sends, as `pinnedCursorRefusalsAreTheReasonsHandled`
    /// checks against `watch-cursor-refusals.json`, plus one it doesn't send
    /// yet: no reason may keep the cursor.
    @Test(arguments: ["malformed", "other_review", "ahead", "legacy", "future_reason"])
    func invalidCursorDropsTheCursorAndReadsTheWholeReview(_ reason: String) async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        let review = try seed(store, cursor: "bad-cursor")
        let client = ReviewTestClient([
            .failure(.moduleError(code: "invalid_cursor", message: "Wording does not decide fallback", detail: .object(["reason": .string(reason)]))),
            .data(try JSONEncoder().encode(review)),
        ])
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store)
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { await client.calls.count == 2 && model.cursor == nil }
        #expect(model.review == review)
        #expect(try ReviewReadStore(url: url).record(for: ReviewVectors.location)?.cursor == nil)
        #expect(await client.calls.map(\.method) == [FedOperation.reviewWatch.rawValue, FedOperation.reviewGet.rawValue])
        #expect(model.problem == nil)
    }

    /// A review saved by an older build has no snapshot on its rounds, and
    /// cursor reads never carry one for rounds already held. The reader's
    /// first read after opening takes the whole review, so its rounds show
    /// what prefrontal recorded (here, a round whose snapshot is unavailable with
    /// reason not_captured) rather than the generic "no copy".
    @Test func theFirstReadAfterOpeningReplacesASavedCopysMissingFields() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        // Saved as an older build saved it: rounds without their snapshot.
        var saved = try seed(store, cursor: "<review-1>:3")
        saved.rounds = saved.rounds.map { round in
            var round = round
            round.snapshot = nil
            return round
        }
        try store.save(review: saved, cursor: "<review-1>:3", at: ReviewVectors.location)
        var served = saved
        served.rounds = saved.rounds.map { round in
            var round = round
            round.snapshot = ReviewSnapshot(state: "unavailable", reason: "not_captured")
            return round
        }
        let page = try JSONEncoder().encode(ReviewWatchPage(review: saved.id, cursor: "<review-1>:3", events: [], more: false))
        let client = ReviewTestClient([.data(page), .data(try JSONEncoder().encode(served))])
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store)
        #expect(model.review == saved)
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { await client.calls.count == 2 && model.review == served }
        #expect(model.review?.rounds.first?.snapshot?.copy == .unavailable(.notCaptured))
        #expect(await client.calls.map(\.method) == [FedOperation.reviewWatch.rawValue, FedOperation.reviewGet.rawValue])
        #expect(try ReviewReadStore(url: url).record(for: ReviewVectors.location)?.review == served)
    }

    @Test func pinnedCursorRefusalsAreTheReasonsHandled() throws {
        var reasons: Set<String> = []
        for name in ["ahead", "legacy", "malformed", "otherReview"] {
            let error = try #require(JSONSerialization.jsonObject(
                with: ReviewVectors.data("watch-cursor-refusals.json", [name, "error"])) as? [String: Any])
            #expect(error["code"] as? String == "invalid_cursor", "\(name)")
            let detail = try #require(error["detail"] as? [String: Any])
            reasons.insert(try #require(detail["reason"] as? String))
        }
        #expect(reasons == ["ahead", "legacy", "malformed", "other_review"])
        let current = try ReviewVectors.decode(ReviewWatchPage.self, "watch-cursor-refusals.json", ["currentCursor", "reply"])
        #expect(current.cursor == "<review-1>:5")
        #expect(current.events.isEmpty && !current.more)
    }

    @Test func aDifferentRefusalDoesNotResetEvenWithTheCursorErrorMessage() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        _ = try seed(store, cursor: "7")
        let client = ReviewTestClient([
            .failure(.moduleError(code: "invalid_request", message: "COMPUTER WORDS: cursor is not one review.watch returned")),
            .uncoded("The connection dropped."),
        ])
        let clock = ReviewPollClock()
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store, sleep: { try await clock.sleep($0) })
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { await clock.durations.count == 1 }
        #expect(model.problem == nil)
        #expect(model.cursor == "7")
        #expect(await client.calls.count == 1)
        await model.refresh()
        #expect(model.problem == "The connection dropped.")
    }

    @Test func activeVisibleSafetyNetUsesFifteenSecondsAndNeverReadsInBackground() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        let review = try seed(store, cursor: "2")
        let page = try JSONEncoder().encode(ReviewWatchPage(review: review.id, cursor: "2", events: [], more: false))
        // The first read after opening also takes the whole review.
        let client = ReviewTestClient([.data(page), .data(try JSONEncoder().encode(review))]
            + Array(repeating: .data(page), count: 8))
        let clock = ReviewPollClock()
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store, sleep: { try await clock.sleep($0) })
        model.setPresentation(visible: true, active: false)
        await model.receivedPush(review: review.id)
        #expect(await client.calls.isEmpty)
        model.setPresentation(visible: true, active: true)
        try await ReviewVectors.waitUntil { await clock.durations.count == 1 }
        #expect(await clock.durations == [.seconds(15)])
        await model.receivedPush(review: "unrelated-review")
        #expect(await client.calls.count == 2)
        await clock.advance()
        try await ReviewVectors.waitUntil { await client.calls.count == 3 }
        model.setPresentation(visible: true, active: false)
        await model.receivedPush(review: review.id)
        await clock.advance()
        #expect(await client.calls.count == 3)
        model.setPresentation(visible: false, active: true)
        await model.refresh()
        #expect(await client.calls.count == 3)
        #expect(await client.subscriptions == 0)
    }

    @Test func replyOnlyPagesMergeWithoutFullReadAndDrainMoreUsingReturnedCursor() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        let seeded = try seed(store, cursor: "1")
        let sample = try ReviewVectors.decode(ReviewWatchPage.self, "agent-reply.json", ["watch", "reply"])
        let opening = ReviewWatchPage(review: sample.review, cursor: "1", events: [], more: false)
        let first = ReviewWatchPage(
            review: sample.review, cursor: "2", events: sample.events.filter { $0.kind == "reply" }, more: true)
        let last = ReviewWatchPage(review: sample.review, cursor: "2", events: [], more: false)
        // The first read after opening takes the whole review; the next one,
        // started by a push, merges reply pages without another.
        let client = ReviewTestClient([
            .data(try JSONEncoder().encode(opening)), .data(try JSONEncoder().encode(seeded)),
            .data(try JSONEncoder().encode(first)), .data(try JSONEncoder().encode(last)),
        ])
        let clock = ReviewPollClock()
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store, sleep: { try await clock.sleep($0) })
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { await client.calls.count == 2 && model.cursor == "1" }
        await model.receivedPush(review: seeded.id)
        try await ReviewVectors.waitUntil { model.cursor == "2" }
        #expect(model.review?.notes[1].replies.map(\.id) == ["r1"])
        let calls = await client.calls
        #expect(calls.map(\.method) == [FedOperation.reviewWatch.rawValue, FedOperation.reviewGet.rawValue,
                                        FedOperation.reviewWatch.rawValue, FedOperation.reviewWatch.rawValue])
        #expect(calls[2].params["cursor"] as? String == "1")
        #expect(calls[3].params["cursor"] as? String == "2")
    }
}

private actor ReviewPollClock {
    private var waiter: CheckedContinuation<Void, any Error>?
    private(set) var durations: [Duration] = []

    func sleep(_ duration: Duration) async throws {
        durations.append(duration)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiter = continuation }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func advance() { let continuation = waiter; waiter = nil; continuation?.resume() }
    private func cancel() { let continuation = waiter; waiter = nil; continuation?.resume(throwing: CancellationError()) }
}
