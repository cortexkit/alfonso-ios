import Foundation
import Observation
import SubcChatAskSupport

/// Keeps what waits on the reader current: the pending asks and the approval
/// (consent) cards, read together on one cadence while the app is in the
/// foreground. The home screen's agent pages, dock badges and Needs you page,
/// the ask and approval screens, and the clearing of settled notifications
/// from the lock screen all read this one model, so an answer given anywhere
/// shows everywhere.
///
/// Answering goes through the shared `AskListViewModel`, which owns the
/// persist, re-read and conflict handling and asks this model to read again
/// whenever an answer lands.
@MainActor
@Observable
final class ProjectsViewModel {
    /// The pending asks the last successful read returned.
    private(set) var pendingAsks: [AskRequest] = []
    /// Ask rows the last successful read could not decode.
    ///
    /// Surfaced rather than counted, because the reader's question is which ask is
    /// missing, not how many: an unreadable row may be the one an agent is stopped
    /// on, and its identity is the only way to reach it by another route.
    private(set) var unreadableAsks: [UnreadableAskRow] = []
    /// Whether asks have been read successfully at least once this launch.
    ///
    /// The first successful read is a launch, not a change, so it is never
    /// diffed: announcing every existing ask as newly arrived would be noise the
    /// size of the fleet.
    private(set) var asksEverLoaded = false
    /// Only snapshots received in the same active stretch can announce a diff.
    private var askBaselineActivation: UInt64?
    private var askBaselinePage: MergedAskListPage?
    @ObservationIgnored private(set) var askPagesAppliedForTesting = 0

    /// The shared answer engine every ask screen uses. Reusing the Asks view
    /// model keeps the answer and conflict handling in exactly one place.
    let askEngine: AskListViewModel

    /// The shared consent-card engine. Its lists are read beside the asks, so
    /// cards and asks share one cadence and one poll task.
    let elicitations: ElicitationStore

    /// The event pipeline this model's poll diff feeds. Optional: standalone
    /// use (tests, fixture hosts) leaves it unset.
    private let liveHub: LiveUpdateHub?
    /// Only the app that owns the lock-screen alerts may reconcile them.
    @ObservationIgnored private let clearsAlerts = AppStores.current.reachesOutside

    let client: any ManagementClient
    /// The agents of all computers, the same store as Home's. Read here only to name agents on the Permissions page.
    private let fleet: AgentFleetStore
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let reads = ModelOwnedRefresh()
    @ObservationIgnored var captureReconciliationForTesting: ((PendingAsks, PendingAsks) -> Void)?

    /// `computerClients` holds every paired computer's client; the agent
    /// directory and the asks are read from all of them. When it is empty,
    /// `client` is the only computer read.
    init(client: any ManagementClient, computerClients: [any ManagementClient] = [], fleet: AgentFleetStore? = nil, liveHub: LiveUpdateHub? = nil,
         askDrafts: AskDraftStore = AskDraftStore()) {
        self.client = client
        self.liveHub = liveHub
        let computers = computerClients.isEmpty ? [client] : computerClients
        let fleet = fleet ?? AgentFleetStore(clients: computers)
        self.fleet = fleet
        self.askEngine = AskListViewModel(clients: computers, joined: fleet.joined, askDrafts: askDrafts)
        self.elicitations = ElicitationStore(clients: computers, joined: fleet.joined)
        self.askEngine.fonsoOfChat = { [fleet] session in fleet.snapshot?.rows.first { $0.residence?.session == session }?.agentId }
        self.askEngine.refreshPlaces = { [fleet] in await fleet.refreshLocation() }
        // An answer recorded anywhere is read back at once, so badges and
        // lists drop it without waiting for the next poll.
        self.askEngine.onAnswerRecorded = { [weak self] in
            await self?.refresh()
        }
        self.elicitations.onSettled = { [weak self] in
            await self?.refresh()
        }
        self.askEngine.onListChange = { [weak self] page in self?.acceptAsks(page) }
        self.askEngine.onUnchangedListRead = { [weak self] in
            guard let self, self.asksEverLoaded else { return }
            // Even an unchanged first read after foregrounding is a baseline:
            // the next changed page belongs to this activation, not the last.
            self.askBaselineActivation = self.liveHub?.activeActivation
        }
        // A settled ask leaves `pendingAsks` at once, and with it the home
        // screen's pages and the bell's list, which follow this list.
        self.askEngine.onAskSettled = { [weak self] requestID in
            self?.pendingAsks.removeAll { $0.requestID == requestID }
        }
        // The pipeline applies into the same engine every ask screen uses.
        liveHub?.attach(store: askEngine)
    }

    // MARK: Polling

    deinit { pollTask?.cancel() }

    /// Starts a loop for owners with an explicit stop. Screen owners instead
    /// await `makePollingLoop` in their own cancellable task.
    ///
    /// The cadence slows while the app is open and untouched. Backgrounding
    /// already stops this loop, but an app left OPEN on a desk kept paying the
    /// full rate for a screen nobody was reading, which the reader's battery
    /// and cellular allowance both fund.
    ///
    /// `idleSeconds` is injected rather than read from a monitor so the rule can
    /// be driven from a test without a window or a clock.
    @discardableResult
    func startPolling(
        idleSeconds: @escaping @MainActor () -> TimeInterval = { 0 },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) -> Task<Void, Never> {
        pollTask?.cancel()
        let run = makePollingLoop(idleSeconds: idleSeconds, sleep: sleep)
        let task = Task { await run() }
        pollTask = task
        return task
    }

    /// Runs in the caller's task without retaining the model between polls.
    func makePollingLoop(
        initialReadID: UUID? = nil,
        idleSeconds: @escaping @MainActor () -> TimeInterval = { 0 },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) -> @MainActor () async -> Void {
        let cancelledAtStart = Task.isCancelled
        return { [weak self] in
            guard !cancelledAtStart else { return }
            var firstRead = true
            while !Task.isCancelled {
                guard self != nil else { return }
                await ManagementReadPriority.withBackground {
                    await self?.pollRefresh(initialReadID: firstRead ? initialReadID : nil)
                }
                firstRead = false
                guard !Task.isCancelled else { return }
                await Self.waitForNextPoll(idleSeconds: idleSeconds, sleep: sleep)
            }
        }
    }

    /// Sleeps to the next deadline, rather than waking to check it every second.
    /// An activity-aware sleeper can return early when the reader comes back.
    /// Crossing into idle during an active wait extends that deadline once.
    static func waitForNextPoll(
        idleSeconds: @MainActor () -> TimeInterval,
        sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async {
        var waited = Duration.zero
        while !Task.isCancelled {
            let due = PollCadence.interval(idleSeconds: idleSeconds())
            if waited >= due { return }
            let remaining = due - waited
            await sleep(remaining)
            waited += remaining
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Whether the poll loop is running, so the owner replacing this model can be
    /// checked to have stopped it.
    var isPolling: Bool { pollTask != nil }

    /// Answers and settled cards need a read issued after them, even when an
    /// older poll is still awaiting its reply.
    func refresh() async {
        await reads.fresh { [weak self] in await self?.read(fresh: true) }
    }

    private func pollRefresh(initialReadID: UUID?) async {
        await reads.join(initialReadID: initialReadID) { [weak self] in await self?.read() }
    }

    /// Reads the asks and both providers' consent cards together, hands what
    /// changed to the event pipeline, and clears lock-screen notifications for
    /// whatever is no longer pending.
    private func read(fresh: Bool = false) async {
        async let consentsCall = elicitations.refresh(fresh: fresh)
        // Every paired computer's asks, merged by the ask engine, which also
        // learns which computer listed each ask so its answer goes there.
        let asks = try? await askEngine.readPendingAsks(fresh: fresh).get()
        let consentsAreCurrent = await consentsCall
        let asksAreCurrent = asks != nil && askEngine.allListsAnswered
        guard !Task.isCancelled else { return }
        // A failed read passes `.unavailable` rather than the stale list:
        // acting on the last poll's answer would clear lock-screen questions
        // that may still be waiting. Cards are compared by the id their
        // computer gave them, which is what a notification carries, rather
        // than by the phone's key, which differs on every computer but the
        // first.
        await reconcileNotifications(
            pending: asksAreCurrent
                ? .known(Set(pendingAsks.filter(\.isPending).map(\.requestID))) : .unavailable,
            pendingElicitations: consentsAreCurrent
                ? .known(Set(elicitations.pending.map(\.elicitationID))) : .unavailable)
    }

    private func reconcileNotifications(pending: PendingAsks, pendingElicitations: PendingAsks) async {
        if let captureReconciliationForTesting {
            captureReconciliationForTesting(pending, pendingElicitations)
        } else if clearsAlerts {
            await NotificationReconcileRunner.run(
                pending: pending, pendingElicitations: pendingElicitations,
                asksRead: askEngine.listTimes, cardsRead: elicitations.listTimes)
        }
    }

    private func acceptAsks(_ page: MergedAskListPage) {
        askPagesAppliedForTesting += 1
        let previous = pendingAsks
        let baseline = askBaselinePage
        let activation = liveHub?.activeActivation
        let hadBaseline = asksEverLoaded && activation != nil && askBaselineActivation == activation
        pendingAsks = askEngine.asks
        unreadableAsks = page.unreadable
        asksEverLoaded = true
        askBaselineActivation = activation
        askBaselinePage = page
        if hadBaseline, let baseline {
            deliverAskDiff(from: previous, to: pendingAsks, baseline: baseline, page: page)
        }
    }

    // MARK: Agent names

    /// Display names for agent ids, from the agent directory.
    ///
    /// The directory already held is used when it names every id; otherwise it
    /// is read again, falling back to what is held when that read fails. Ids
    /// the fleet has no name for are left out, so the caller decides how to
    /// show an unnamed agent.
    func agentDisplayNames(for agentIDs: Set<String>) async -> [String: String] {
        var rows = fleet.snapshot?.rows ?? []
        let held = Set(rows.map(\.agentId))
        if !held.isSuperset(of: agentIDs), let fresh = try? await fleet.fetch() {
            rows = fresh.rows
        }
        var names: [String: String] = [:]
        for row in rows where agentIDs.contains(row.agentId) {
            let name = row.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty { names[row.agentId] = name }
        }
        return names
    }

    // MARK: Poll diff

    /// Hands this poll's changes to the event pipeline, dropping the ones this
    /// device caused itself.
    ///
    /// The filtering is a SOURCE decision, not a downstream branch: a settle
    /// this device recorded, and a follow-up this device authored, are not
    /// news, and delivering them would announce the reader's own actions back
    /// at them. Everything else enters the pipeline exactly as a push would.
    private func deliverAskDiff(
        from previous: [AskRequest], to current: [AskRequest],
        baseline: MergedAskListPage, page: MergedAskListPage
    ) {
        guard let liveHub else { return }
        // A computer's first page extends the baseline, even when other
        // computers have already been read. Its existing asks are not arrivals.
        let covered = baseline.coveredComputers.intersection(page.coveredComputers)
        let events = AskPollDiff.events(before: previous, after: current, includesThreadEntry: { id, entry in
            !askEngine.isLocalClarification(entry, requestID: id)
        })
        for event in events {
            switch event {
            case let .askResolved(requestID, _):
                guard let computer = baseline.computerByAsk[requestID], covered.contains(computer) else { continue }
                if !askEngine.isLocallyCompleted(requestID) { liveHub.deliver(event) }
            case .askThreadAppended:
                liveHub.deliver(event)
            case let .askAppeared(requestID, _):
                guard let computer = page.computerByAsk[requestID], covered.contains(computer) else { continue }
                liveHub.deliver(event)
            }
        }
    }
}
