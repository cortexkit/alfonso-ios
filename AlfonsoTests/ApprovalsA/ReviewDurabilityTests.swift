import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct ReviewDraftPersistenceTests {
    @Test func reviewDraftsSurviveRestartWithStableClientNoteIds() throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        var draft = ReviewNoteDraft(kind: .question, anchor: try ReviewVectors.anchor(), text: "first")
        try store.save(draft, for: ReviewVectors.key)
        draft.text = "edited"
        try store.save(draft, for: ReviewVectors.key)
        let other = ReviewDraftKey(computer: "another", subject: ReviewVectors.key.subject)
        try store.save(ReviewNoteDraft(kind: .comment, text: "other computer"), for: other)
        let reviewKey = ReviewDraftKey(computer: ReviewVectors.computer, subject: .review("existing"))
        try store.save(ReviewNoteDraft(kind: .change, replacement: ""), for: reviewKey)
        let restarted = try ReviewDraftStore(url: url)
        #expect(restarted.entry(for: ReviewVectors.key).drafts == [draft])
        #expect(restarted.entry(for: ReviewVectors.key).drafts.first?.clientNoteId == draft.clientNoteId)
        #expect(restarted.entry(for: other).drafts.first?.text == "other computer")
        #expect(restarted.entry(for: reviewKey).drafts.first?.replacement == "")
        let newVersion = ReviewDraftKey(computer: ReviewVectors.computer, subject: .file(path: ReviewVectors.path, sha256: "new"))
        #expect(restarted.entry(for: newVersion).drafts.isEmpty)
    }
}

@MainActor struct ReviewSendIdTests {
    @Test func aLostRoundReplyReusesItsPersistedSendIdAndMapsOnlyOnce() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        for draft in try ReviewVectors.openNotes() { try store.save(draft, for: ReviewVectors.key) }
        let lost = ReviewTestClient([.lost])
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in lost })
        guard case .uncertain = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("A lost reply was not held as uncertain"); return
        }
        let restarted = try ReviewDraftStore(url: url)
        let frozen = try #require(restarted.entry(for: ReviewVectors.key).pending)
        #expect(restarted.entry(for: ReviewVectors.key).disposition == .uncertain)
        #expect(frozen.notes == (try ReviewVectors.openNotes()))
        #expect(throws: ReviewStoreError.self) { try restarted.save(ReviewNoteDraft(kind: .comment, text: "new"), for: ReviewVectors.key) }
        let replay = ReviewTestClient([.data(try ReviewVectors.data("open-with-three-notes.json", ["repeat", "reply"]))])
        let resumed = ReviewRoundOutbox(store: restarted, resolve: { _ in replay })
        guard case let .sent(receipt) = try await resumed.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("A replay was not confirmed"); return
        }
        let first = try #require(await lost.calls.first)
        let second = try #require(await replay.calls.first)
        #expect(first.params["sendId"] as? String == frozen.sendId)
        #expect(second.params["sendId"] as? String == frozen.sendId)
        #expect(try ReviewVectors.json(first.params) == ReviewVectors.json(second.params))
        #expect(receipt.replayed)
        let destination = ReviewDraftKey(computer: ReviewVectors.computer, subject: .review(receipt.review.id))
        try restarted.confirm(receipt, for: ReviewVectors.key)
        let final = try ReviewDraftStore(url: url).entry(for: destination)
        #expect(final.drafts.isEmpty)
        #expect(final.pending == nil)
        #expect(final.mappedNoteIds == ["c1": "n1", "c2": "n2", "c3": "n3"])
        #expect(final.receipt?.review.notes.count == 3)
        #expect(restarted.pendingKeys.isEmpty)
    }
}

@MainActor struct ReviewRefusalTests {
    @Test func everyReviewRefusalIsClassifiedByCodeNotMessage() async throws {
        struct WireError: Decodable { let code: String; let detail: FedJSONValue?; let message: String }
        let all = try ReviewVectors.decode([String: SubcChatAskSupport.JSONValue].self, "refusals.json")
        let expected: [String: ReviewRefusal] = [
            "app_too_large": .tooLarge(field: "text", limit: 8192), "too_large": .tooLarge(field: "text", limit: 8192),
            "review_not_found": .reviewNotFound, "note_not_found": .noteNotFound, "reason_required": .reasonRequired,
            "invalid_state": .invalidState, "invalid_subject": .invalidSubject, "file_unreadable": .fileUnreadable,
            "diff_range_unknown": .diffRangeUnknown, "invalid_default": .invalidDefault, "not_party": .notParty,
            "operator_route_required": .operatorRouteRequired, "send_id_conflict": .sendIdConflict(operation: "review.set_state"),
        ]
        #expect(Set(all.keys) == Set(expected.keys))
        for (name, refusal) in expected {
            let nested = name == "not_party" || name == "operator_route_required"
            let error = try ReviewVectors.decode(WireError.self, "refusals.json", [name] + (nested ? ["outcome", "error"] : ["error"]))
            let client = ReviewTestClient([.failure(.moduleError(code: error.code, message: "Everything succeeded, regardless of code.", detail: error.detail))])
            do {
                if name == "operator_route_required" {
                    _ = try await client.reviewGet(at: ReviewVectors.location)
                } else {
                    _ = try await client.reviewSend(ReviewSubmission(
                        target: .round(review: ReviewVectors.location.review, version: nil), notes: [], sendId: "s",
                        edits: ReviewThreadEdits(replies: [ReviewReplyDraft(id: "local", note: "n1", text: "reply")])),
                        computer: ReviewVectors.location.computer)
                }
                Issue.record("\(name) was accepted")
            } catch let failure as ReviewCallRefused { #expect(failure.refusal == refusal, "\(name) misclassified") }
            if name == "operator_route_required" {
                try ReviewVectors.expectRequest(try #require(await client.calls.first), file: "refusals.json", path: [name])
            }
        }
        #expect(ReviewRefusal(code: "future_refusal") == .other(code: "future_refusal"))
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        try store.save(ReviewNoteDraft(kind: .comment, text: "body"), for: ReviewVectors.key)
        let lost = ReviewTestClient([.uncoded("too_large: send_id_conflict; Nothing was saved.")])
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in lost })
        guard case .uncertain = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("An error with no code was treated as a refusal"); return
        }
    }
}

@MainActor struct ReviewRoutingTests {
    @Test func reviewMutationsNeverUseAnotherComputer() async throws {
        let wrong = ReviewTestClient(Array(repeating: .data(try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])), count: 5), computer: "another")
        let location = ReviewVectors.location
        do { _ = try await wrong.reviewCreate(computer: location.computer, agent: "a", subject: .file(path: "p", sha256: "s"), notes: [], sendId: "1"); Issue.record("create crossed computers") }
        catch { #expect(error is UndispatchedCallError) }
        do { _ = try await wrong.reviewRound(at: location, version: "s", notes: [], sendId: "2"); Issue.record("round crossed computers") }
        catch { #expect(error is UndispatchedCallError) }
        let reply = ReviewReplyDraft(id: "local", note: "n", text: "t")
        let mark = ReviewRoundRequest.State(note: "n", state: .done)
        for edits in [ReviewThreadEdits(replies: [reply]), ReviewThreadEdits(states: [mark])] {
            do {
                _ = try await wrong.reviewSend(ReviewSubmission(target: .round(review: location.review, version: nil),
                    notes: [], sendId: "3", edits: edits), computer: location.computer)
                Issue.record("Edits crossed computers")
            } catch { #expect(error is UndispatchedCallError) }
        }
        #expect(await wrong.calls.isEmpty)
    }
}
