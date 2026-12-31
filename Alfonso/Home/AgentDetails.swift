import Foundation

/// One page of delegated work, closed asks and the agent's board timeline.
///
/// The three lists advance independently; an absent cursor means exhausted.
/// Unknown kinds, statuses and outcomes decode as plain strings, and an
/// absent time, model or score means prefrontal doesn't know it, never zero.
struct AgentDetailsPage: Decodable, Equatable, Sendable {
    static let readFailureMessage = String(localized: .Home.detailsNotRead)

    var project: ProjectInformation?
    var purpose: String?
    var persona: ConfigurationPersona?
    var seat: String?
    var workspace: AgentFleetWorkspace?
    var reportsTo: AgentReportingLink?
    var reports: [AgentReportingLink]?
    var supervisorAgentId: String?
    var chatStartStatus: AgentChatStartStatus?
    var work: [AgentWorkEntry]
    var closedAsks: [AgentClosedAsk]
    var timeline: AgentTimelinePage
    var workCounts: [String: Int]?
    /// How much of each kind is executing now, on the first work page only:
    /// kinds with a count of zero are omitted, and `{}` means nothing is
    /// running. Queued
    /// launches, unstarted campaign slices and verify steps don't count.
    var runningCounts: [String: Int]?
    /// Every piece of work executing now, newest start first, on the first
    /// work page only, whatever `work` holds: a page full of newer finished
    /// work can't hide a running one. Filtered by the request's kinds, unlike
    /// `runningCounts`, and capped at 50 by prefrontal. Nil when prefrontal doesn't send
    /// it (a later work page, or a prefrontal older than the field).
    var running: [AgentWorkEntry]?
    /// Owner-paused work and its unfiltered census, on the first work page.
    var paused: [AgentWorkEntry]?
    var pausedCounts: [String: Int]?
    /// Work that hasn't started, because no model is free for it yet or a person has to decide first. It's on the first work page only, and
    /// absent there when nothing waits. The same rows can also stand in `work`.
    var waiting: [AgentWorkEntry]?
    /// Full off-page ancestors, kept separate from the paginated work list.
    var parents: [AgentWorkEntry] = []
    var workCursor: String?
    var asksCursor: String?
    var runnerHead: RunnerHeadDetails?

    init(work: [AgentWorkEntry] = [], closedAsks: [AgentClosedAsk] = [],
         timeline: AgentTimelinePage = .init(), workCounts: [String: Int]? = nil,
         runningCounts: [String: Int]? = nil, running: [AgentWorkEntry]? = nil,
         pausedCounts: [String: Int]? = nil, paused: [AgentWorkEntry]? = nil,
         workCursor: String? = nil, asksCursor: String? = nil, project: ProjectInformation? = nil) {
       self.project = project
        self.work = work
        self.closedAsks = closedAsks
        self.timeline = timeline
        self.workCounts = workCounts
        self.runningCounts = runningCounts
        self.running = running
        self.pausedCounts = pausedCounts
        self.paused = paused
        self.workCursor = workCursor
        self.asksCursor = asksCursor
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decodeIfPresent(ProjectInformation.self, forKey: .project)
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose)
        persona = try? container.decodeIfPresent(ConfigurationPersona.self, forKey: .persona)
        seat = try container.decodeIfPresent(String.self, forKey: .seat)
        workspace = try container.decodeIfPresent(AgentFleetWorkspace.self, forKey: .workspace)
        reportsTo = try container.decodeIfPresent(AgentReportingLink.self, forKey: .reportsTo)
        reports = try container.decodeIfPresent([AgentReportingLink].self, forKey: .reports)
        supervisorAgentId = try container.decodeIfPresent(String.self, forKey: .supervisorAgentId)
        chatStartStatus = try? container.decodeIfPresent(AgentChatStartStatus.self, forKey: .chatStartStatus)
        work = try container.decodeIfPresent([AgentWorkEntry].self, forKey: .work) ?? []
        closedAsks = try container.decodeIfPresent([AgentClosedAsk].self, forKey: .closedAsks) ?? []
        timeline = try container.decode(AgentTimelinePage.self, forKey: .timeline)
        workCounts = try container.decodeIfPresent([String: Int].self, forKey: .workCounts)
        runningCounts = try container.decodeIfPresent([String: Int].self, forKey: .runningCounts)
        running = try container.decodeIfPresent([AgentWorkEntry].self, forKey: .running)
        paused = try container.decodeIfPresent([AgentWorkEntry].self, forKey: .paused)
        pausedCounts = try container.decodeIfPresent([String: Int].self, forKey: .pausedCounts)
        waiting = try container.decodeIfPresent([AgentWorkEntry].self, forKey: .waiting)
        parents = try container.decodeIfPresent([AgentWorkEntry].self, forKey: .parents) ?? []
        workCursor = try container.decodeIfPresent(String.self, forKey: .workCursor)
        asksCursor = try container.decodeIfPresent(String.self, forKey: .asksCursor)
        if let head = try? RunnerHeadDetails(from: decoder), head.runnerHarness != nil || head.runnerHeadModel != nil {
            runnerHead = head
        }
    }

    private enum CodingKeys: String, CodingKey {
        case purpose, seat, workspace, reports, supervisorAgentId
        case persona
        case reportsTo = "reports_to"
        case chatStartStatus = "status"
        case project, work, closedAsks, timeline, workCounts, runningCounts, running, paused, pausedCounts, waiting, parents, workCursor, asksCursor
    }
}

/// A piece of work the agent handed out: a worker, a research request, a
/// consult or a spec campaign.
struct AgentWorkEntry: Decodable, Equatable, Sendable, Identifiable {
    /// `mason`, `sidekick`, `consult` or `spec_campaign`; prefrontal may add more.
    let kind: String
    let id: String
    /// A short title of at most 60 characters, for lists.
    let title: String
    /// The full brief, request or prompt the work was given, shown on the
    /// work's card. Absent when prefrontal never recorded it.
    var prompt: String? = nil
    let status: String
    /// `provider/model`, where the model id may itself contain slashes.
    let model: String?
    var variant: String? = nil
    let startedAtMs: Int64?
    let endedAtMs: Int64?
    var pausedAtMs: Int64? = nil
    var pausedReason: String? = nil
    var runState: WorkerRunState? = nil
    /// The spending limit the runner paused this work at, while it is paused there.
    var spendLimit: SpendLimit? = nil
    var pausedTotalMs: Int64? = nil
    /// Why it hasn't started yet. Only on the rows of `waiting`.
    var wait: Wait? = nil
    /// Why it failed: prefrontal's English sentence, and the same as causes, which the app says in its own language. Only on failed work,
    /// and an older computer sends no causes.
    var failure: String? = nil
    var causes: Trouble.Causes? = nil
    /// Prefrontal's recorded quality score for the delivery.
    let score: Double?
    /// The session the work ran in, when one was registered.
    let session: Session?
    var parent: Parent? = nil
    /// Retries remain executions of this row, not children in the work tree.
    var executions: [Execution]? = nil

    struct Wait: Decodable, Equatable, Sendable {
        let sinceMs: Int64?
        /// When a start is tried again by itself. A person's decision has no such time.
        let nextTryAtMs: Int64?
        let causes: Trouble.Causes?

        private enum CodingKeys: String, CodingKey {
            case sinceMs = "since_ms", nextTryAtMs = "next_try_at_ms", causes
        }

        init(from decoder: any Decoder) throws {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            sinceMs = try? values?.decodeIfPresent(Int64.self, forKey: .sinceMs)
            nextTryAtMs = try? values?.decodeIfPresent(Int64.self, forKey: .nextTryAtMs)
            causes = try? values?.decodeIfPresent(Trouble.Causes.self, forKey: .causes)
        }
    }

    /// A worker's spending-limit pause: the limit it reached, and the person's
    /// approval card while that is open. A member of the wrong type is left
    /// out rather than dropping the whole row.
    struct SpendLimit: Decodable, Equatable, Sendable {
        var cardId: String? = nil
        var scope: String? = nil
        /// The Fonso, project or sign-in that the limit is for.
        var id: String? = nil
        var period: String? = nil
        var limitNanos: Int64? = nil
        var spentNanos: Int64? = nil
        var resetsAtMs: Int64? = nil
        /// Why the work may not go on, when the limit itself isn't the reason.
        let reason: String?

        // `agent.details` reaches the app verbatim, and the limit keeps the
        // runner's snake_case names.
        private enum Keys: String, CodingKey {
            case cardId = "card_id", limit
        }
        private enum LimitKeys: String, CodingKey {
            case scope, id, period, reason, limitNanos = "limit_nanos", spentNanos = "spent_nanos", resetsAtMs = "resets_at_ms"
        }

        init(cardId: String? = nil, scope: String? = nil, id: String? = nil, period: String? = nil, limitNanos: Int64? = nil,
             spentNanos: Int64? = nil, resetsAtMs: Int64? = nil, reason: String? = nil) {
            self.reason = reason
            self.cardId = cardId
            self.scope = scope
            self.id = id
            self.period = period
            self.limitNanos = limitNanos
            self.spentNanos = spentNanos
            self.resetsAtMs = resetsAtMs
        }

        init(from decoder: Decoder) throws {
            let values = try? decoder.container(keyedBy: Keys.self)
            cardId = try? values?.decodeIfPresent(String.self, forKey: .cardId)
            let limit = try? values?.nestedContainer(keyedBy: LimitKeys.self, forKey: .limit)
            reason = try? limit?.decodeIfPresent(String.self, forKey: .reason)
            scope = try? limit?.decodeIfPresent(String.self, forKey: .scope)
            id = try? limit?.decodeIfPresent(String.self, forKey: .id)
            period = try? limit?.decodeIfPresent(String.self, forKey: .period)
            limitNanos = try? limit?.decodeIfPresent(Int64.self, forKey: .limitNanos)
            spentNanos = try? limit?.decodeIfPresent(Int64.self, forKey: .spentNanos)
            resetsAtMs = try? limit?.decodeIfPresent(Int64.self, forKey: .resetsAtMs)
        }

        var words: SpendLimitWords {
            SpendLimitWords(scope: scope, signIn: SpendLimitWords.signInName(id), period: period, limitNanos: limitNanos, spentNanos: spentNanos,
                            resetsAtMs: resetsAtMs, reason: reason, cardOpen: cardId != nil)
        }
    }

    struct Parent: Decodable, Equatable, Sendable {
        let id: String
        let kind: String
        let title: String

        var key: AgentWorkKey { AgentWorkKey(kind: kind, id: id) }
    }

    struct Execution: Decodable, Equatable, Sendable {
        /// What pausing, resuming and stopping name. An older computer doesn't send it.
        var executionId: String? = nil
        let runner: String
        let session: String?
        let rawSession: String
        let runIds: [String]
        let label: String?
        var state: String? = nil
        var pausedAtMs: Int64? = nil
        var pausedReason: String? = nil
    }

    var key: AgentWorkKey { AgentWorkKey(kind: kind, id: id) }

    struct Session: Decodable, Hashable, Sendable {
        let runner: String
        let session: String
        var harness: String? = nil

        var readHarness: String { harness ?? runner }

        func details(using reader: any ManagementClient) async throws -> WorkSessionDetails {
            try await reader.workSessionDetails(harness: readHarness, session: session)
        }
    }
}

/// An ask to the reader that has closed.
struct AgentClosedAsk: Decodable, Equatable, Sendable, Identifiable {
    let askId: String
    let question: String
    /// `answered`, `dismissed` or `expired`.
    let outcome: String
    /// The stored response text, present only for an answered ask that has
    /// one.
    let answer: String?
    let closedAtMs: Int64

    var id: String { askId }
}

struct AgentTimelinePage: Decodable, Equatable, Sendable {
    var events: [AgentTimelineEntry] = []
    var nextCursor: String?
}

/// Prefrontal's order is authoritative, even when timestamps tie. IDs are opaque;
/// they identify an entry across refreshes and page boundaries.
struct AgentTimelineEntry: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let atMs: Int64
    let content: Content

    enum Content: Equatable, Sendable {
        case status(Status)
        case lane(Lane)
        case item(Item)
        /// Retained for identity and pagination, but not rendered as a known row.
        case unknown(kind: String, change: String?)
    }

    struct Status: Decodable, Equatable, Sendable {
        let text: String
        let state: String?
    }

    struct Lane: Decodable, Equatable, Sendable {
        let laneId: String
        let laneTitle: String
        let change: String
        let itemCount: Int?
    }

    struct Item: Decodable, Equatable, Sendable {
        let laneId: String
        let laneTitle: String
        let itemId: String
        let itemText: String
        let change: String
        let from: String?
        let to: String?
        let wait: Wait?
    }

    struct Wait: Decodable, Equatable, Sendable {
        let on: String
        let ref: String
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        atMs = try c.decode(Int64.self, forKey: .atMs)
        let kind = try c.decode(String.self, forKey: .kind)
        let change = try? c.decode(String.self, forKey: .change)
        switch kind {
        case "status": content = .status(try Status(from: decoder))
        case "lane" where change == "added" || change == "retired":
            content = .lane(try Lane(from: decoder))
        case "item" where change == "added" || change == "removed" || change == "state":
            content = .item(try Item(from: decoder))
        default: content = .unknown(kind: kind, change: change)
        }
    }

    private enum Keys: String, CodingKey { case id, atMs, kind, change }
}

extension ManagementClient {
    /// Reads one page of an agent's history from the computer that runs it.
    /// A cursor continues that list from where its last page ended; without
    /// one, the list starts from its newest entry.
    func agentDetails(agentId: String, workCursor: String? = nil, asksCursor: String? = nil,
                      timelineCursor: String? = nil, kinds: Set<String>? = nil,
                      limit: Int = AgentDetailsModel.pageSize) async throws -> AgentDetailsPage {
        var params: [String: any Sendable] = ["agentId": agentId, "limit": limit]
        if let workCursor { params["workCursor"] = workCursor }
        if let asksCursor { params["asksCursor"] = asksCursor }
        if let timelineCursor { params["timelineCursor"] = timelineCursor }
        if let kinds { params["kinds"] = kinds.sorted() }
        let data = try await call(method: FedOperation.agentDetails.rawValue, params: params)
        return try JSONDecoder().decode(AgentDetailsPage.self, from: data)
    }
}

/// An agent's history, refreshed every `refreshInterval` while Details is
/// visible and the app is active. Opening a finished work item from chat can
/// request a single refresh without starting that poll.
///
/// Kept by the agent's `AgentPageSource`, so the history survives the page
/// being rebuilt as the dock moves away and back. A refresh keeps any older
/// pages the reader loaded: the newest page replaces the entries it carries
/// and goes on top, and everything older stays below it.
@MainActor
@Observable
final class AgentDetailsModel {
    nonisolated static let pageSize = 20
    nonisolated static let refreshInterval: Duration = .seconds(30)

    enum Phase: Equatable {
        /// Nothing read yet.
        case unread
        /// The computer answered at least once.
        case read
        /// The computer doesn't offer the read, or refuses it for this
        /// device or agent; the page shows none of these sections.
        case unavailable
    }

    let agentID: String
    private(set) var phase: Phase = .unread
    private(set) var work: [AgentWorkEntry] = []
    private(set) var runnerHead: RunnerHeadDetails?
    private(set) var receivedAt: [AgentWorkKey: Date] = [:]
    private(set) var parents: [AgentWorkEntry] = []
    private(set) var closedAsks: [AgentClosedAsk] = []
    private(set) var timeline: [AgentTimelineEntry] = []
    private(set) var timelineCursor: String?
    private(set) var workKinds: Set<String>?
    private(set) var workCounts: [String: Int] = [:]
    /// Prefrontal's count of each kind running now, or nil when this computer's
    /// prefrontal doesn't send one.
    private(set) var runningCounts: [String: Int]?
    /// Prefrontal's list of the work of the chosen kinds running now, from the
    /// newest first work page read, or nil when this computer's prefrontal doesn't
    /// send one. Older work pages never change it.
    private(set) var running: [AgentWorkEntry]?
    private(set) var paused: [AgentWorkEntry]?
    private(set) var pausedCounts: [String: Int]?
    private(set) var waiting: [AgentWorkEntry] = []
    private(set) var workCursor: String?
    private(set) var asksCursor: String?
    /// Whether the latest read failed. The page keeps what it last read and
    /// says so.
    private(set) var lastReadFailed = false
    private(set) var lastReadErrorCode: String?
    private(set) var loadingMoreWork = false
    private(set) var loadingMoreAsks = false
    private(set) var loadingMoreTimeline = false
    /// Between choosing another kind of work and its first page arriving. The
    /// list then holds only the entries already read of the chosen kinds, so
    /// an empty list means "still reading", not "no work of this kind".
    private(set) var switchingWorkKinds = false

    /// Reaches the computer that the agent is on.
    @ObservationIgnored private(set) var client: any ManagementClient
    /// How often `client` was replaced by that of another computer.
    @ObservationIgnored private(set) var clientChanges = 0
    var computerID: String? { client.computerID }
    /// Invalidates in-flight replies after changing computer or work filter.
    @ObservationIgnored private var generation = 0
    /// Whether the reader has loaded pages past the first, per list. A
    /// refresh then keeps that list's cursor, which still points past the
    /// oldest entry shown.
    @ObservationIgnored private var olderWorkLoaded = false
    @ObservationIgnored private var olderAsksLoaded = false
    @ObservationIgnored private var olderTimelineLoaded = false
    @ObservationIgnored private var inView = false
    @ObservationIgnored private var sceneActive = true
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshWaiters: [Int: [CheckedContinuation<Bool, Never>]] = [:]
    /// Waits between refreshes. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var clock: @MainActor () -> Date = { Date() }

    init(agentID: String, client: any ManagementClient) {
        self.agentID = agentID
        self.client = client
    }

    /// Whether the details page shows on screen. Reads run only while it
    /// does and the app is active.
    func setInView(_ inView: Bool) {
        guard self.inView != inView else { return }
        self.inView = inView
        updateLoop()
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        updateLoop()
    }

    /// Reads from `client` from now on: the agent moved to another computer,
    /// whose history is a different one. What the old computer served is
    /// dropped, so the page never mixes the two.
    func setClient(_ client: any ManagementClient) {
        guard (client as AnyObject) !== (self.client as AnyObject) else { return }
        self.client = client
        clientChanges += 1
        generation += 1
        phase = .unread
        work = []
        runnerHead = nil
        receivedAt = [:]
        parents = []
        closedAsks = []
        timeline = []
        timelineCursor = nil
        workCounts = [:]
        runningCounts = nil
        running = nil
        paused = nil
        pausedCounts = nil
        waiting = []
        workCursor = nil
        asksCursor = nil
        olderWorkLoaded = false
        olderAsksLoaded = false
        olderTimelineLoaded = false
        lastReadFailed = false
        lastReadErrorCode = nil
        loadingMoreWork = false
        loadingMoreAsks = false
        loadingMoreTimeline = false
        switchingWorkKinds = workKinds != nil
        loop?.cancel()
        loop = nil
        updateLoop()
    }

    /// Work cursors bind the kind set. Even returning to All needs a fresh
    /// first page, and replies already in flight must not refill the old list.
    /// Nil means All; unsupported or empty sets are refused by prefrontal.
    func setWorkKinds(_ kinds: Set<String>?) async {
        guard kinds != workKinds else { return }
        generation += 1
        workKinds = kinds
        // The entries already held of the chosen kinds show at once, until the
        // chosen kinds' own first page replaces them.
        work = work.filter { kinds?.contains($0.kind) ?? true }
        parents = []
        running = running?.filter { kinds?.contains($0.kind) ?? true }
        paused = paused?.filter { kinds?.contains($0.kind) ?? true }
        waiting = waiting.filter { kinds?.contains($0.kind) ?? true }
        switchingWorkKinds = true
        workCursor = nil
        olderWorkLoaded = false
        loadingMoreWork = false
        loadingMoreAsks = false
        loadingMoreTimeline = false
        await refresh()
    }

    private func updateLoop() {
        if inView && sceneActive {
            guard loop == nil else { return }
            loop = Task { [weak self] in
                var firstRead = true
                while !Task.isCancelled {
                    guard let self else { return }
                    await ManagementReadPriority.withBackground(if: !firstRead) { await self.refresh() }
                    firstRead = false
                    await self.sleep(Self.refreshInterval)
                }
            }
        } else {
            loop?.cancel()
            loop = nil
        }
    }

    /// Reads the newest page of every list. Checks first that the computer
    /// offers the read, so a computer without it costs no failed call.
    func refresh() async {
        _ = await refreshResult()
    }

    /// Reads again after a change. A read that was already under way may have been answered before the change, so it doesn't count.
    func refreshAfterChange() async {
        if refreshWaiters[generation] != nil { _ = await refreshResult() }
        await refresh()
    }

    /// The work card can join the details page's read without starting another one.
    func refreshResult() async -> Bool {
        let generation = generation
        if refreshWaiters[generation] != nil {
            return await withCheckedContinuation { refreshWaiters[generation, default: []].append($0) }
        }
        refreshWaiters[generation] = []
        let succeeded = await readNewest(generation: generation)
        let waiters = refreshWaiters.removeValue(forKey: generation) ?? []
        for waiter in waiters { waiter.resume(returning: succeeded) }
        return succeeded
    }

    private func readNewest(generation: Int) async -> Bool {
        let client = client
        guard await client.isOperationAvailable(FedOperation.agentDetails.rawValue) else {
            if generation == self.generation { phase = .unavailable }
            return false
        }
        guard generation == self.generation else { return false }
        do {
            let page = try await client.agentDetails(agentId: agentID, kinds: workKinds)
            guard generation == self.generation else { return false }
            olderWorkLoaded = olderWorkLoaded && Self.reaches(work, from: page.work, hasMore: page.workCursor != nil)
            olderAsksLoaded = olderAsksLoaded
                && Self.reaches(closedAsks, from: page.closedAsks, hasMore: page.asksCursor != nil)
            olderTimelineLoaded = olderTimelineLoaded
                && Self.reaches(timeline, from: page.timeline.events, hasMore: page.timeline.nextCursor != nil)
            // After a change of kinds no older page is loaded, so the first
            // page replaces the entries held over as a preview.
            work = Self.merged(newest: page.work, into: work, keepOlder: olderWorkLoaded)
            recordReceipts(page.work)
            if runnerHead != page.runnerHead { runnerHead = page.runnerHead }
            switchingWorkKinds = false
            closedAsks = Self.merged(newest: page.closedAsks, into: closedAsks, keepOlder: olderAsksLoaded)
            timeline = Self.merged(newest: page.timeline.events, into: timeline, keepOlder: olderTimelineLoaded)
            updateWorkCounts(page)
            if !olderWorkLoaded { workCursor = page.workCursor }
            if !olderAsksLoaded { asksCursor = page.asksCursor }
            if !olderTimelineLoaded { timelineCursor = page.timeline.nextCursor }
            phase = .read
            lastReadFailed = false
            lastReadErrorCode = nil
            return true
        } catch {
            guard generation == self.generation else { return false }
            switchingWorkKinds = false
            lastReadErrorCode = (error as? ManagementCallError)?.code
            if Self.isUnavailable(error) {
                phase = .unavailable
            } else {
                lastReadFailed = true
            }
            return false
        }
    }

    /// Reads the next older page of delegated work. The reply's other lists
    /// start from their newest entries, which a refresh already covers, so
    /// only its work and any fresh all-time counts are used.
    func loadMoreWork() async { await loadMoreWork(startedOver: false) }

    private func loadMoreWork(startedOver: Bool) async {
        guard let cursor = workCursor, !loadingMoreWork else { return }
        let generation = generation
        loadingMoreWork = true
        defer { if generation == self.generation { loadingMoreWork = false } }
        do {
            let page = try await client.agentDetails(agentId: agentID, workCursor: cursor, kinds: workKinds)
            guard generation == self.generation, workCursor == cursor else { return }
            recordReceipts(page.work.filter { row in !work.contains { $0.key == row.key } })
            work = Self.appended(page.work, to: work)
            workCursor = page.workCursor
            olderWorkLoaded = true
            updateWorkCounts(page)
        } catch {
            guard generation == self.generation else { return }
            if !startedOver, Self.refusesCursor(error), workCursor == cursor {
                // Reading the first page again gives the list a new cursor.
                olderWorkLoaded = false
                workCursor = nil
                await refresh()
                guard generation == self.generation else { return }
                loadingMoreWork = false
                return await loadMoreWork(startedOver: true)
            }
            lastReadFailed = true
            lastReadErrorCode = (error as? ManagementCallError)?.code
        }
    }

    /// Reads the next older page of closed asks; see `loadMoreWork`.
    func loadMoreAsks() async { await loadMoreAsks(startedOver: false) }

    private func loadMoreAsks(startedOver: Bool) async {
        guard let cursor = asksCursor, !loadingMoreAsks else { return }
        let generation = generation
        loadingMoreAsks = true
        defer { if generation == self.generation { loadingMoreAsks = false } }
        do {
            let page = try await client.agentDetails(agentId: agentID, asksCursor: cursor, kinds: workKinds)
            guard generation == self.generation, asksCursor == cursor else { return }
            closedAsks = Self.appended(page.closedAsks, to: closedAsks)
            asksCursor = page.asksCursor
            olderAsksLoaded = true
            updateWorkCounts(page)
        } catch {
            guard generation == self.generation else { return }
            if !startedOver, Self.refusesCursor(error), asksCursor == cursor {
                // Reading the first page again gives the list a new cursor.
                olderAsksLoaded = false
                asksCursor = nil
                await refresh()
                guard generation == self.generation else { return }
                loadingMoreAsks = false
                return await loadMoreAsks(startedOver: true)
            }
            lastReadFailed = true
            lastReadErrorCode = (error as? ManagementCallError)?.code
        }
    }

    /// Reads older board history without disturbing the work or asks cursors.
    func loadMoreTimeline() async { await loadMoreTimeline(startedOver: false) }

    private func loadMoreTimeline(startedOver: Bool) async {
        guard let cursor = timelineCursor, !loadingMoreTimeline else { return }
        let generation = generation
        loadingMoreTimeline = true
        defer { if generation == self.generation { loadingMoreTimeline = false } }
        do {
            let page = try await client.agentDetails(agentId: agentID, timelineCursor: cursor, kinds: workKinds)
            guard generation == self.generation, timelineCursor == cursor else { return }
            timeline = Self.appended(page.timeline.events, to: timeline)
            timelineCursor = page.timeline.nextCursor
            olderTimelineLoaded = true
            updateWorkCounts(page)
        } catch {
            guard generation == self.generation else { return }
            if !startedOver, Self.refusesCursor(error), timelineCursor == cursor {
                // Reading the first page again gives the list a new cursor.
                olderTimelineLoaded = false
                timelineCursor = nil
                await refresh()
                guard generation == self.generation else { return }
                loadingMoreTimeline = false
                return await loadMoreTimeline(startedOver: true)
            }
            lastReadFailed = true
            lastReadErrorCode = (error as? ManagementCallError)?.code
        }
    }

    private func updateWorkCounts(_ page: AgentDetailsPage) {
        recordReceipts(page.parents + (page.running ?? []) + (page.paused ?? []) + (page.waiting ?? []))
        parents = AgentWorkTree.merging(page.parents, into: parents)
        // Only first work pages carry counts; absence is not an empty census.
        workCounts = page.workCounts ?? workCounts
        runningCounts = page.runningCounts ?? runningCounts
        pausedCounts = page.pausedCounts ?? pausedCounts
        // Every first work page carries the full running list, so the newest
        // replaces the one held; a later work page omits it.
        running = page.running ?? running
        paused = page.paused ?? paused
        // A first work page says nothing about waiting work when there's none.
        if page.running != nil { waiting = page.waiting ?? [] }
    }

    private func recordReceipts(_ rows: [AgentWorkEntry]) {
        let receipt = clock()
        for row in rows { receivedAt[row.key] = receipt }
    }

    func entry(id: String, kind: String? = nil) -> AgentWorkEntry? {
        ((paused ?? []) + waiting + work + (running ?? []) + parents).first { $0.id == id && (kind == nil || $0.kind == kind) }
    }

    /// Puts a newest page on top. With older pages loaded, the entries held
    /// that the newest page doesn't carry stay below it, in their order: they
    /// are older than everything on that page, since a page carries the
    /// newest entries. Without older pages, the newest page is the whole
    /// list.
    nonisolated static func merged<Entry: Identifiable>(
        newest: [Entry], into held: [Entry], keepOlder: Bool
    ) -> [Entry] where Entry.ID: Hashable {
        guard keepOlder else { return newest }
        let onPage = Set(newest.map(\.id))
        return newest + held.filter { !onPage.contains($0.id) }
    }

    /// Whether the newest page reaches the entries held: it carries one of
    /// them, or nothing lies below it. Otherwise more than a page has happened
    /// since the last read. Nobody could say what is missing between the two,
    /// so the older entries go and the list starts from the newest page.
    nonisolated static func reaches<Entry: Identifiable>(
        _ held: [Entry], from newest: [Entry], hasMore: Bool
    ) -> Bool where Entry.ID: Hashable {
        guard hasMore, !held.isEmpty else { return true }
        let present = Set(held.map(\.id))
        return newest.contains { present.contains($0.id) }
    }

    /// A computer refuses cursors it gave out before an update, and those that
    /// another computer gave out before the agent moved here.
    nonisolated static func refusesCursor(_ error: any Error) -> Bool {
        (error as? ManagementCallError)?.code == "invalid_request"
    }

    /// Adds an older page below the entries held, skipping any already held.
    nonisolated static func appended<Entry: Identifiable>(
        _ older: [Entry], to held: [Entry]
    ) -> [Entry] where Entry.ID: Hashable {
        let present = Set(held.map(\.id))
        return held + older.filter { !present.contains($0.id) }
    }

    /// Refusals that mean this device or this computer will never get these
    /// lists for the agent: a device that isn't a paired phone, or a computer
    /// that doesn't know the agent. The page then leaves the sections out
    /// rather than showing a failure it can't fix.
    nonisolated static func isUnavailable(_ error: any Error) -> Bool {
        guard let code = (error as? ManagementCallError)?.code else { return false }
        return ["operator_carrier_required", "agent_not_found"].contains(code)
    }
}
