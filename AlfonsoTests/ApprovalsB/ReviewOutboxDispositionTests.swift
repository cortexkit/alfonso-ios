import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct ReviewOutboxDispositionTests {
    @Test func aRefusedRoundStaysHeldUntilItIsReleasedForEditing() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        let draft = ReviewNoteDraft(kind: .comment, text: "body")
        try store.save(draft, for: ReviewVectors.key)
        let client = ReviewTestClient([.failure(.moduleError(code: "reason_required", message: "arbitrary"))])
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in client })
        #expect(try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) == .refused(.reasonRequired))
        let old = try #require(store.entry(for: ReviewVectors.key).pending?.sendId)
        #expect(store.entry(for: ReviewVectors.key).disposition == .refused)
        #expect(try ReviewDraftStore(url: url).entry(for: ReviewVectors.key).refusal == .reasonRequired)
        await outbox.retryPending()
        #expect(await client.calls.count == 1)
        try store.releaseRefused(ReviewVectors.key)
        var edited = draft
        edited.text = "edited"
        try store.save(edited, for: ReviewVectors.key)
        let next = try store.prepare(ReviewVectors.key, target: ReviewVectors.target)
        #expect(next.sendId != old)
        #expect(next.notes == [edited])
    }

    /// A round the computer settled as never run, for example while its
    /// module was busy, waits to be sent again rather than being held as
    /// possibly delivered.
    @Test func aRoundTheComputerDidNotRunWaitsToBeSentAgain() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        try store.save(ReviewNoteDraft(kind: .comment, text: "body"), for: ReviewVectors.key)
        let client = ReviewTestClient([.failure(.mutationNotSent(code: "fed_busy", message: "busy"))])
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in client })
        guard case .waiting = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("a round the computer didn't run wasn't left waiting"); return
        }
        #expect(store.entry(for: ReviewVectors.key).disposition == .waiting)
    }

    /// While the Fonso moves to another computer, nothing of it can be changed
    /// for a few seconds. The round waits and goes again as it was.
    @Test func aRoundForAFonsoOnTheMoveGoesAgainUnderItsId() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        let draft = ReviewNoteDraft(kind: .comment, text: "body")
        try store.save(draft, for: ReviewVectors.key)
        let moving = ReviewTestClient.Reply.failure(.moduleError(code: "agent_move_frozen", message: "arbitrary"))
        let client = ReviewTestClient([moving, moving])
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in client })
        guard case .waiting = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("the round didn't wait for the move"); return
        }
        let sent = try #require(store.entry(for: ReviewVectors.key).pending)
        #expect(store.entry(for: ReviewVectors.key).disposition == .waiting)
        await outbox.retryPending()
        let calls = await client.calls
        #expect(calls.count == 2)
        #expect(try Set(calls.map { try JSONSerialization.data(withJSONObject: $0.params, options: .sortedKeys) }).count == 1)
        #expect(store.entry(for: ReviewVectors.key).pending == sent)
    }

    @Test func anUndispatchedRoundWaitsOnItsOriginalComputerAndTarget() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        try store.save(ReviewNoteDraft(kind: .comment, text: "body"), for: ReviewVectors.key)
        let wrong = ReviewTestClient([], computer: "another")
        let outbox = ReviewRoundOutbox(store: store, resolve: { computer in
            #expect(computer == ReviewVectors.computer)
            return wrong
        })
        guard case .waiting = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("Wrong-computer refusal was not known to precede dispatch"); return
        }
        #expect(await wrong.calls.isEmpty)
        #expect(store.entry(for: ReviewVectors.key).disposition == .waiting)
        #expect(throws: ReviewStoreError.self) {
            try store.prepare(ReviewVectors.key, target: .round(review: "another-review", version: "v"))
        }
        #expect(throws: ReviewStoreError.self) { try store.releaseRefused(ReviewVectors.key) }
    }
}
