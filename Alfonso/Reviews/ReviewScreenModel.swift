import Foundation
import Observation

/// review.watch is a unary cursor read, never a Fed subscription. The screen
/// owns this loop: pushes reduce latency and the active-only timer catches misses.
@Observable @MainActor final class ReviewScreenModel {
    let location: ReviewLocation
    private(set) var review: DocumentReview? {
        didSet { if let review, oldValue != review { onRead?(review) } }
    }
    @ObservationIgnored var onRead: ((DocumentReview) -> Void)?
    private(set) var cursor: String?
    private(set) var problem: String?
    private(set) var isVisible = false
    private(set) var isActive = false

    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let store: ReviewReadStore
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Whether this screen has taken the whole review since it opened. Until
    /// it has, the saved copy is only for drawing at once: a saved copy can
    /// lack fields an older build of the app didn't keep, such as each
    /// round's snapshot, and cursor reads only carry new events, so they'd
    /// never fill those in.
    @ObservationIgnored private var hasReadInFull = false
    /// Where a read of the review on screen is recorded as the reader having
    /// it open, which settles which agent replies are new; nil records none.
    @ObservationIgnored private let viewed: ReviewViewedStore?
    @ObservationIgnored private let now: () -> Date

    init(location: ReviewLocation, client: any ManagementClient, store: ReviewReadStore,
         viewed: ReviewViewedStore? = nil, now: @escaping () -> Date = Date.init,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.location = location
        self.client = client
        self.store = store
        self.viewed = viewed
        self.now = now
        self.sleep = sleep
        let record = store.record(for: location)
        review = record?.review
        cursor = record?.cursor
    }

    /// Feed both reader visibility and scene activity. Leaving either cancels
    /// the timer and in-flight work, so no safety-net query runs in background.
    func setPresentation(visible: Bool, active: Bool) {
        let wasVisible = isVisible
        let wasRunning = isVisible && isActive
        isVisible = visible
        isActive = active
        let shouldRun = visible && active
        guard wasRunning != shouldRun else { return }
        if shouldRun {
            let resuming = wasVisible
            loop = Task { [weak self] in
                var firstRead = !resuming
                while !Task.isCancelled {
                    guard let self else { return }
                    await ManagementReadPriority.withBackground(if: !firstRead) { await refresh() }
                    firstRead = false
                    do { try await sleep(.seconds(15)) } catch { return }
                }
            }
        } else {
            loop?.cancel()
            loop = nil
            refreshing?.cancel()
            generation += 1
            refreshing = nil
        }
    }

    /// Shows the review a sent round's reply carried, so the round's notes
    /// appear at once even before this screen's own read. A copy for another
    /// review, or one older than the review shown, is ignored.
    func adopt(_ newer: DocumentReview) {
        guard newer.id == location.review else { return }
        if let review, newer.updatedAtMs.isOlder(than: review.updatedAtMs) { return }
        review = newer
    }

    func receivedPush(review id: String) async {
        guard id == location.review else { return }
        await ManagementReadPriority.withBackground { await refresh() }
    }

    /// Concurrent pushes share one cursor read. Events are applied before the
    /// cursor is persisted, so a failed disk write can safely replay the page.
    func refresh() async {
        guard isVisible && isActive else { return }
        if let refreshing { await refreshing.value; return }
        generation += 1
        let current = generation
        let work = Task { [weak self] in
            do { try await self?.readChanges() }
            catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                self?.problem = error is ReviewCallRefused || error.managementCode != nil ? nil : error.reasonSentence
            }
        }
        refreshing = work
        await work.value
        if generation == current { refreshing = nil }
    }

    private func readChanges() async throws {
        var next = review
        var nextCursor = cursor
        var needsFullRead = next == nil || !hasReadInFull
        var more = true
        while more {
            try Task.checkCancellation()
            let page: ReviewWatchPage
            do {
                page = try await client.reviewWatch(at: location, cursor: nextCursor)
            } catch let error as ReviewCallRefused where error.refusal == .invalidCursor {
                // Prefrontal reports a stale cursor with the invalid_cursor code.
                cursor = nil
                if let review { try store.save(review: review, cursor: nil, at: location) }
                let full = try await client.reviewGet(at: location)
                try Task.checkCancellation()
                try store.save(review: full, cursor: nil, at: location)
                review = full
                hasReadInFull = true
                problem = nil
                markOpened(full)
                return
            }
            guard page.review == location.review else { throw ReviewReadError.wrongReview }
            if !needsFullRead {
                for event in page.events {
                    do {
                        if try next?.merge(event) != true { needsFullRead = true; break }
                    } catch { needsFullRead = true; break }
                }
            }
            nextCursor = page.cursor
            more = page.more
        }
        if needsFullRead { next = try await client.reviewGet(at: location) }
        try Task.checkCancellation()
        guard let next else { return }
        try store.save(review: next, cursor: nextCursor, at: location)
        review = next
        if needsFullRead { hasReadInFull = true }
        cursor = nextCursor
        problem = nil
        markOpened(next)
    }

    /// Records that the reader has `review` open, as of now. Reads run only
    /// while the reader is on screen and the app in use, so every reply in
    /// `review` has been in front of the reader. The record is never earlier
    /// than the newest of those replies, so a phone clock running behind the
    /// computer's can't leave a reply the reader saw counted as new.
    private func markOpened(_ review: DocumentReview) {
        guard let viewed else { return }
        let nowMs = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
        let newestReply = review.notes.flatMap(\.replies)
            .filter { $0.author.kind == "agent" }
            .compactMap { reply -> Int64? in
                if case let .milliseconds(ms) = reply.createdAtMs { return ms }
                return nil
            }
            .max()
        viewed.markOpened(computer: location.computer, review: location.review,
                          atMs: max(nowMs, newestReply ?? nowMs))
    }
}

enum ReviewReadError: Error { case wrongReview }
