import Foundation

/// Sends rounds, and keeps trying until a computer takes or refuses them.
///
/// Unlike chat receipts, review send ids have no expiry. Both a failed dial and
/// a lost reply may be retried forever, but only on the same computer, since it
/// alone knows whether the round already arrived.
///
/// A round goes to another computer only after the one it was for said that the
/// review isn't there (`ReviewRefusal.mayHaveMoved`), which means it saved
/// nothing. A Fonso takes its reviews along when it moves, so the round then
/// follows it, unchanged and under the same send id.
@MainActor final class ReviewRoundOutbox {
    enum Outcome: Equatable {
        case sent(ReviewRoundReceipt)
        case waiting(String)
        case refused(ReviewRefusal)
        case uncertain(String)
    }

    typealias Resolve = @MainActor (String) -> (any ManagementClient)?
    /// The id of the paired computer that holds the Fonso `agent` now, or nil
    /// when that isn't known. `refusedBy` is the computer that said the review
    /// isn't there, so naming it takes an answer newer than its refusal.
    typealias FindHolder = @MainActor (_ agent: String, _ refusedBy: String) async -> String?

    private static let closed = ReviewRefusal(code: "account_deleted", detail: nil)
    private let store: ReviewDraftStore
    private let reads: ReviewReadStore?
    private let viewed: ReviewViewedStore?
    private let resolve: Resolve
    private let findHolder: FindHolder
    private var attempts: [ReviewDraftKey: Task<Outcome, Never>] = [:]
    /// What each round sent since launch came back with, by its send id. A
    /// reader that waits for a round finds the answer here when the app's own
    /// retry got it first.
    private var receipts: [String: ReviewRoundReceipt] = [:]
    var accountDeleted: @MainActor () -> Bool = { false }
    /// Called as soon as everything saved under a key belongs to another
    /// computer, before the round is sent there.
    var onMove: @MainActor (_ key: ReviewDraftKey, _ computer: String) -> Void = { _, _ in }

    func refuseDeletedAccount() throws {
        for task in attempts.values { task.cancel() }
        for key in store.pendingKeys {
            try store.mark(.refused, for: key, refusal: Self.closed)
        }
    }

    /// Without `findHolder`, no holder is ever known, so a round whose review
    /// may have moved waits.
    init(store: ReviewDraftStore, reads: ReviewReadStore? = nil, viewed: ReviewViewedStore? = nil,
         resolve: @escaping Resolve, findHolder: @escaping FindHolder = { _, _ in nil }) {
        self.store = store
        self.reads = reads
        self.viewed = viewed
        self.resolve = resolve
        self.findHolder = findHolder
    }

    func forgetAccount() {
        for task in attempts.values { task.cancel() }
        receipts = [:]
    }

    func receipt(for sendId: String) -> ReviewRoundReceipt? { receipts[sendId] }

    func send(_ key: ReviewDraftKey, target: ReviewSubmission.Target, leavingEmptyNotes: Bool = false) async throws -> Outcome {
        _ = try store.prepare(key, target: target, leavingEmptyNotes: leavingEmptyNotes)
        return await retry(key)
    }

    /// Use at launch, on reconnect, and on foreground entry. Refused payloads
    /// stay held for an explicit edit rather than being sent in a retry loop.
    func retryPending() async {
        for key in store.pendingKeys where store.entry(for: key).disposition != .refused {
            _ = await retry(key)
        }
    }

    /// Own this task at app scope, not at reader scope, so leaving the file does
    /// not abandon a round. The persisted queue can resume after process death.
    func run(retryInterval: Duration = .seconds(5)) async {
        while !Task.isCancelled {
            await retryPending()
            do { try await Task.sleep(for: retryInterval) } catch { return }
        }
    }

    private func retry(_ key: ReviewDraftKey) async -> Outcome {
        if let attempt = attempts[key] { return await attempt.value }
        let attempt = Task { await attemptOnce(key) }
        attempts[key] = attempt
        let outcome = await attempt.value
        attempts[key] = nil
        return outcome
    }

    private func attemptOnce(_ key: ReviewDraftKey) async -> Outcome {
        let closed = Self.closed
        if accountDeleted() || store.entry(for: key).refusal == closed { return .refused(closed) }
        guard let submission = store.entry(for: key).pending else {
            if let receipt = store.entry(for: key).receipt { return .sent(receipt) }
            return .waiting("There is no pending round.")
        }
        // This computer already said that the review isn't there. It may be
        // switched off for good by now, so it isn't asked again.
        if store.entry(for: key).disposition == .waiting, let refusal = store.entry(for: key).refusal, refusal.mayHaveMoved {
            return await follow(key, after: refusal)
        }
        guard let client = resolve(key.computer) else {
            return .waiting("The computer holding this review is unavailable.")
        }
        do {
            // Persist uncertainty before dispatch: closing the app during the
            // await must never turn a possibly delivered payload into a new send.
            try store.mark(.uncertain, for: key)
            let receipt = try await client.reviewSend(submission, computer: key.computer)
            if accountDeleted() || store.entry(for: key).refusal == closed { return .refused(closed) }
            do { try store.confirm(receipt, for: key) } catch {
                // The computer has the round, though its reply can't be filed
                // here: it leaves out a note, or its review has other notes
                // waiting on this phone.
                try? store.mark(.uncertain, for: key, message: error.reasonSentence, arrived: true)
                return .uncertain(error.reasonSentence)
            }
            receipts[submission.sendId] = receipt
            return .sent(receipt)
        } catch let error as ReviewCallRefused where error.refusal != .agentMoving {
            if accountDeleted() || store.entry(for: key).refusal == closed { return .refused(closed) }
            if error.refusal.mayHaveMoved {
                do { try store.mark(.waiting, for: key, refusal: error.refusal) }
                catch { return .uncertain(error.reasonSentence) }
                return await follow(key, after: error.refusal)
            }
            return refuse(key, error.refusal, at: error.index)
        } catch {
            if accountDeleted() || store.entry(for: key).refusal == closed { return .refused(closed) }
            // While its Fonso moves, the computer saves nothing and says so. The
            // same round goes again, under the same id.
            let isKnownUnsent = error.provedNotSent || error is ReviewCallRefused
            let disposition: ReviewSendDisposition = isKnownUnsent ? .waiting : .uncertain
            do { try store.mark(disposition, for: key, message: error.reasonSentence, arrived: error is ReviewReplyUnreadable) }
            catch { return .uncertain(error.reasonSentence) }
            return disposition == .waiting ? .waiting(error.reasonSentence) : .uncertain(error.reasonSentence)
        }
    }

    private func refuse(_ key: ReviewDraftKey, _ refusal: ReviewRefusal, at index: ReviewRoundRefusalIndex? = nil) -> Outcome {
        do { try store.mark(.refused, for: key, refusal: refusal, at: index) }
        catch { return .uncertain(error.reasonSentence) }
        return .refused(refusal)
    }

    /// Looks up where the round's Fonso lives, now that the computer in `key`
    /// has said the review isn't there, and sends the round there. While the
    /// phone can't tell, the round waits and the next retry looks again.
    private func follow(_ key: ReviewDraftKey, after refusal: ReviewRefusal) async -> Outcome {
        let waiting = Outcome.waiting("The computer holding this review isn't known yet.")
        // With no Fonso to look up, waiting could never end.
        guard let agent = agent(of: key) else { return refuse(key, refusal) }
        let holder = await findHolder(agent, key.computer)
        if accountDeleted() || store.entry(for: key).refusal == Self.closed { return .refused(Self.closed) }
        guard let holder else { return waiting }
        if holder == key.computer {
            // A computer that says its Fonso left can only be the holder again
            // because the Fonso came back, so it's asked again on the next retry.
            guard refusal == .agentMovedAway else { return refuse(key, refusal) }
            try? store.mark(.waiting, for: key)
            return waiting
        }
        // It already said that the review isn't there. Asking it again could
        // send the round back and forth between two computers forever.
        if store.entry(for: key).refusedBy?.contains(holder) == true { return refuse(key, refusal) }
        guard resolve(holder) != nil, let moved = try? move(key, to: holder) else { return waiting }
        return await retry(moved)
    }

    /// The Fonso a round is for: the one a new review names, or the one the
    /// phone's copy of the review names.
    private func agent(of key: ReviewDraftKey) -> String? {
        switch store.entry(for: key).pending?.target {
        case let .create(agent, _)?: agent
        case let .round(review, _)?:
            store.agent(ofReview: review, on: key.computer) ?? reads?.agent(ofReview: review, on: key.computer)
        case nil: nil
        }
    }

    /// Gives everything saved under `key` to `computer`, and returns the key it
    /// has there. Nil while another round for the same review hasn't settled there.
    ///
    /// The drafts file changes in one write, and that write is the move: before
    /// it the round still belongs to the old computer, after it to the new one.
    /// The copy of the review is written first, so it is there in both cases.
    private func move(_ key: ReviewDraftKey, to computer: String) throws -> ReviewDraftKey? {
        var copied: (from: ReviewLocation, to: ReviewLocation)?
        if case let .review(review) = key.subject {
            let places = (from: ReviewLocation(computer: key.computer, review: review),
                          to: ReviewLocation(computer: computer, review: review))
            if (try? reads?.copy(places.from, to: places.to)) != nil { copied = places }
            if let opened = viewed?.lastOpenedAtMs(computer: key.computer, review: review) {
                viewed?.markOpened(computer: computer, review: review, atMs: opened)
            }
        }
        guard let moved = try store.move(key, to: computer) else { return nil }
        onMove(key, computer)
        if let copied { try? reads?.remove(copied.from) }
        return moved
    }
}
