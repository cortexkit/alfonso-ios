import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Notes on a document whose Fonso moved to another computer, driven through
/// the real stores and round sender with two scripted computers. The refusals
/// carry the code and message prefrontal answers with after a move.
@MainActor
struct ReviewMoveTests {
    private nonisolated static let old = ReviewVectors.computer
    private nonisolated static let new = "<new-computer>"
    private static let review = ReviewVectors.location.review
    private static let agent = "<head-agent-id>"
    private static let version = String(repeating: "b", count: 64)
    private static let oldKey = ReviewDraftKey(computer: old, subject: .review(review))
    private static let newKey = ReviewDraftKey(computer: new, subject: .review(review))
    private static let round = ReviewSubmission.Target.round(review: review, version: version)
    private static let note = ReviewNoteDraft(clientNoteId: "c4", kind: .comment, text: "Clearer now.")

    private static let gone = ReviewTestClient.Reply.failure(
        .moduleError(code: "review_not_found", message: "No review <review-1> exists."))
    private static let released = ReviewTestClient.Reply.failure(.moduleError(
        code: "agent_move_released",
        message: "This agent moved to another computer (machine dddddddddddddddddddddddddddddddd). Its data on this computer no longer accepts changes, so this change was not saved."))
    private static let busy = ReviewTestClient.Reply.failure(.mutationNotSent(code: "fed_busy", message: "busy"))

    private static func accepted() throws -> ReviewTestClient.Reply {
        .data(try ReviewVectors.data("second-round.json", ["round", "reply"]))
    }

    private static func keptReview() throws -> DocumentReview {
        try ReviewVectors.decode(DocumentReview.self, "open-with-three-notes.json", ["open", "reply", "review"])
    }

    /// Which computer the phone knows to hold the Fonso, and what was asked.
    @MainActor private final class Holder {
        var computer: String?
        private(set) var asked: [String] = []
        init(_ computer: String?) { self.computer = computer }
        func find(_ agent: String, _ refusedBy: String) -> String? {
            #expect(agent == ReviewMoveTests.agent)
            asked.append(refusedBy)
            return computer
        }
    }

    /// The files of one phone, with a note written on a review the old computer
    /// held when it was last read.
    @MainActor private struct Phone {
        let folder = ReviewVectors.temporaryURL().deletingLastPathComponent()
        let drafts: ReviewDraftStore
        let reads: ReviewReadStore

        init() throws {
            drafts = try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json"))
            reads = try ReviewReadStore(url: folder.appendingPathComponent("reads.json"))
            try reads.save(review: keptReview(), cursor: "<review-1>:1", at: ReviewVectors.location)
            try drafts.save(note, for: oldKey)
        }

        /// The drafts as the app finds them after it was closed.
        func reopenedDrafts() throws -> ReviewDraftStore {
            try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json"))
        }

        func outbox(_ computers: [ReviewTestClient], holder: Holder, viewed: ReviewViewedStore? = nil) -> ReviewRoundOutbox {
            ReviewRoundOutbox(store: drafts, reads: reads, viewed: viewed,
                              resolve: { id in computers.first { $0.computerID == id } }, findHolder: { holder.find($0, $1) })
        }
    }

    @Test(arguments: ["review_not_found", "agent_move_released"])
    func aRoundAfterAMoveGoesOnceToTheNewComputer(_ code: String) async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let suite = "review-move-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewed = ReviewViewedStore(defaults: defaults)
        viewed.markOpened(computer: Self.old, review: Self.review, atMs: 7)
        let old = ReviewTestClient([code == "review_not_found" ? Self.gone : Self.released], computer: Self.old)
        let new = ReviewTestClient([try Self.accepted()], computer: Self.new)
        let outbox = phone.outbox([old, new], holder: Holder(Self.new), viewed: viewed)

        guard case .sent = try await outbox.send(Self.oldKey, target: Self.round) else {
            Issue.record("the round didn't follow its Fonso"); return
        }
        await outbox.retryPending()

        let refused = try #require(await old.calls.first)
        let sent = try #require(await new.calls.first)
        #expect(await old.calls.count == 1)
        #expect(await new.calls.count == 1)
        #expect(sent.method == refused.method)
        #expect(try JSONSerialization.data(withJSONObject: sent.params, options: .sortedKeys)
                == JSONSerialization.data(withJSONObject: refused.params, options: .sortedKeys))
        #expect(sent.params["sendId"] as? String != nil)

        let saved = try phone.reopenedDrafts()
        #expect(saved.entry(for: Self.oldKey) == ReviewDraftStore.Entry(key: Self.oldKey))
        #expect(saved.entry(for: Self.newKey).receipt?.clientNoteIds == ["c4": "n4"])
        #expect(saved.entry(for: Self.newKey).drafts.isEmpty)
        #expect(saved.pendingKeys.isEmpty)
        #expect(phone.reads.record(for: ReviewVectors.location) == nil)
        let copy = try #require(phone.reads.record(for: ReviewLocation(computer: Self.new, review: Self.review)))
        #expect(try copy.review == Self.keptReview())
        #expect(copy.cursor == nil, "a read position went to a computer that didn't give it")
        #expect(viewed.lastOpenedAtMs(computer: Self.new, review: Self.review) == 7)
    }

    /// A first round names its Fonso itself, so it follows without a kept copy.
    @Test func aNewReviewFollowsTheFonsoItNames() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        for note in try ReviewVectors.openNotes() { try store.save(note, for: ReviewVectors.key) }
        let old = ReviewTestClient([Self.released], computer: Self.old)
        let new = ReviewTestClient([.data(try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"]))],
                                   computer: Self.new)
        let holder = Holder(Self.new)
        let outbox = ReviewRoundOutbox(store: store, resolve: { $0 == Self.old ? old : new },
                                       findHolder: { holder.find($0, $1) })
        guard case .sent = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("the first round didn't follow its Fonso"); return
        }
        #expect(try await ReviewVectors.json(#require(old.calls.first).params)
                == ReviewVectors.json(#require(new.calls.first).params))
        #expect(store.entry(for: Self.newKey).receipt?.review.id == Self.review)
        #expect(store.entry(for: ReviewVectors.key).drafts.isEmpty)
    }

    /// The round is refused, and never goes back to the first computer.
    @Test(arguments: [new, old])
    func aReviewNeitherComputerKnowsIsRefused(holderAfterwards: String) async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let new = ReviewTestClient([Self.gone], computer: Self.new)
        let computers = [old, new]
        let outbox = ReviewRoundOutbox(
            store: phone.drafts, reads: phone.reads, resolve: { id in computers.first { $0.computerID == id } },
            findHolder: { _, refusedBy in refusedBy == Self.old ? Self.new : holderAfterwards })

        #expect(try await outbox.send(Self.oldKey, target: Self.round) == .refused(.reviewNotFound))
        await outbox.retryPending()
        #expect(await old.calls.count == 1)
        #expect(await new.calls.count == 1)
        let held = try phone.reopenedDrafts().entry(for: Self.newKey)
        #expect(held.disposition == .refused)
        #expect(held.refusal == .reviewNotFound)
        #expect(held.drafts == [Self.note], "the refused note was lost")
    }

    /// The Fonso still lives where the review isn't, so the review is gone.
    @Test func aReviewGoneFromItsFonsosComputerIsRefused() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let outbox = phone.outbox([old], holder: Holder(Self.old))
        #expect(try await outbox.send(Self.oldKey, target: Self.round) == .refused(.reviewNotFound))
        #expect(phone.drafts.entry(for: Self.oldKey).drafts == [Self.note])
    }

    /// Neither an unknown holder nor one that doesn't answer refuses the round.
    @Test func aRoundWaitsUntilItsFonsosComputerIsKnownAndAnswers() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let new = ReviewTestClient([Self.busy, try Self.accepted()], computer: Self.new)
        let holder = Holder(nil)
        let outbox = phone.outbox([old, new], holder: holder)

        guard case .waiting = try await outbox.send(Self.oldKey, target: Self.round) else {
            Issue.record("the round didn't wait for the Fonso's computer"); return
        }
        let frozen = try #require(phone.drafts.entry(for: Self.oldKey).pending)
        #expect(holder.asked == [Self.old], "one try looked more than once")
        await outbox.retryPending()
        #expect(holder.asked == [Self.old, Self.old])
        #expect(phone.drafts.entry(for: Self.oldKey).disposition == .waiting)
        #expect(phone.drafts.entry(for: Self.oldKey).pending == frozen)

        holder.computer = Self.new
        await outbox.retryPending()
        #expect(phone.drafts.entry(for: Self.newKey).disposition == .waiting)
        #expect(phone.drafts.entry(for: Self.newKey).pending == frozen)
        await outbox.retryPending()
        #expect(phone.drafts.pendingKeys.isEmpty)
        #expect(phone.drafts.entry(for: Self.newKey).receipt != nil)
        #expect(await old.calls.count == 1, "a computer that said no was asked again")
        #expect(await new.calls.map { $0.params["sendId"] as? String } == [frozen.sendId, frozen.sendId])
    }

    /// The old computer says that the Fonso left, and yet holds it: it came back.
    @Test func aFonsoThatCameBackIsAskedOnItsComputerAgain() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.released, try Self.accepted()], computer: Self.old)
        let outbox = phone.outbox([old], holder: Holder(Self.old))
        guard case .waiting = try await outbox.send(Self.oldKey, target: Self.round) else {
            Issue.record("the round didn't wait"); return
        }
        #expect(await old.calls.count == 1)
        await outbox.retryPending()
        #expect(await old.calls.count == 2)
        #expect(phone.drafts.entry(for: Self.oldKey).receipt != nil)
    }

    @Test func anAppClosedBetweenTheMoveAndTheSendGoesOnAtTheNewComputer() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let unused = ReviewTestClient([], computer: Self.new)
        var moved = false
        // The new computer is paired when the notes move, and out of reach right after.
        let first = ReviewRoundOutbox(
            store: phone.drafts, reads: phone.reads, resolve: { $0 == Self.old ? old : moved ? nil : unused },
            findHolder: { _, _ in Self.new })
        first.onMove = { _, _ in moved = true }
        guard case .waiting = try await first.send(Self.oldKey, target: Self.round) else {
            Issue.record("the moved round wasn't left waiting"); return
        }
        #expect(moved)

        let store = try phone.reopenedDrafts()
        #expect(store.pendingKeys == [Self.newKey])
        let new = ReviewTestClient([try Self.accepted()], computer: Self.new)
        await ReviewRoundOutbox(store: store, resolve: { $0 == Self.new ? new : old }).retryPending()
        #expect(await old.calls.count == 1)
        #expect(await new.calls.count == 1)
        #expect(try await ReviewVectors.json(#require(new.calls.first).params)
                == ReviewVectors.json(#require(old.calls.first).params))
        #expect(store.entry(for: Self.newKey).receipt != nil)
    }

    /// The round may have arrived, so only the computer it went to can tell.
    @Test func aLostReplyNeverMovesTheRound() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([.lost, .lost], computer: Self.old)
        let new = ReviewTestClient([], computer: Self.new)
        let holder = Holder(Self.new)
        let outbox = phone.outbox([old, new], holder: holder)
        guard case .uncertain = try await outbox.send(Self.oldKey, target: Self.round) else {
            Issue.record("a lost reply wasn't held as uncertain"); return
        }
        await outbox.retryPending()
        #expect(await old.calls.count == 2)
        #expect(await new.calls.isEmpty)
        #expect(holder.asked.isEmpty)
        #expect(phone.drafts.entry(for: Self.oldKey).disposition == .uncertain)
    }

    /// Words already written for the new computer's copy of the review aren't
    /// part of the round that moves there, so they're still unsent after it.
    @Test func wordsAlreadyOnTheNewComputerStayUnsent() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let notes = try Self.keptReview().notes
        let other = ReviewNoteDraft(clientNoteId: "other", kind: .comment, text: "Written on the new computer")
        let reply = ReviewReplyDraft(id: "reply", note: notes[0].id, text: "And this")
        try phone.drafts.save(other, for: Self.newKey)
        try phone.drafts.save(ReviewNoteDraft(clientNoteId: "c4", kind: .comment, text: "Same id, other words"), for: Self.newKey)
        try phone.drafts.save(reply, on: notes[0], for: Self.newKey)
        try phone.drafts.mark(.done, on: notes[1], for: Self.newKey)
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let new = ReviewTestClient([try Self.accepted()], computer: Self.new)
        guard case .sent = try await phone.outbox([old, new], holder: Holder(Self.new)).send(Self.oldKey, target: Self.round) else {
            Issue.record("the round didn't follow its Fonso"); return
        }
        let left = try phone.reopenedDrafts().entry(for: Self.newKey)
        #expect(left.drafts.map(\.text) == ["Written on the new computer", "Same id, other words"])
        #expect(left.edits.replies == [reply])
        #expect(left.edits.states.map(\.note) == [notes[1].id])
        #expect(Set((left.rememberedNotes ?? [:]).keys) == [notes[0].id, notes[1].id])
    }

    /// A reader on the old computer, open on the review with the phone's note.
    private func openReader(_ phone: Phone, old: ReviewTestClient, new: any ManagementClient) async throws
        -> (model: ReviewReaderModel, services: ReviewServices) {
        let services = ReviewServices(drafts: phone.drafts, reads: phone.reads)
        services.start(resolve: { $0 == Self.old ? old : $0 == Self.new ? new : nil },
                       name: { $0 == Self.new ? "Studio" : "Attic" })
        let model = ReviewReaderModel(
            path: ReviewVectors.path, file: "We ship in three phases.\n", sha256: Self.version, computerID: Self.old,
            target: ReviewTarget(agentID: Self.agent, agentName: "Ada"), client: old, computerName: "Attic", services: services)
        await model.open()
        #expect(model.drafts == [Self.note])
        return (model, services)
    }

    private static func listing() throws -> ReviewTestClient.Reply {
        let kept = try keptReview()
        let summary = ReviewSummary(
            id: kept.id, agentId: kept.agentId, askId: nil, subject: kept.subject, createdAtMs: kept.createdAtMs,
            updatedAtMs: kept.updatedAtMs, rounds: kept.rounds.count, notes: kept.notes.count, openNotes: kept.notes.count)
        return .data(try JSONEncoder().encode(["reviews": [summary]]))
    }

    /// The app's own round sender does the move and gets the answer while the
    /// reader is open, so the reader learns of both from it.
    @Test func anOpenReaderGoesOnWithItsNotes() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([try Self.listing(), Self.gone], computer: Self.old)
        let accepted = try ReviewVectors.decode(ReviewRoundReceipt.self, "second-round.json", ["round", "reply"])
        let new = OpenReviewComputer(id: Self.new, review: accepted.review, rounds: [Self.busy, try Self.accepted()])
        let (model, services) = try await openReader(phone, old: old, new: new)
        let outbox = try #require(services.outbox)
        await model.send()
        #expect(model.sending == .waiting)
        #expect(model.key == Self.oldKey)
        let marks = model.marks.map(\.id)

        services.findHolders { _, _ in Self.new }
        await outbox.retryPending()
        #expect(model.key == Self.newKey)
        #expect(model.computerID == Self.new)
        #expect(model.computerName == "Studio")
        #expect(model.versionTexts.computer == Self.new)
        #expect(model.screen?.location == ReviewLocation(computer: Self.new, review: Self.review))
        #expect(model.sending == .waiting)
        #expect(model.drafts == [Self.note])
        #expect(model.marks.map(\.id) == marks, "the move changed the notes on the page")

        await outbox.retryPending()
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { model.sending == .idle }
        #expect(model.drafts.isEmpty)
        #expect(model.review?.notes.map(\.clientNoteId) == ["c1", "c2", "c3", "c4"])
        #expect(model.marks.count == 4)
        #expect(await new.rounds == 2)
        #expect(await old.calls.count == 2)
    }

    @Test func anOpenReaderKeepsNotesNeitherComputerTakes() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([try Self.listing(), Self.gone], computer: Self.old)
        let new = OpenReviewComputer(id: Self.new, review: try Self.keptReview(), rounds: [Self.gone])
        let (model, services) = try await openReader(phone, old: old, new: new)
        await model.send()
        #expect(model.sending == .waiting)
        services.findHolders { _, _ in Self.new }
        await services.outbox?.retryPending()
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { model.sending != .waiting }
        #expect(model.sending == .refused("Studio doesn't have this review anymore."))
        #expect(model.drafts == [Self.note])
        #expect(await new.rounds == 1, "a refused round was sent again by itself")
        model.editRefused()
        #expect(model.canWrite)
        #expect(model.drafts == [Self.note])
    }

    @Test func aNotificationOpensAReviewThatMoved() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone], computer: Self.old)
        let status = Data(#"{"entries":[{"path":"<project-root>/plan.md","status":"exists","size":772,"mtimeMs":1}]}"#.utf8)
        let new = ReviewTestClient(
            [.data(try ReviewVectors.data("open-with-three-notes.json", ["open", "reply", "review"])), .data(status)],
            computer: Self.new)
        let services = ReviewServices(drafts: phone.drafts, reads: phone.reads)
        services.start(resolve: { $0 == Self.new ? new : old }, name: { $0 == Self.new ? "Studio" : "Attic" })
        services.findHolders { _, _ in Self.new }
        let opened = try await ReviewOpening.resolve(
            reviewID: Self.review, computerID: Self.old, client: old, computerName: "Attic", services: services,
            agentName: { _ in "Ada" })
        #expect(opened.document == .file(path: ReviewVectors.path, line: nil, size: 772))
        #expect(opened.scope.client.computerID == Self.new)
        #expect(opened.scope.computerName == "Studio")
        #expect(opened.scope.reviewTarget == ReviewTarget(agentID: Self.agent, agentName: "Ada"))
        #expect(await old.calls.count == 1)
    }

    /// Neither a review nothing on the phone knows the Fonso of, nor one the
    /// new computer doesn't have, is opened; a computer that doesn't answer is
    /// named.
    @Test func aNotificationForAReviewThatCantBeFoundSaysSo() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let old = ReviewTestClient([Self.gone, Self.gone, Self.gone], computer: Self.old)
        let new = ReviewTestClient([Self.gone, .lost], computer: Self.new)
        let services = ReviewServices(drafts: phone.drafts, reads: phone.reads)
        services.start(resolve: { $0 == Self.new ? new : old }, name: { _ in "Studio" })
        services.findHolders { _, _ in Self.new }
        func open(_ review: String) async throws {
            _ = try await ReviewOpening.resolve(
                reviewID: review, computerID: Self.old, client: old, computerName: "Attic", services: services,
                agentName: { _ in nil })
        }
        await #expect(throws: ReviewOpening.Problem.reviewGone) { try await open("<unknown-review>") }
        #expect(await new.calls.isEmpty)
        await #expect(throws: ReviewOpening.Problem.reviewGone) { try await open(Self.review) }
        #expect(await new.calls.count == 1)
        do {
            try await open(Self.review)
            Issue.record("a lost read opened the review")
        } catch {
            #expect(ReviewOpening.sentence(for: error, computerName: "Attic")
                    == "Couldn't open that review. Studio didn't answer.")
        }
    }
}

/// A computer that serves one review to a reader on screen, and answers its
/// rounds from a script.
private actor OpenReviewComputer: ManagementClient {
    nonisolated let computerID: String?
    private let review: DocumentReview
    private var replies: [ReviewTestClient.Reply]
    private(set) var rounds = 0

    init(id: String, review: DocumentReview, rounds: [ReviewTestClient.Reply]) {
        computerID = id
        self.review = review
        replies = rounds
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.reviewGet.rawValue: return try JSONEncoder().encode(review)
        case FedOperation.reviewWatch.rawValue:
            return try JSONEncoder().encode(ReviewWatchPage(review: review.id, cursor: "end", events: [], more: false))
        case FedOperation.reviewRound.rawValue:
            rounds += 1
            guard !replies.isEmpty else { throw ManagementCallError(message: "Unexpected round") }
            switch replies.removeFirst() {
            case let .data(data): return data
            case let .failure(error): throw error
            case .lost, .uncoded: throw URLError(.networkConnectionLost)
            }
        default: throw ManagementCallError(message: "Unexpected review query: \(method)")
        }
    }
}
