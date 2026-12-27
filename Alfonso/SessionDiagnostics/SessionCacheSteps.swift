import Foundation

/// One chat session's prompt-cache steps, followed live from the usage feed.
///
/// A screen calls `run()` while it is visible. With the joined read, the
/// store opens the newest context page, then subscribes and catches up from
/// that page's live position. Catching up covers steps committed before the
/// subscription opened. Older context pages are read only as needed and never
/// move the live position.
///
/// On a computer without the joined read, the subscription opens before the
/// two original reads: stored history, then the retained live feed. Either
/// way the subscription loop reads once per new notice and catches up again
/// after a reconnect.
///
/// A later `run()`, after the page was left or the app was in the background,
/// keeps the steps and goes on after the held cursor. The feed announces every
/// change to a step, so nothing has to be read again.
///
/// Two kinds of row arrive and are joined on the step's identity, its harness
/// and its `step_ref`: a feed row supersedes the history step for the same step,
/// and a row seen twice replaces itself, because the provider re-sends a step
/// whenever anything about it changes.
///
/// The two cursor spaces stay apart. A feed read's `after` is always the last
/// feed cursor held; the integer cursor a history step carries stays in that
/// row and is never passed as `after`, and a feed cursor never stands in for one.
@MainActor @Observable
final class SessionCacheSteps {
    /// What the screen shows about the session as a whole.
    enum State: Equatable {
        /// Reading, with no answer yet.
        case loading
        /// The feed answered. It may hold no rows for the session yet.
        case ready
        /// This computer will not show this session's steps, and reading again
        /// is not what would change that.
        case unavailable(UnavailableReason)
        /// A read or subscription failed in a way another attempt may fix. The
        /// code is the provider's refusal when it sent one.
        case failed(code: String?)
    }

    /// Why a session's steps cannot be shown from this computer at all.
    enum UnavailableReason: Equatable, Sendable {
        /// The provider refused this caller `not_permitted`: the computer does
        /// not accept this phone's route as one it may read the feed through.
        case notPermitted
        /// A filtered read came back `malformed`, which is how a provider that
        /// predates the session filter answers one. Its unfiltered rows are
        /// every agent's, so they are never shown as this session's.
        case cannotFilterBySession
        /// The computer's catalog has no `usage.steps.read`: it does not offer
        /// these reads at all.
        case notOffered
    }

    /// The session's steps, oldest first, one row per step identity and the last
    /// row seen for it.
    private(set) var steps: [CacheStepRow] = []
    /// Whether the last history reply reports steps older than its window.
    /// The retained feed cannot establish whether older history exists.
    private(set) var hasEarlierSteps = false
    private(set) var state: State = .loading

    enum EarlierPageState: Equatable {
        case idle, loading, failed
    }

    private(set) var earlierPageState: EarlierPageState = .idle
    private(set) var latestPrompt: UsageStepsContextReply.LatestPrompt?
    var canLoadEarlier: Bool { state == .ready && before != nil }
    private var before: String?
    private var hasContextPage = false
    /// Marks the snapshot a paging request started from. Either cursor can
    /// expire while the other read is in flight.
    private var contextGeneration = 0
    private var readingFeed = false
    private var needsFeedRead = false

    /// The last feed cursor held: where the next read starts. Never a history
    /// step's cursor.
    private var feedCursor: String?
    /// Whether the history was read, so a later `run()` doesn't read it again.
    private var hasHistory = false
    /// The feed's newest commit, as the last page read named it.
    private(set) var through: String?
    /// What `run()` waited for, in order. Kept so a screen or a test can see the
    /// pace the store chose without reading the console.
    private(set) var waits: [Duration] = []


    let harness: String
    let session: String
    private let client: any ManagementClient
    private let sleep: @Sendable (Duration) async throws -> Void

    /// How long to wait after a subscription reopens before reading again.
    static let reconnectReadDelay: Duration = .seconds(3)
    /// How often to read while the computer serves no subscription. Reading is
    /// what the subscription stands in for, so this is a poll like any surface's.
    static let pollInterval: Duration = .seconds(5)
    /// The page size the feed is read with, and the history window's size.
    static let pageLimit = UsageStepsRequest.defaultLimit
    /// How long to wait before opening a subscription again after the computer
    /// ended it, so a provider that keeps ending subscriptions is not opened in
    /// a tight loop.
    static let resubscribeDelay: Duration = .seconds(1)

    /// - Parameters:
    ///   - sleep: how `run()` waits. Injected so tests never wait for real.
    init(
        client: any ManagementClient, harness: String, session: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.client = client
        self.harness = harness
        self.session = session
        self.sleep = sleep
    }

    /// Follows the session until the calling task is cancelled.
    ///
    /// Cancelling ends the subscription and every read in progress. A provider
    /// answering that with `cancelled` is the normal end of a subscription this
    /// store ended, never a failure, so nothing is reported and no retry is
    /// scheduled.
    func run() async {
        if await !client.usageStepsAvailable() {
            state = .unavailable(.notOffered)
            return
        }
        do {
            try await openContextIfAvailable()
            try await follow()
        } catch is CancellationError {
            // The screen went away, which is how following a session ends.
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(code: error.usageStepsRefusalCode)
        }
    }

    /// Opens the subscription, catches up, and follows notices until cancelled.
    private func follow() async throws {
        // Subscribe before catching the feed up, so steps committed during
        // that read are announced rather than missed. Without a subscription,
        // the reads go on a timer.
        guard let opened = try await openSubscription() else {
            try await poll()
            return
        }
        guard try await catchUp() else { return }

        var waiting = opened
        // How many subscriptions in a row have ended without ever delivering a
        // notice. One such end is an ordinary resubscribe; two mean the watch is
        // not working, and the store reads on a timer instead of reopening it.
        var endedWithoutNotice = 0
        while !Task.isCancelled {
            var end: ManagementWatchEnd?
            var sawNotice = false
            // The iterator belongs to this loop body and lives for the whole
            // subscription. A notice that lands while a read runs waits in the
            // stream's buffer and is taken after it, so one read per notice and
            // never two at once falls out of the loop's own shape.
            receiving: for await event in waiting.events {
                switch event {
                case let .notice(body):
                    guard let notice = try? UsageStepsNoticeDecoding.notice(from: body) else {
                        continue
                    }
                    sawNotice = true
                    // A notice announces steps up to `through`, so the read
                    // starts where the last one stopped. A `through` equal to
                    // the cursor held announces nothing new and costs no read.
                    if notice.through == feedCursor { continue }
                    guard try await rereadFeed() else { return }
                case let .ended(reason):
                    end = reason
                    break receiving
                }
            }
            if Task.isCancelled { return }
            // A stream that finishes without an end lost its session.
            let reason = end ?? ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
            await waiting.cancel()
            // An end this store caused itself is not the computer failing: it
            // says nothing about whether the watch works.
            if reason.reason != ManagementWatchEnd.unsubscribed { endedWithoutNotice += 1 }
            if sawNotice { endedWithoutNotice = 0 }
            guard let resumed = try await resume(after: reason) else {
                // Without a subscription the session is still read, on a timer,
                // unless the end showed the session can't be shown at all.
                if case .unavailable = state { return }
                try await ManagementReadPriority.withBackground { try await poll() }
                return
            }
            // After any reconnect, one more read takes the rows committed while
            // the subscription was down; `resume` already waited out
            // `reconnectReadDelay` for them.
            guard try await rereadFeed() else { return }
            if endedWithoutNotice >= 2 {
                try await ManagementReadPriority.withBackground { try await poll() }
                return
            }
            waiting = resumed
        }
    }

    // MARK: Subscription

    private func rereadFeed() async throws -> Bool {
        try await ManagementReadPriority.withBackground { try await readFeed(after: feedCursor) }
    }

    /// Opens the session's subscription, or nil when the computer will not serve
    /// one, in which case the store reads every few seconds instead.
    ///
    /// A provider that refuses the subscription with `malformed` predates the
    /// session filter. Its filtered read still works, so the store keeps
    /// reading; an unfiltered read is never substituted, because its rows belong
    /// to every agent.
    private func openSubscription() async throws -> (any ManagementWatch)? {
        do {
            return try await client.usageStepsSubscribe(harness: harness, session: session)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            switch error.usageStepsRefusal {
            case .notPermitted?:
                state = .unavailable(.notPermitted)
            default:
                break
            }
            return nil
        }
    }

    /// Acts on a subscription's end, and says which subscription to wait on
    /// next, or nil for the store to read on a timer instead.
    ///
    /// It takes no read of its own: the follow loop issues every read, one at a
    /// time, so the flush after a reconnect can never overlap the read a notice
    /// starts.
    private func resume(after end: ManagementWatchEnd) async throws -> (any ManagementWatch)? {
        if Task.isCancelled { return nil }
        switch end.reason {
        case ManagementWatchEnd.unsubscribed:
            // This store ended the subscription, or the provider treated a lost
            // route as a cancel. Either way nothing was read for it, so the
            // flush after reopening covers it.
            break
        case ManagementWatchEnd.moduleError:
            switch end.moduleErrorCode {
            case "lagged":
                // The subscriber fell behind its queue. The flush after the
                // reopened subscription reads from the cursor held, which covers
                // what the queue dropped.
                break
            case "not_permitted":
                state = .unavailable(.notPermitted)
                return nil
            default:
                // A provider that refuses its own watch still reads the feed.
                try await wait(Self.resubscribeDelay)
                return nil
            }
        case ManagementWatchEnd.notExposed, ManagementWatchEnd.notWatch,
             ManagementWatchEnd.unsupported, ManagementWatchEnd.revoked,
             ManagementWatchEnd.invalidRequest:
            // The computer or the session won't serve the watch: read on a
            // timer instead of reopening it in a loop.
            return nil
        default:
            break
        }
        guard let reopened = try await openSubscription() else { return nil }
        // A step that has just finished can take a few seconds to be committed,
        // so the flush waits a moment before the follow loop reads again.
        try await wait(Self.reconnectReadDelay)
        return reopened
    }

    // MARK: Reads

    private func openContextIfAvailable() async throws {
        let offered = await client.isOperationAvailable(FedOperation.usageStepsContext.rawValue)
        try Task.checkCancellation()
        if offered {
            if hasContextPage { return }
            do {
                try await reloadContext()
                return
            } catch where error.usageStepsContextNotAvailable {
                // The catalog can be out of date. The two separate reads may
                // still work even when the joined read is not admitted.
            }
        }
        if hasContextPage {
            contextGeneration += 1
            hasContextPage = false
            before = nil
            latestPrompt = nil
            feedCursor = nil
            through = nil
            steps = []
            hasEarlierSteps = false
            if earlierPageState == .failed { earlierPageState = .idle }
            state = .loading
        }
    }

    /// Replaces the held window and resets both positions to the opening page.
    private func reloadContext() async throws {
        let generation = contextGeneration
        let page: UsageStepsContextReply
        do {
            page = try await client.usageStepsContext(.init(
                harness: harness, session: session, limit: UsageStepsContextRequest.newestLimit))
        } catch {
            try Task.checkCancellation()
            guard contextGeneration == generation else { return }
            throw error
        }
        try Task.checkCancellation()
        guard contextGeneration == generation else { return }
        contextGeneration += 1
        steps = []
        merge(rows: page.steps)
        hasContextPage = true
        hasHistory = false
        latestPrompt = page.latestPrompt
        before = page.earlierSteps ? page.next : nil
        hasEarlierSteps = page.earlierSteps
        feedCursor = page.through
        through = page.through
        if earlierPageState == .failed { earlierPageState = .idle }
        state = .ready
    }

    func loadEarlier() async {
        guard canLoadEarlier, let before, earlierPageState != .loading else { return }
        let generation = contextGeneration
        earlierPageState = .loading
        defer { if earlierPageState == .loading { earlierPageState = .idle } }
        do {
            let page: UsageStepsContextReply
            do {
                page = try await client.usageStepsContext(.init(
                    harness: harness, session: session, limit: UsageStepsContextRequest.earlierLimit, before: before))
            } catch where error.usageStepsRefusal == .cursorExpired {
                try Task.checkCancellation()
                guard contextGeneration == generation else { return }
                try await reloadContext()
                // Also catch up if there is no notice waiting. A live read
                // already in flight will restart from the new snapshot.
                if !readingFeed { _ = try await rereadFeed() }
                return
            }
            try Task.checkCancellation()
            guard contextGeneration == generation else { return }
            // A nonadvancing position would load the same page every time the
            // viewport reached the end.
            guard !page.earlierSteps || (page.next != nil && page.next != before) else {
                earlierPageState = .failed
                return
            }
            mergeEarlier(rows: page.steps)
            self.before = page.earlierSteps ? page.next : nil
            hasEarlierSteps = page.earlierSteps
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, contextGeneration == generation else { return }
            earlierPageState = .failed
        }
    }

    /// Reads the legacy history once if needed, then advances the live feed
    /// from the position held, or its beginning if none was recorded yet.
    private func catchUp() async throws -> Bool {
        if !hasContextPage && !hasHistory {
            guard try await loadHistory() else { return false }
        }
        return try await readFeed(after: feedCursor)
    }

    /// The session's stored history, which reaches back further than the feed
    /// holds. Its rows join the feed's on the step's identity.
    private func loadHistory() async throws -> Bool {
        let reply: UsageCacheStepsReply
        do {
            reply = try await client.usageCacheSteps(.newest(harness, session))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            switch error.usageStepsRefusal {
            case .notPermitted?:
                state = .unavailable(.notPermitted)
                return false
            case .malformed?, .unknownHarness?:
                // The provider refuses history's closed request too, or does
                // not read this harness at all. The feed still decides whether
                // the session can be shown.
                return true
            default:
                // Older rows can wait: the feed's rows are the ones that move,
                // and a history read that failed is tried again on the next
                // `cursor_expired`.
                return true
            }
        }
        merge(rows: reply.steps)
        hasHistory = true
        hasEarlierSteps = reply.earlierSteps
        return true
    }

    /// Reads the feed from `after`, oldest first, following `next` until it is
    /// null. Returns false when the session can't be shown at all, which tells
    /// the caller to stop following it.
    private func readFeed(after: String?) async throws -> Bool {
        // A refresh from a history page can overlap a subscription notice.
        // Drain those reads together rather than letting replies race each other.
        if readingFeed {
            needsFeedRead = true
            return true
        }
        readingFeed = true
        defer { readingFeed = false }
        var after = after
        repeat {
            needsFeedRead = false
            guard try await readFeedPages(after: after) else { return false }
            after = feedCursor
        } while needsFeedRead && !Task.isCancelled
        return true
    }

    private func readFeedPages(after: String?) async throws -> Bool {
        var next = after
        // The cursors this read has started from, so a provider that repeats one
        // ends the read rather than making the phone page forever.
        var askedFor: Set<String> = []
        while !Task.isCancelled {
            if let next {
                guard askedFor.insert(next).inserted else { return true }
            }
            let request = UsageStepsRequest.session(harness, session, after: next, limit: Self.pageLimit)
            let generation = contextGeneration
            let page: UsageStepsReply
            do {
                page = try await client.usageStepsRead(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if contextGeneration != generation {
                    next = feedCursor
                    askedFor.removeAll()
                    continue
                }
                switch error.usageStepsRefusal {
                case .notPermitted?:
                    state = .unavailable(.notPermitted)
                    return false
                case .malformed?:
                    // The filter is what the provider can't read, and an
                    // unfiltered read would return every agent's rows as this
                    // session's. Show the session as not available instead.
                    state = .unavailable(.cannotFilterBySession)
                    return false
                case .cursorExpired?:
                    if hasContextPage {
                        try await reloadContext()
                        next = feedCursor
                        continue
                    }
                    // History recovers rows lost to retention. The refusal's
                    // through already covers every committed row, so a read
                    // after it can only return later commits, not the lost rows.
                    guard try await loadHistory() else { return false }
                    feedCursor = error.usageStepsRefusalThrough
                    next = feedCursor
                    continue
                case .draining?, .lagged?:
                    // The provider is stopping or asked the reader to slow
                    // down; another attempt shortly is what it wants.
                    try await wait(Self.pollInterval)
                    next = feedCursor
                    continue
                case .invalidRequest?, .rangeTooLarge?, .subscriptionCapacity?, .cancelled?,
                     .unknownHarness?, .none:
                    // The request is built here and cannot differ next time,
                    // unless the held cursor is what was refused. A later run
                    // starts over without it.
                    if error.usageStepsRefusal == .invalidRequest {
                        hasContextPage = false
                        before = nil
                        latestPrompt = nil
                        contextGeneration += 1
                        feedCursor = nil
                        hasHistory = false
                    }
                    state = .failed(code: error.usageStepsRefusalCode)
                    return false
                }
            }
            try Task.checkCancellation()
            if contextGeneration != generation {
                next = feedCursor
                askedFor.removeAll()
                continue
            }
            merge(rows: page.rows)
            // Where the next read starts: `next` while pages remain, otherwise
            // `through`. Not the last row this session matched, because a
            // filtered page can hold none of its rows while the feed moves on,
            // and later reads would then rescan every other agent's rows.
            feedCursor = page.next ?? page.through
            through = page.through
            if state != .ready { state = .ready }
            // A filtered page that reached `through` is the last one, even when
            // it holds no matching row.
            guard let following = page.next else { return true }
            next = following
        }
        return true
    }

    /// Reads the feed every few seconds, for a computer that serves no usable
    /// subscription.
    private func poll() async throws {
        guard try await catchUp() else { return }
        while !Task.isCancelled {
            try await wait(Self.pollInterval)
            guard try await rereadFeed() else { return }
        }
    }

    // MARK: Waits

    /// Waits, recording the wait and ending it as soon as the task is cancelled.
    private func wait(_ duration: Duration) async throws {
        waits.append(duration)
        try await sleep(duration)
        try Task.checkCancellation()
    }

    // MARK: Joining rows

    private func mergeEarlier(rows: [CacheStepRow]) {
        let indexes = Dictionary(uniqueKeysWithValues: steps.enumerated().map { ($0.element.identity, $0.offset) })
        var prefix: [CacheStepRow] = []
        var seen: [CacheStepIdentity: Int] = [:]
        for row in rows {
            if let index = indexes[row.identity] {
                // A history page must not overwrite an update already read
                // from the live feed.
                if steps[index].cursor == nil { steps[index] = row }
            } else if let index = seen[row.identity] {
                prefix[index] = row
            } else {
                seen[row.identity] = prefix.count
                prefix.append(row)
            }
        }
        steps.insert(contentsOf: prefix, at: 0)
    }

    /// Applies rows in the order they arrived, keeping the last row per step
    /// identity.
    ///
    /// The list stays in that order rather than being sorted by when each step
    /// happened, because "last row seen wins" is stated over the order the rows
    /// arrive in: sorting could move an updated row out of the place that shows
    /// it was the one that superseded its earlier version.
    func merge(rows: [CacheStepRow]) {
        guard !rows.isEmpty else { return }
        var indexes: [CacheStepIdentity: Int] = [:]
        for (index, row) in steps.enumerated() { indexes[row.identity] = index }
        for row in rows {
            if let existing = indexes[row.identity] {
                steps[existing] = row
            } else {
                indexes[row.identity] = steps.count
                steps.append(row)
            }
        }
    }
}
