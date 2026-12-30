import Foundation
import os

/// The connection of one chat's list. It hands the shared rules what happened
/// (`ChatListFollower`) and does what they say: opens the watch, reads, comes
/// back at a certain time.
///
/// Everything here runs off the main thread. The screen waits for `news` and
/// takes a `snapshot`.
actor ChatListFeed {
    /// The chat as it is held now.
    struct Snapshot: Sendable {
        let view: ChatListFollower.View
        let entries: [ChatListEntry]
        let runs: [ChatListFollower.Run]
        let state: ChatListState?
        /// The first entry that is different from the last snapshot, or nil
        /// when none is.
        let changedFrom: Int?
        var end: ChatListFollower.End?
        let trouble: ChatListFollower.Trouble?
        let refused: ChatListFollower.Trouble?
        /// How often a watch was opened: the list is up to date as of then.
        let openings: Int
    }

    /// One element whenever something is to be drawn anew. Several changes
    /// become one while the screen is busy.
    nonisolated let news: AsyncStream<Void>

    private let client: any ManagementClient
    private let session: String
    private let harness: String
    private let follower: ChatListFollower
    private let nowMs: @Sendable () -> UInt64
    private let noteNews: AsyncStream<Void>.Continuation
    private var asks: [UInt64: Task<Void, Never>] = [:]
    private var alarm: Task<Void, Never>?
    private var finding: CheckedContinuation<ChatListFollower.Found, Never>?
    private var isClosed = false
    private var openings = 0
    /// The watches that have opened.
    private var opened: Set<UInt64> = []
    /// The wait for another try that the run is in, and when it began by this
    /// phone's clock.
    private var retry: (key: TranscriptLastRun.RetryWaitKey, began: Date)?

    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "chat-list")

    /// `kept` is what `copy` gave earlier. It is drawn at once, before the
    /// computer has answered.
    init(client: any ManagementClient, session: String, harness: String, kept: Data = Data(),
         nowMs: @escaping @Sendable () -> UInt64 = ChatListFeed.sleeplessClock) throws {
        self.client = client
        self.session = session
        self.harness = harness
        self.nowMs = nowMs
        follower = try ChatListFollower(kept: kept)
        (news, noteNews) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        alarm?.cancel()
        for ask in asks.values { ask.cancel() }
        noteNews.finish()
    }

    /// Goes on while the phone sleeps, so a watch that went silent meanwhile
    /// is seen to have done so.
    static let sleeplessClock: @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000 }

    func snapshot() -> Snapshot {
        defer { follower.drawn() }
        var state = follower.state
        state?.lastRun?.retryWaitReceivedAt = retry?.began
        return Snapshot(view: follower.view, entries: follower.entries, runs: follower.runs, state: state,
                        changedFrom: follower.changedFrom, end: follower.end, trouble: follower.trouble, refused: follower.refused, openings: openings)
    }

    /// Says what the screen shows. Costs next to nothing when that leaves
    /// nothing to do, so it may be called with every step of a scroll.
    func shows(_ view: ChatListFollower.View, atEnd: Bool = false, between: ChatListFollower.ClosedNames? = nil) {
        happened(.shows(view, atEnd: atEnd, between: between))
    }

    func leaves() {
        happened(.leaves)
        // The rules drop a search with the screen that asked for it, and say nothing about it.
        finding?.resume(returning: .gone)
        finding = nil
    }

    /// Whether the chat is told of news. Without it, it keeps what it holds.
    func watch(_ may: Bool) { happened(.watch(may)) }

    /// The app came back, or another network is there: whatever waits for its
    /// next try is asked now.
    func connectionMayBeBack() {
        happened(.connection(false))
        happened(.connection(true))
    }

    /// Fetches what stands around a place, for the screen to go there.
    func find(_ target: ChatListFollower.Target) async -> ChatListFollower.Found {
        finding?.resume(returning: .gone)
        finding = nil
        guard !isClosed else { return .gone }
        return await withCheckedContinuation { found in
            finding = found
            happened(.find(target))
        }
    }

    /// What to keep of the chat on disk.
    func copy(mostEntries: Int = 200, mostBytes: Int = 512 * 1_024) -> Data {
        follower.keep(mostEntries: mostEntries, mostBytes: mostBytes)
    }

    func close() {
        isClosed = true
        alarm?.cancel()
        for ask in asks.values { ask.cancel() }
        asks.removeAll()
        finding?.resume(returning: .gone)
        finding = nil
        noteNews.finish()
    }

    private func happened(_ event: ChatListFollower.Event, body: Data = Data()) {
        guard !isClosed else { return }
        let output: ChatListFollower.Output
        do {
            output = try follower.handle(event, body: body, nowMs: nowMs())
        } catch {
            Self.log.error("the chat list's rules failed: \(String(describing: error), privacy: .public)")
            return
        }
        noteRetry(toldBy: body)
        for line in output.log { Self.log.notice("\(line, privacy: .public)") }
        for ask in output.drop { asks.removeValue(forKey: ask)?.cancel() }
        for ask in output.asks { start(ask) }
        if let at = output.wakeAtMs { wake(at: at) }
        if let found = output.found {
            finding?.resume(returning: found)
            finding = nil
        }
        // An opening is news also when it brings nothing new. One of a watch
        // that was dropped meanwhile is none.
        if case .notice(let ask) = event, asks[ask] != nil, opened.insert(ask).inserted {
            openings += 1
            noteNews.yield()
        } else if output.draws {
            noteNews.yield()
        }
    }

    /// The two clocks can differ, so how long a wait has gone on is taken from
    /// the computer's clock alone, when the computer first tells of it.
    private func noteRetry(toldBy body: Data) {
        struct Answer: Decodable { var atMs: Int64? }
        guard let key = follower.state?.lastRun?.retryWaitKey else { return retry = nil }
        guard key != retry?.key else { return }
        let told = (try? JSONDecoder().decode(Answer.self, from: body))?.atMs ?? 0
        let passed = max(0, Double(told) - Double(key.sinceMs ?? told)) / 1_000
        retry = (key, Date.now.addingTimeInterval(-passed))
    }

    private func wake(at time: UInt64) {
        alarm?.cancel()
        let now = nowMs()
        let wait = Duration.milliseconds(Int64(clamping: time > now ? time - now : 0))
        alarm = Task { [weak self] in
            try? await Task.sleep(for: wait, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.happened(.tick)
        }
    }

    private func start(_ ask: ChatListFollower.Ask) {
        var params = ask.members
        params["session"] = session
        params["harness"] = harness
        let client = client
        let report: @Sendable (ChatListFollower.Event, Data) async -> Void = { [weak self] event, body in
            await self?.happened(event, body: body)
        }
        asks[ask.id] = Task { [weak self, params] in
            if ask.isWatch {
                await Self.follow(ask, on: client, params: params, report: report)
            } else if ask.isOnScreen {
                await Self.read(ask, on: client, params: params, report: report)
            } else {
                await ManagementReadPriority.withBackground {
                    await Self.read(ask, on: client, params: params, report: report)
                }
            }
            await self?.over(ask.id)
        }
    }

    private func over(_ ask: UInt64) {
        asks[ask] = nil
        opened.remove(ask)
    }

    private static func follow(_ ask: ChatListFollower.Ask, on client: any ManagementClient, params: [String: any Sendable],
                               report: @Sendable (ChatListFollower.Event, Data) async -> Void) async {
        do {
            let watch = try await client.watch(method: ask.method, params: params)
            for await event in watch.events {
                switch event {
                case .notice(let body): await report(.notice(ask.id), body)
                case .ended(let end): await report(.ended(ask.id, .init(end)), Data())
                }
            }
        } catch let end as ManagementWatchEnd {
            await report(.ended(ask.id, .init(end) ?? .routeDead), Data())
        } catch {
            await report(.ended(ask.id, .init(error)), Data())
        }
    }

    private static func read(_ ask: ChatListFollower.Ask, on client: any ManagementClient, params: [String: any Sendable],
                             report: @Sendable (ChatListFollower.Event, Data) async -> Void) async {
        do {
            let body = try await client.call(method: ask.method, params: params)
            await report(.answer(ask.id), body)
        } catch {
            await report(.failed(ask.id, .init(error)), Data())
        }
    }
}

extension ChatListFollower.Trouble {
    /// Nil when the phone closed the watch itself.
    init?(_ end: ManagementWatchEnd) {
        switch end.reason {
        case ManagementWatchEnd.unsubscribed:
            return nil
        case ManagementWatchEnd.sessionLost:
            self = .routeDead
        case ManagementWatchEnd.moduleError:
            self = .refused(code: end.moduleErrorCode ?? end.reason, message: end.moduleErrorMessage ?? "",
                            detail: end.moduleErrorDetail)
        case let reason where WatchLoop.connectionReasons.contains(reason) || WatchLoop.moduleRestartReasons.contains(reason):
            self = .other(reason)
        default:
            self = .refused(code: end.reason, message: "", detail: nil)
        }
    }

    init(_ error: any Error) {
        if let refusal = error as? ManagementCallError, let code = refusal.code {
            self = .refused(code: code, message: refusal.message, detail: refusal.detail)
        } else if error is CancellationError {
            self = .other("cancelled")
        } else {
            self = .routeDead
        }
    }
}
