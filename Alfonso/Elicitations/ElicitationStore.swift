import Foundation
import Observation
import SignedKit

/// What this device knows about its own part in a consent request's end.
enum ElicitationLocalState: Equatable, Sendable {
    /// This device has not answered it.
    case none
    /// An answer has left this device and its reply has not come back yet.
    case settling
    /// This device's choice is the recorded one.
    case answeredHere
    /// This device answered and learned the record had already settled some
    /// other way; the recorded outcome is what the card shows.
    case alreadySettled
    /// This device answered and the provider no longer had the record.
    case gone
}

/// A failure to show on one card, scoped to the card it belongs to so it never
/// paints onto another consent request.
struct ElicitationFailure: Equatable {
    static let notAnsweredLine = String(localized: .Elicitations.lineNotAnswered)

    /// The card's key (`ElicitationRecord.id`).
    let cardKey: String
    let text: String
}

/// Keeps the fleet's consent lists and records, and answers cards with their own pages.
/// Ordinary approvals are answered by the shared rules through ApprovalDesk.
/// The Projects tab's poll and the home screen's poll call `refresh()`; this
/// store does not start its own polling loop.
@MainActor
@Observable
final class ElicitationStore {
    /// The first paired computer's cards first, then each other computer's in
    /// the saved order. Within a computer, cards retain the order served by
    /// Cingulate, the approval-card service.
    private(set) var pending: [ElicitationRecord] = []
    /// Rows the last successful read could not decode.
    private(set) var unreadable: [UnreadableElicitationRow] = []
    /// Whether the list has been read successfully at least once. Until then an
    /// empty list means "not known yet", not "nothing pending".
    private(set) var everLoaded = false
    /// The freshest copy of every record seen this session, pending or settled,
    /// so a card opened after its record settled shows how it ended. Keyed by
    /// `ElicitationRecord.id`, as are every set and map below.
    private(set) var records: [String: ElicitationRecord] = [:]
    /// The record whose answer is on the wire, if any. One at a time, as asks.
    private(set) var submittingID: String?
    private(set) var signingGrantID: String?
    /// Continuations waiting for the answer in flight (`submittingID`) to finish, resumed by `releaseAnswerSlot`.
    @ObservationIgnored private var answerSlotWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var failure: ElicitationFailure?
    /// Records that left the pending list without this device answering them.
    private(set) var settledElsewhereIDs = Set<String>()
    /// Cards another card said it took the place of (`ElicitationRecord.replaces`).
    /// Their computer withdrew them before it opened the newer card, so a copy
    /// that still says pending is old, however late it arrives.
    @ObservationIgnored private var replacedIDs = Set<String>()
    @ObservationIgnored private var dispatchChecks: [String: ElicitationDispatchCheck] = [:]
    @ObservationIgnored private var answeringGrantIDs = Set<String>()
    @ObservationIgnored private var recoveryReplayFences: [String: (record: ElicitationRecord, fence: RecoveryPasskeyReplayFence)] = [:]
    private var vaultAccessAttempts: [String: VaultAccessAttempt] = [:]
    @ObservationIgnored private var vaultAccessReviews: [String: ElicitationDispatchCheck] = [:]
    #if DEBUG
    @ObservationIgnored var onVaultAccessApprovalForTesting: (() -> Void)?
    #endif

    /// Answers whose reply is still on its way back. The provider records the
    /// settle and announces it — by push and by the next list read — while the
    /// reply travels, so without this mark the list read would see the card
    /// leave the pending list and report it as answered on another device.
    /// Membership starts before the wire call and ends with it.
    private var settlingIDs = Set<String>()
    /// How each answer from this device ended.
    private var localOutcomes: [String: ElicitationLocalState] = [:]
    /// The page each list returned on its last successful read. A later read
    /// that fails leaves it in place, so that list's cards stay listed.
    private var computerPages: [Int: ElicitationListPage] = [:]
    /// By computer, the revision of the last complete list of pending Cingulate
    /// cards read from it. The next read sends it back, and a list that hasn't
    /// changed since then answers without its cards.
    private var consentRevisions: [Int: String] = [:]
    /// Numbers every read of cards, list or detail, as it starts, so a read
    /// that answers late is known to be older than one that started after it.
    @ObservationIgnored private var readSequence: UInt64 = 0
    /// A notification can start the very first detail read before we have a
    /// row to mark withdrawn. A complete list also covers those absent ids.
    @ObservationIgnored private var latestCompleteList: [Int: UInt64] = [:]
    /// By card key, the start of the latest read applied to the card: a row,
    /// pending or settled; a complete list that left the card out; a detail
    /// read that found no card; or a detail read that couldn't be read. A
    /// read that started earlier and answers later is older news, and never
    /// replaces it within the same round (`acceptObservation`).
    @ObservationIgnored private var latestObservation: [String: CardObservation] = [:]
    /// A round-change refusal names the new round even if its detail can't
    /// yet be read. An older copy is no longer an answerable request.
    @ObservationIgnored private var requiredRound: [String: UInt64] = [:]
    /// By card key, cards whose answer buttons stay off until a read that
    /// started after `since` returns the card readable.
    private var awaitingFresh: [String: FreshWait] = [:]
    @ObservationIgnored private var answerReadFloor: [String: UInt64] = [:]
    @ObservationIgnored private let listReads: ComputerReadBatch<ComputerCards>
    var listTimes: AnsweredListTimes? { listReads.answeredTimes(computerIDs: clients.map(\.computerID)) }
    /// The computers whose latest granted approval read failed.
    var unavailableComputers: Set<Int> { listReads.unreachable }
    var computerStates: [Int: ComputerReadState] { listReads.states }
    private var consecutivePollFailures: [Int: Int] = [:]

    /// The computers, as indexes into `clients`, whose approval-card list has
    /// failed three reads in a row, each mapped to whether that list was read
    /// before, so the cards on show from it are the last ones received rather
    /// than none. Three, so a brief network interruption stays quiet.
    var staleComputers: [Int: Bool] {
        Dictionary(uniqueKeysWithValues: consecutivePollFailures.compactMap { computer, failures in
            failures >= 3 ? (computer, computerPages[computer] != nil) : nil
        })
    }

    /// Every paired computer's client, in the saved order. A card's
    /// `computer` is an index into it.
    private let clients: [any ManagementClient]
    @ObservationIgnored var pairedDisplayNames: (() -> ComputerDisplayNames?)?

    /// Keep the card's original source ordering. Resolve its computer through
    /// the static key of that source, not the current pairing's list index.
    func displayComputerNames(fixtureNames: [String]) -> [String] {
        guard clients.contains(where: { $0.computerID != nil }), let names = pairedDisplayNames?() else { return fixtureNames }
        return clients.enumerated().map { index, client in
            if let key = client.computerID { return names.label(for: key) ?? "" }
            return fixtureNames.indices.contains(index) ? fixtureNames[index] : ""
        }
    }

    func displayComputerName(at index: Int, fixtureName: String?) -> String? {
        guard clients.indices.contains(index), let key = clients[index].computerID, let names = pairedDisplayNames?()
        else { return fixtureName }
        return names.label(for: key)
    }

    var budgetNames: BudgetNames?
    @ObservationIgnored var budgetVault: (() -> SecretsHomeModel?)?

    let recoveryPasskeyAttempts = RecoveryPasskeyPhoneAttempts()
    /// For each card id a tapped notification named, the index into `clients`
    /// of the computer that sent the notification (`notePushOrigin`).
    private let now: @Sendable () -> Date
    private let dispatchNow: @Sendable () -> ContinuousClock.Instant
    /// Each computer's own time, by index into `clients`, set from the replies
    /// and watch notices that carry its cards. Every deadline on a card is
    /// compared with the time of the computer that holds it (`nowMillis(for:)`).
    private let servedClocks: [ServedClock]
    /// Each computer's card watch, by index into `clients`, while
    /// `runWatches()` runs. The regular poll skips a computer whose watch is
    /// open, because each notice from the watch starts a read of its cards.
    private let watches = ComputerWatchLoops()
    /// Paces the reads that card notices start (`NoticeReadPacer`), so the
    /// watch never reads a computer's cards more often than the regular poll.
    private let noticeReads: NoticeReadPacer

    /// Invoked after an answer settles, so an owning surface can re-derive its
    /// counts and badges now rather than on its next poll.
    var onSettled: (@MainActor () async -> Void)?

    /// Makes the vault session a `secret_use` card signs and sends through,
    /// over the client of the computer that served the card. The app's uses
    /// this phone's keychain and Secure Enclave; a test hands in its own.
    @ObservationIgnored private let makeSecretSession: @MainActor (any ManagementClient) -> SecretVaultSession
    /// One vault session per computer, made on a card's first Allow, so the
    /// phone registers its keys once per computer rather than once per card.
    @ObservationIgnored private var secretSessions: [Int: SecretVaultSession] = [:]
    /// Each `secret_use` card's state on this phone, by card key, kept for
    /// the store's life so an approval the vault holds isn't lost when the
    /// card is closed and opened again.
    @ObservationIgnored private var secretUseModels: [String: SecretUseCardModel] = [:]
    /// Each flow install card that asks for secrets, by card key, kept for
    /// the store's life for the same reason.
    @ObservationIgnored private var flowSecretsModels: [String: FlowSecretsCardModel] = [:]
    /// Each settings-change card's state on this phone, by card key. Dropped
    /// when the card reopens in a later round, so a new approval needs a new
    /// signature.
    @ObservationIgnored private var configPlanModels: [String: ConfigPlanCardModel] = [:]
    /// This phone's consent key registration on each computer, which a
    /// settings-change approval signs with.
    let configConsent: ConfigConsentKeyRegistry
    /// Each paired computer's machine id, by its key (`ComputerMachineIDs`),
    /// read afresh whenever a flow install card's vault grants are read.
    @ObservationIgnored private let machineIDs: @MainActor () -> [String: String]
    /// Whether the journal of lost approvals has been read since this store
    /// was made (`resolveJournaledSecretApprovals`).
    @ObservationIgnored private var resolvedJournal = false
    /// The app's vault session: this phone's keychain and Secure Enclave, its
    /// own pairing fingerprint, and the journal of approvals whose answer was
    /// lost.
    static func deviceSecretSession(_ client: any ManagementClient) -> SecretVaultSession {
        SecretVaultSession(
            client: client, keyStore: .device,
            deviceFingerprint: { await SecretVaultSession.thisPhoneFingerprint() },
            journal: .device)
    }

    convenience init(client: any ManagementClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(clients: [client], now: now)
    }

    /// `clients` holds every paired computer's client, and at least one.
    /// `noticeReadGap` is the shortest time between two reads that card
    /// notices start on one computer. It defaults to the regular poll's
    /// interval (`NoticeReadPacer`).
    init(clients: [any ManagementClient],
         now: @escaping @Sendable () -> Date = { Date() },
         dispatchNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         noticeReadGap: Duration = PollCadence.active,
         makeSecretSession: @escaping @MainActor (any ManagementClient) -> SecretVaultSession
             = ElicitationStore.deviceSecretSession,
         configConsent: ConfigConsentKeyRegistry = .shared,
         machineIDs: @escaping @MainActor () -> [String: String] = { ComputerMachineIDs.load() }) {
        precondition(!clients.isEmpty, "the card store needs a computer to read")
        self.configConsent = configConsent
        self.machineIDs = machineIDs
        noticeReads = NoticeReadPacer(gap: noticeReadGap)
        self.clients = clients
        self.now = now
        self.dispatchNow = dispatchNow
        servedClocks = clients.map { _ in ServedClock(steadyNow: dispatchNow) }
        self.makeSecretSession = makeSecretSession
        listReads = ComputerReadBatch(count: clients.count, now: now, sleep: readSleep)
    }

    // MARK: The open request

    @ObservationIgnored private var openedDesk: ApprovalDesk?
    /// The names of the computers where no pairing gives them, as in a fixture.
    @ObservationIgnored var fixtureComputerNames: [String] = []
    @ObservationIgnored var creatures: AgentCreatureDirectory?

    /// The page of a request that no vault has to allow first. Its rules are shared with the other apps (`ApprovalDriver`), and this store only
    /// tells it what the lists bring.
    var desk: ApprovalDesk {
        if let openedDesk { return openedDesk }
        let computers = clients.indices.map { ApprovalDesk.Computer(id: deskComputer($0), client: clients[$0], clock: servedClocks[$0]) }
        let desk = ApprovalDesk(computers: computers, registry: configConsent, names: { [weak self] in self?.deskNames() ?? .init() }, date: now,
                                fingerprint: { await SecretVaultSession.thisPhoneFingerprint() })
        desk.onSettled = { [weak self] in self?.settledOnPage($0) }
        desk.onUnnamed = { [weak self] in self?.readNames(of: $0) }
        openedDesk = desk
        return desk
    }

    /// The key of the computer, or its place for one without a key.
    private func deskComputer(_ index: Int) -> String { clients[index].computerID ?? "computer-\(index)" }

    func deskRequest(for record: ElicitationRecord) -> ApprovalDesk.Request { .init(computer: deskComputer(record.computer), id: record.elicitationID) }

    private func deskNames() -> ApprovalDesk.Names {
        let shown = displayComputerNames(fixtureNames: fixtureComputerNames), machines = machineIDs()
        var names = ApprovalDesk.Names(fonsos: (creatures ?? .shared).namesByAgentID)
        for index in clients.indices {
            let id = deskComputer(index)
            if shown.indices.contains(index), !shown[index].isEmpty { names.computers[id] = shown[index] }
            names.machineIDs[id] = machines[id]
        }
        names.projects = budgetNames?.projects.mapValues(\.name) ?? [:]
        names.workspaces = budgetNames?.workspaces ?? [:]
        names.saved = budgetNames?.signIns.compactMapValues(\.label) ?? [:]
        return names
    }

    /// A spending card names a project or a saved key that Budgets may not know yet.
    private func readNames(of unnamed: ApprovalDesk.Unnamed) {
        guard let budgetNames else { return }
        if let project = unnamed.project, budgetNames.projects[project] == nil {
            Task { [clients] in await budgetNames.readProjects(from: clients) }
        }
        if let saved = unnamed.saved, budgetNames.signIns[saved] == nil, let home = budgetVault?() {
            Task { await budgetNames.readSignIns(home: home) }
        }
    }

    /// The open request is over, so it leaves the list and the bell before their next reading.
    private func settledOnPage(_ request: ApprovalDesk.Request) {
        guard let computer = clients.indices.first(where: { deskComputer($0) == request.computer }) else { return }
        let key = ElicitationRecord.key(request.id, computer: computer)
        guard pending.contains(where: { $0.id == key }) else { return }
        closeWithdrawnCard(key, since: nextReadSequence())
        pending.removeAll { $0.id == key }
        Task { [weak self] in await self?.onSettled?() }
    }

    // MARK: The computer's time

    /// The time now on the computer at `computer`, an index into `clients`, in
    /// milliseconds since 1970. A card's deadlines were written by that clock,
    /// so nothing on a card is compared with the phone's own. The phone's
    /// clock stands in while the computer hasn't sent its time.
    func nowMillis(for computer: Int) -> UInt64 {
        servedMillis(computer).map { UInt64(clamping: $0) } ?? UInt64(max(0, now().timeIntervalSince1970 * 1_000))
    }

    /// `nowMillis(for:)` as the date a card's page counts down with.
    func time(on computer: Int) -> Date {
        servedMillis(computer).map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? now()
    }

    /// Whether the computer at `computer` has sent its time.
    func servesTime(_ computer: Int) -> Bool { servedMillis(computer) != nil }

    private func servedMillis(_ computer: Int) -> Int64? {
        servedClocks.indices.contains(computer) ? servedClocks[computer].nowMillis() : nil
    }

    // MARK: Reading

    /// One paired computer's card list, as one poll read it.
    private struct ComputerCards: Sendable {
        let computer: Int
        var began: UInt64 = 0
        /// A list that answered `unchanged` has no page and is not failed.
        var page: ElicitationListPage?
        var failed = false
        var notGranted = false
        var consentRevision: String?
        /// When the reading of the whole list started.
        var asked = ContinuousClock.now
    }

    /// Every completed traversal publishes immediately; a pending computer
    /// retains its last cards while the poll's bounded waiter can return.
    ///
    /// The poll's own cadence (`fresh` false) skips a computer whose card watch
    /// is open, since its notices start that computer's reads. If such a read
    /// failed, the poll asks again: the notice won't come a second time.
    /// A deliberate refresh reads every computer.
    @discardableResult
    func refresh(fresh: Bool = true) async -> Bool {
        startReads(fresh: fresh, computers: fresh ? Array(clients.indices) : clients.indices.filter {
            !watches.isOpen($0) || consecutivePollFailures[$0, default: 0] > 0
                || (computerPages[$0] != nil && consentRevisions[$0] == nil)
        })
        await listReads.wait(untilStuck: !fresh)
        // After the first list read, an approval whose answer was lost before
        // the app last stopped is resolved from the journal, beside the poll
        // rather than holding it up.
        if !resolvedJournal {
            Task { [weak self] in await self?.resolveJournaledSecretApprovals() }
        }
        // Each poll also starts, beside it, a lookup for every lost answer
        // that has none running yet; a later poll tries again while one stays
        // unknown.
        for id in awaitedAnswers.keys where !resolvingAnswers.contains(id) {
            Task { [weak self] in await self?.resolveAwaitedAnswer(id: id) }
        }
        return listReads.notAnswered.isEmpty
    }

    private func startReads(fresh: Bool, computers: [Int]) {
        let clients = self.clients
        let clocks = servedClocks
        let revisions = consentRevisions
        let begin: @MainActor @Sendable () -> UInt64 = { [weak self] in self?.nextReadSequence() ?? 0 }
        listReads.start(fresh: fresh, computers: computers, read: { index in
            let read = await Self.readCards(from: clients[index], computer: index, clock: clocks[index],
                                            consentRevision: revisions[index], begin: begin)
            if read.failed { throw ManagementCallError(message: "approval list unavailable") }
            return read
        }, receive: { [weak self] computer, reply in
            guard let self else { return }
            switch reply {
            case let .success(read):
                self.consecutivePollFailures[computer] = 0
                if let page = read.page {
                    self.computerPages[computer] = page
                    self.consentRevisions[computer] = read.consentRevision
                    self.openedDesk?.listed(page.served, asked: read.asked, on: computer)
                } else {
                    self.openedDesk?.answered(computer)
                }
                self.mergePages(loaded: !read.notGranted, completedComputers: read.page == nil ? [] : [computer], began: read.began)
                // The computer answered, so a watch that closed for want of
                // a session may open again.
                self.watches.computerAnswered(computer)
            case .failure:
                self.consecutivePollFailures[computer] = min(3, (self.consecutivePollFailures[computer] ?? 0) + 1)
                self.openedDesk?.didNotAnswer(computer)
            }
        })
    }

    // MARK: Watches

    /// Keeps each computer's card watch open while the calling task (the home
    /// screen's, while the app is in the foreground) runs, and cancels them
    /// when it ends.
    ///
    /// A notice is a hint, never data: it starts one fresh read of that
    /// computer's list, which supersedes any read still in flight, so every
    /// change still reaches the cards through a read. Those reads are paced to
    /// the regular poll's interval (`NoticeReadPacer`). The watch always opens
    /// without a resume point, so its first item asks for that read.
    func runWatches() async {
        await watches.run(Array(clients.indices)) { index, openChanged in
            makeWatchLoop(index, openChanged: openChanged)
        }
        noticeReads.cancel()
    }

    /// Lets every watch that has gone back to polling try again. Sent when the
    /// home section changes.
    func retryWatches() {
        watches.retry()
    }

    private func makeWatchLoop(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let now = self.now
        let clock = servedClocks[index]
        return WatchLoop(client: clients[index], request: {
            (FedOperation.consentWatchPending.rawValue,
             [ElicitationWireKeys.paramClientFeatures: CingulateClientFeatures.declared])
        }, apply: { [weak self] body in
            let arrived = clock.moment()
            let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: body)
            guard ConsentWatchNotice.known.contains(notice.type) else {
                throw ManagementCallError(message: "card watch sent a \(notice.type) item")
            }
            if let card = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["card"] {
                clock.set(from: [card], at: arrived)
                if let card = ServedCard(card, asked: .now) { self?.openedDesk?.came(card, on: index) }
            }
            self?.noticeReads.noticed(index) { [weak self] in
                self?.startReads(fresh: true, computers: [index])
            }
        }, openChanged: openChanged, now: { now() })
    }

    private func mergePages(loaded: Bool, completedComputers: Set<Int>, began: UInt64) {
        if loaded || !computerPages.isEmpty {
            var merged: [String: ElicitationRecord] = [:]
            var order: [String] = []
            var unreadable: [UnreadableElicitationRow] = []
            for computer in clients.indices {
                let page = computerPages[computer]
                for record in page?.records ?? [] {
                    if merged[record.id] == nil { order.append(record.id) }
                    merged[record.id] = record
                }
                unreadable += page?.unreadable ?? []
            }
            apply(page: ElicitationListPage(records: order.compactMap { merged[$0] }, unreadable: unreadable),
                   completedComputers: completedComputers, began: began)
        } else {
            unreadable = []
        }
    }

    /// Reads one computer's Cingulate cards if granted, marking each with its
    /// computer. A missing grant is silent, not a failed read.
    private nonisolated static func readCards(
        from client: any ManagementClient, computer: Int, clock: ServedClock, consentRevision: String?,
        begin: @MainActor @Sendable () -> UInt64
    ) async -> ComputerCards {
        var read = ComputerCards(computer: computer)
        guard await client.isOperationAvailable(FedOperation.consentListPending.rawValue) else {
            read.notGranted = true
            return read
        }
        do {
            let poll = try await collectConsents(from: client, clock: clock, consentRevision: consentRevision, begin: begin)
            read.began = poll.began
            read.page = poll.page?.servedBy(computer: computer)
            read.asked = poll.asked
            read.consentRevision = poll.revision
        } catch {
            read.failed = true
        }
        return read
    }

    /// Reads one computer's whole list of pending Cingulate cards
    /// (`consent.list_pending`), page by page. `consentRevision` is the
    /// revision of that computer's last complete list, or nil when none has
    /// been read. Cingulate answers `unchanged` while the list still has that
    /// revision, so an unchanged list costs one round trip.
    private nonisolated static func collectConsents(
        from client: any ManagementClient, clock: ServedClock, consentRevision: String?,
        begin: @MainActor @Sendable () -> UInt64
    ) async throws -> (page: ElicitationListPage?, revision: String, began: UInt64, asked: ContinuousClock.Instant) {
        // Bound restarts so continuous card changes do not monopolize a poll.
        for _ in 0..<3 {
            // A restart reads a new snapshot, possibly after the person opened
            // a card during the preceding traversal or the grant check.
            let began = await begin(), asked = ContinuousClock.now
            let first = try await client.pendingConsents(ifRevision: consentRevision, clock: clock)
            if first.page == nil {
                guard consentRevision != nil else {
                    throw ManagementCallError(message: "consent unchanged without a completed list")
                }
                return (nil, first.revision, began, asked)
            }
            var page = first.page!
            var cursor = first.continuation
            var changed = false
            while let continuation = cursor {
                try Task.checkCancellation()
                let next = try await client.pendingConsents(continuation: continuation, clock: clock)
                guard next.revision == first.revision, let nextPage = next.page else {
                    changed = true
                    break
                }
                page.records += nextPage.records
                page.unreadable += nextPage.unreadable
                page.served += nextPage.served
                cursor = next.continuation
            }
            if !changed { return (page, first.revision, began, asked) }
        }
        throw ManagementCallError(message: "consent list changed during every traversal")
    }

    /// Applies one successful list read.
    ///
    /// Only the rows of `completedComputers`, the computers whose complete
    /// list this read returned, are applied. Every other row on the page is a
    /// computer's cached list, used only to keep that computer's cards listed
    /// in place: it never restores terms a newer read replaced, and never
    /// drops a card held only from a detail read.
    ///
    /// A complete list can close an already-held card even if it is the first
    /// list: a detail read, such as one a notification tap starts, may already
    /// be showing the card with its answer buttons enabled.
    /// Omission by an unavailable computer is not a withdrawal.
    func apply(page: ElicitationListPage, completedComputers: Set<Int>? = nil, began: UInt64? = nil) {
        let began = began ?? nextReadSequence()
        let completed = completedComputers ?? Set(clients.indices)
        for computer in completed { latestCompleteList[computer] = began }
        var previous = Set(pending.lazy.filter { completed.contains($0.computer) }.map(\.id))
        previous.formUnion(records.values.lazy.filter { $0.isPending && completed.contains($0.computer) }.map(\.id))
        previous.formUnion(dispatchChecks.keys.filter { id in
            ElicitationRecord.split(key: id).map { completed.contains($0.computer) } == true
        })
        let current = page.records.filter(\.isPending)
        let fresh = current.filter { completed.contains($0.computer) }
        let currentIDs = Set(fresh.map(\.id))
        // A damaged row can be a new round of a card whose old round ended,
        // or a card the phone has never read. Keep either notice visible.
        let damaged = page.unreadable.filter { $0.elicitationID != nil && completed.contains($0.computer) }
        for row in damaged {
            if !holdUnreadableCard(row.id, began: began) { consentRevisions[row.computer] = nil }
        }
        // An older list cannot contradict a card read after the list started,
        // even if this is the first list we received.
        var newerPending: [ElicitationRecord] = []
        for id in previous.subtracting(currentIDs) {
            if let latest = latestObservation[id], latest.began > began {
                if let record = records[id], record.isPending {
                    newerPending.append(record)
                    // This snapshot did not update every row. Do not let an
                    // unchanged reply ratify a withdrawal we haven't applied.
                    consentRevisions[record.computer] = nil
                }
                continue
            }
            if latestObservation[id]?.began == began { continue }
            latestObservation[id] = CardObservation(began: began, round: nil)
            closeWithdrawnCard(id, since: began)
        }
        for var record in fresh {
            if let held = records[record.id] { record.retainPackageBodies(from: held) }
            guard acceptObservation(record, began: began) else {
                if records[record.id] != record || isAwaitingFreshCard(record.id) { consentRevisions[record.computer] = nil }
                continue
            }
            store(record)
        }
        // Each computer's cards in the saved order: a computer that answered
        // in full lists its fresh rows; any other keeps its cached rows and
        // then the cards it already had listed from detail reads.
        let rows = Dictionary(grouping: current, by: \.computer)
        var order: [String] = []
        for computer in clients.indices {
            let listed = (rows[computer] ?? []).map(\.id)
            order += listed
            if !completed.contains(computer) {
                let kept = Set(listed)
                order += pending.lazy.filter { $0.computer == computer && !kept.contains($0.id) }.map(\.id)
            }
        }
        order += newerPending.sorted { ($0.createdAtMs ?? 0, $0.id) < ($1.createdAtMs ?? 0, $1.id) }.map(\.id)
        var placed = Set<String>()
        pending = order.compactMap { id in
            guard placed.insert(id).inserted, let record = records[id], record.isPending, !isLocallySettled(id),
                  !settledElsewhereIDs.contains(id), awaitingFresh[id]?.reason != .withdrawn
            else { return nil }
            return record
        }
        unreadable = page.unreadable.filter {
            $0.elicitationID == nil || records[$0.id] == nil || awaitingFresh[$0.id]?.reason == .unreadable
        }
        everLoaded = true
    }

    /// Closes a card that the read started at `began` shows is no longer
    /// waiting, though the card's own copy here still says pending.
    private func closeWithdrawnCard(_ id: String, since began: UInt64) {
        invalidateCardInput(id)
        // An answer from this device may still be on its way, so the card
        // isn't reported as settled elsewhere; its buttons stay off until
        // a newer read finds it pending again.
        if answerIsInFlight(id) || awaitingFresh[id]?.reason == .withdrawn {
            awaitingFresh[id] = FreshWait(since: began, reason: .withdrawn)
        } else if !isLocallySettled(id) {
            settledElsewhereIDs.insert(id)
        }
    }

    /// Takes the older cards that `record` replaced off the list and the bell,
    /// where the same question would otherwise stand twice. Opening a card from
    /// its notification reads only that card, so until the next list read this
    /// is all that says the older ones are over.
    private func closeCards(replacedBy record: ElicitationRecord) {
        for older in record.replaces {
            let key = ElicitationRecord.key(older, computer: record.computer)
            guard replacedIDs.insert(key).inserted, records[key]?.isPending == true else { continue }
            closeWithdrawnCard(key, since: latestObservation[record.id]?.began ?? nextReadSequence())
            pending.removeAll { $0.id == key }
        }
    }

    private func nextReadSequence() -> UInt64 {
        readSequence += 1
        return readSequence
    }

    // MARK: Freshness

    /// Only a readable card can vouch for a particular round. A later
    /// withdrawal or unreadable reply may refer to *any* round, so an older
    /// pending copy cannot overrule it even if it announces a reopening.
    private struct CardObservation {
        let began: UInt64
        let round: UInt64?
    }

    /// Why a card's answer buttons are held off until a newer read.
    private struct FreshWait {
        enum Reason {
            /// Its latest copy couldn't be decoded or named another card.
            case unreadable
            /// A complete list left it out while this device's answer was on
            /// its way.
            case withdrawn
        }

        /// The start of the read that suspended the card's actions.
        let since: UInt64
        let reason: Reason
    }

    static let awaitingUpdateLine = String(localized: .Elicitations.awaitingUpdate)
    private static let noLongerAvailableLine = String(localized: .Elicitations.requestNoLongerThere)

    /// Whether one read's copy of a card, started at `began`, may be applied.
    ///
    /// A settlement wins over a pending copy of its round. A newer round
    /// wins over a known earlier round, but not a subsequent omission.
    private func acceptObservation(_ record: ElicitationRecord, began: UInt64) -> Bool {
        let key = record.id
        let held = records[key]
        guard record.round >= (requiredRound[key] ?? 0), record.round >= (held?.round ?? 0) else { return false }
        let latest = latestObservation[key]
        if record.isPending {
            if held?.isPending == false, held?.round == record.round { return false }
            if replacedIDs.contains(key) { return false }
            // A replacement without a temporary preview must have a new ID.
            // Never turn a refusal or a later list into a challenge-free grant.
            if let held, held.transientPreview != nil, record.transientPreview == nil {
                holdUnreadableCard(key, began: began)
                return false
            }
            if let list = latestCompleteList[record.computer], list > began, (latest?.began ?? 0) < list { return false }
        }
        if let latest, latest.began > began {
            let reopening = latest.round.map { record.round > $0 } ?? false
            let settled = !record.isPending && held?.isPending == true && record.round == held?.round
            guard reopening || settled else { return false }
        }
        latestObservation[key] = CardObservation(began: began, round: record.round)
        requiredRound[key] = nil
        if let wait = awaitingFresh[key], began > wait.since {
            awaitingFresh[key] = nil
            if failure?.cardKey == key, failure?.text == Self.awaitingUpdateLine || failure?.text == Self.noLongerAvailableLine {
                failure = nil
            }
        }
        if !unreadable.isEmpty { unreadable.removeAll { $0.elicitationID != nil && $0.id == key } }
        return true
    }

    /// Whether a detail read started at `began` that found no card may be
    /// applied: not when a newer read of the card was already applied.
    private func acceptAbsence(_ key: String, began: UInt64) -> Bool {
        if let latest = latestObservation[key], latest.began > began { return false }
        latestObservation[key] = CardObservation(began: began, round: nil)
        return true
    }

    /// A detail read of a pending card, started at `began`, returned bytes
    /// that can't be read as a card or named another card. Unless a newer
    /// read was already applied, the card stays on show as last read, and
    /// pending writes and reviews are cancelled. Its buttons stay off until a read that started
    /// later returns it readable. A read that merely fails, offline or timed
    /// out, never comes here.
    @discardableResult
    private func holdUnreadableCard(_ key: String, began: UInt64) -> Bool {
        guard acceptAbsence(key, began: began) else { return false }
        awaitingFresh[key] = FreshWait(since: began, reason: .unreadable)
        invalidateCardInput(key)
        vaultAccessReviews[key]?.invalidate()
        if records[key]?.isPending == true { failure = ElicitationFailure(cardKey: key, text: Self.awaitingUpdateLine) }
        return true
    }

    /// Whether a detail read's error means the computer answered with bytes
    /// that aren't a readable card, rather than not answering at all.
    private static func isUnreadableReply(_ error: any Error) -> Bool {
        if error is ElicitationDecodeError { return true }
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == CocoaError.propertyListReadCorrupt.rawValue
    }

    /// Whether the card keyed `id` (`ElicitationRecord.id`, never a bare card
    /// id) has its answer buttons held off until a newer read returns it
    /// readable: its last detail read couldn't be read, or a complete list
    /// left it out while this device's answer was on its way.
    func isAwaitingFreshCard(_ id: String) -> Bool {
        awaitingFresh[id] != nil
    }

    /// The freshest record for one card: a fresh read, else the copy this
    /// store holds. `id` is either the card's key (`ElicitationRecord.id`,
    /// which names the computer that served it) or a bare card id as its
    /// computer served it (`elicitationID`), which is all a notification
    /// carries; `knownRecord(_:)` says how a bare id is matched.
    ///
    /// Always re-reads when asked, because a card that is open is waiting for
    /// the execution result that follows an answer. A read that fails keeps the
    /// known copy.
    @discardableResult
    func loadRecord(id: String, verifiedComputerID: String? = nil) async -> ElicitationRecord? {
        if case let .found(record) = await openRecord(id: id, verifiedComputerID: verifiedComputerID) { return record }
        return nil
    }

    /// What opening one card by its id found, for its page.
    enum OpenOutcome {
        case found(ElicitationRecord)
        /// No computer the phone asked returned the card: each answered that it
        /// has none, or doesn't offer card reads to this phone. `computer` is
        /// the one it was expected on, when the phone knows it.
        case gone(computer: Int?)
        /// The card's computer couldn't be read and the phone holds no copy.
        case unreachable(computer: Int?)
        /// The phone holds no copy, and `computer` answers but offers no card
        /// reads because it hasn't confirmed this app.
        case unconfirmed(computer: Int?)
    }

    /// Reads one card fresh, as `loadRecord` does, and says why there is none
    /// to show: a computer that couldn't be read is told apart from one that
    /// no longer has the card, so the page doesn't call a card withdrawn while
    /// its computer is offline. A card already held is still shown when its
    /// computer can't be read.
    func openRecord(id requestedID: String, verifiedComputerID: String? = nil) async -> OpenOutcome {
        guard let lookup = lookupKey(for: requestedID, verifiedComputerID: verifiedComputerID) else {
            return .gone(computer: nil)
        }
        // Bind a bare id before the first suspension. Another computer may
        // publish its own card with the same id while this lookup is away.
        let id = knownRecord(lookup)?.id ?? lookup
        // Each read of a card (the page shown, back in the foreground, or its
        // poll) first looks up the card's lost answer, unless a lookup for it
        // is already running; a later read tries again while it stays unknown.
        await resolveAwaitedAnswer(id: id)
        let expected = expectedComputer(for: id)
        do {
            if let record = try await readRecord(id: id) {
                store(record)
                return .found(records[record.id] ?? record)
            }
            // Gone from the provider. A card already showing a settled copy keeps
            // showing it; otherwise there is nothing left to answer.
            let key = id
            invalidateCardInput(key)
            pending.removeAll { $0.id == key }
            if records[key]?.isPending == true {
                localOutcomes[key] = .gone
                failure = ElicitationFailure(cardKey: key, text: String(localized: .Elicitations.requestUnavailable))
            }
            if let held = records[key] { return .found(held) }
            return .gone(computer: expected)
        } catch CardReadError.superseded {
            if let held = knownRecord(id) { return .found(held) }
            return isAwaitingFreshCard(id) ? .unreachable(computer: expected) : .gone(computer: expected)
        } catch let CardReadError.appNotConfirmed(computer) {
            if let held = knownRecord(id) { return .found(held) }
            return .unconfirmed(computer: expected ?? computer)
        } catch {
            if let held = knownRecord(id) { return .found(held) }
            return .unreachable(computer: expected)
        }
    }

    /// The computer a card id is expected on: the one that served the card
    /// held for it or the one its local key names; with a single paired
    /// computer, that one. Nil when the phone can't tell.
    private func expectedComputer(for id: String) -> Int? {
        if let known = knownRecord(id) { return known.computer }
        if let joined = ElicitationRecord.split(key: id), clients.indices.contains(joined.computer) {
            return joined.computer
        }
        return clients.count == 1 ? 0 : nil
    }

    /// Reads one card fresh. A card this store already holds is read from the
    /// computer that served it. A local key also selects one client exactly.
    /// An unbound bare id is looked for on every computer that grants
    /// `consent.get`, where a lookup that fails or finds nothing moves on.
    private func readRecord(id: String) async throws -> ElicitationRecord? {
        if let known = knownRecord(id) {
            return try await read(known.elicitationID, computer: known.computer)
        }
        // An id this store doesn't hold may still be a key, from a route made
        // before the store was rebuilt. A key starts with the computer's index
        // (see `ElicitationRecord.key`), which says which computer to ask.
        let computers: [Int]
        let cardID: String
        if let joined = ElicitationRecord.split(key: id), clients.indices.contains(joined.computer) {
            computers = [joined.computer]
            cardID = joined.elicitationID
        } else {
            computers = Array(clients.indices)
            cardID = id
        }
        var lastError: Error?
        for computer in computers {
            guard await clients[computer].isOperationAvailable(FedOperation.consentGet.rawValue) else {
                // Such a computer may well have the card; it only doesn't say.
                if clients[computer].ownProofReading?.leavesAppUnconfirmed == true, lastError == nil {
                    lastError = CardReadError.appNotConfirmed(computer: computer)
                }
                continue
            }
            do {
                if let record = try await read(cardID, computer: computer) { return record }
            } catch { lastError = error }
        }
        if let lastError { throw lastError }
        return nil
    }

    private enum CardReadError: Error {
        case mismatchedID
        /// The computer offers no card reads because it hasn't confirmed this app.
        case appNotConfirmed(computer: Int)
        /// The read started before a newer read of the card that was already
        /// applied, so what it returned is older news and isn't used.
        case superseded
    }

    /// Reads one card from one computer's provider, marked with the computer.
    ///
    /// A later observation takes precedence. The read after an owner check
    /// can also confirm the exact pending copy a concurrent read just saw.
    private func read(
        _ elicitationID: String, computer: Int, forReview: Bool = false
    ) async throws -> ElicitationRecord? {
        let key = ElicitationRecord.key(elicitationID, computer: computer)
        let began = nextReadSequence()
        let served: ElicitationRecord?
        do {
            served = try await clients[computer].elicitation(id: elicitationID, clock: servedClocks[computer])
        } catch where Self.isUnreadableReply(error) {
            holdUnreadableCard(key, began: began)
            throw error
        }
        guard var record = served else {
            guard acceptAbsence(key, began: began) else { throw CardReadError.superseded }
            return nil
        }
        guard record.elicitationID == elicitationID else {
            holdUnreadableCard(key, began: began)
            throw CardReadError.mismatchedID
        }
        record.computer = computer
        if !acceptObservation(record, began: began) {
            // Opening the page starts a read of its own. If both reads
            // succeeded and agree, keep the newer observation's position.
            // A withdrawal or unreadable copy has no observed round.
            guard forReview, record.isPending, let current = records[key],
                  current.hasSameTerms(as: record) || record.keepsGrantReviewOpen(with: current),
                  let latest = latestObservation[key], latest.began > began, latest.round == record.round,
                  requiredRound[key] == nil, !isAwaitingFreshCard(key), !settledElsewhereIDs.contains(key)
            else { throw CardReadError.superseded }
            return current
        }
        return record
    }

    /// The card this store holds for an id. A key matches its card exactly. A
    /// bare card id matches every held card with that id. When several
    /// computers hold one, a waiting card wins
    /// over a settled one, since a notification asks for an answer; among
    /// those, the most recently created wins, since a notification is sent when
    /// a card is created; a tie goes to the first computer in the saved order.
    private func knownRecord(_ id: String) -> ElicitationRecord? {
        if let record = records[id] { return record }
        // A local key with no matching row must not match another computer's
        // literal wire id, even if that computer returned the same string.
        guard ElicitationRecord.split(key: id) == nil else { return nil }
        func waits(_ record: ElicitationRecord) -> Int { record.isPending && !isLocallySettled(record.id) && !isSettledElsewhere(record.id) ? 1 : 0 }
        return records.values.filter { $0.elicitationID == id }.max { lhs, rhs in
            (waits(lhs), lhs.createdAtMs ?? 0, -lhs.computer) < (waits(rhs), rhs.createdAtMs ?? 0, -rhs.computer)
        }
    }

    func record(id: String, verifiedComputerID: String? = nil) -> ElicitationRecord? {
        lookupKey(for: id, verifiedComputerID: verifiedComputerID).flatMap(knownRecord)
    }

    /// A verified notification gives the card's id on its computer and that
    /// computer's id. Only the store can turn that pair into the key it files
    /// the card under.
    private func lookupKey(for id: String, verifiedComputerID: String?) -> String? {
        guard let verifiedComputerID else { return id }
        guard PushPayloadReader.wireIdentifier(id) != nil else { return nil }
        let matches = clients.indices.filter { clients[$0].computerID == verifiedComputerID }
        guard matches.count == 1, let computer = matches.first else { return nil }
        return ElicitationRecord.key(id, computer: computer)
    }

    /// Where this device stands on one record.
    func localState(id: String) -> ElicitationLocalState {
        // A lost answer the transport hasn't settled is still on its way as
        // far as this device knows.
        if answerIsInFlight(id) { return .settling }
        return localOutcomes[id] ?? .none
    }

    /// Whether this device answered, or is answering, the record. Such a settle
    /// is never reported back to the reader as news from elsewhere.
    func isLocallySettled(_ id: String) -> Bool {
        answerIsInFlight(id) || localOutcomes[id] != nil
    }

    private func answerIsInFlight(_ id: String) -> Bool {
        settlingIDs.contains(id) || awaitedAnswers[id] != nil || resolvingAnswers.contains(id)
    }

    /// Keep the page that can finish an existing answer if a newer copy of the request has unreadable inputs.
    func hasOpenSpecializedAnswer(_ record: ElicitationRecord) -> Bool {
        let id = record.id
        if record.isSecretUse, let model = secretUseModels[id] {
            return [.approving, .answeringCard, .unconfirmed].contains(model.stage) || answerIsInFlight(id)
        }
        if record.kind == ElicitationWireKeys.kindFlowInstall, let model = flowSecretsModels[id] {
            return [.approving, .answeringCard, .unconfirmed].contains(model.stage) || signingGrantID == id || answerIsInFlight(id)
        }
        if record.isConfigPlan, let model = configPlanModels[id], model.round == record.round {
            return model.stage != .choosing || answerIsInFlight(id)
        }
        return false
    }

    private func restoreFreshPending(_ id: String) {
        // A merge can hide the row during a send even if its own computer
        // never re-listed it. Restore the current round unless withdrawn.
        guard !answerIsInFlight(id) else { return }
        answerReadFloor[id] = nil
        guard let record = records[id], record.isPending,
              awaitingFresh[id] == nil,
              !isLocallySettled(id), !settledElsewhereIDs.contains(id), !pending.contains(where: { $0.id == id })
        else { return }
        let position = pending.firstIndex { $0.computer > record.computer } ?? pending.endIndex
        pending.insert(record, at: position)
    }

    func isSettledElsewhere(_ id: String) -> Bool {
        settledElsewhereIDs.contains(id)
    }

    // MARK: Answering

    private func invalidateCardInput(_ id: String) {
        dispatchChecks[id]?.invalidate()
    }

    func dispatchCheck(for record: ElicitationRecord, additionalExpiry: Int64? = nil,
                       authorization: (@Sendable () -> Bool)? = nil) -> ElicitationDispatchCheck {
        let expiresAt = [record.expiresAtMs, additionalExpiry].compactMap { $0 }.min()
        let check = ElicitationDispatchCheck(expiresAtMs: expiresAt, nowMs: nowMillis(for: record.computer),
                                             authorization: authorization, monotonicNow: dispatchNow)
        dispatchChecks[record.id]?.invalidate()
        dispatchChecks[record.id] = check
        return check
    }

    func releaseDispatchCheck(_ check: ElicitationDispatchCheck, for id: String) {
        check.invalidate()
        if dispatchChecks[id] === check { dispatchChecks[id] = nil }
    }

    private func releaseAnswerSlot() {
        submittingID = nil
        let waiters = answerSlotWaiters
        answerSlotWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Whether the card may still be answered from this device: not while it
    /// waits for a readable copy (`isAwaitingFreshCard`).
    func canAnswer(_ record: ElicitationRecord) -> Bool {
        let current = records[record.id] ?? record
        guard current.hasSameTerms(as: record), awaitingFresh[record.id] == nil else { return false }
        return current.isPending && submittingID == nil && !isLocallySettled(record.id)
            && !settledElsewhereIDs.contains(record.id)
    }

    /// Reads a card fresh after a pause in which the person reviewed it (an
    /// owner check, Face ID or signing), before an answer to it is sent.
    ///
    /// A current copy is stored and returned. The caller compares the returned
    /// copy with the one reviewed. A card the computer says it no longer has
    /// is closed here, with pending writes cancelled, and nil is returned. A read
    /// that fails or times out also returns nil but closes nothing: it isn't
    /// proof the card was withdrawn, and the held copy isn't proof it still
    /// exists.
    private func readCardAfterReview(_ elicitationID: String, computer: Int) async -> ElicitationRecord? {
        guard clients.indices.contains(computer) else { return nil }
        let key = ElicitationRecord.key(elicitationID, computer: computer)
        do {
            if let fresh = try await read(elicitationID, computer: computer, forReview: true) {
                guard fresh.id == key else { return nil }
                store(fresh)
                return fresh
            }
            invalidateCardInput(key)
            vaultAccessReviews[key]?.invalidate()
            if records[key]?.isPending != false {
                localOutcomes[key] = .gone
                pending.removeAll { $0.id == key }
            }
        } catch {
            // The cached card is not proof that the reviewed request still exists.
        }
        return nil
    }

    /// Sends one answer to Cingulate on the computer that served the card.
    /// This device's answer state is kept under the card's key. `envelope` is
    /// a `secret_use` allow's signed envelope, exactly as the vault was sent it;
    /// with `signature`, it is a fleet-mode allow this phone signed for
    /// Cingulate to keep, and `secretDispatch` is that approval's own check
    /// before the write.
    private func send(choiceID: String, record: ElicitationRecord, envelope: Data? = nil,
                      signature: Data? = nil, secretDispatch: SecretApprovalDispatchCheck? = nil,
                      signed: ConfigConsentSignedAnswer? = nil,
                      feedback: Bool = false, review: ElicitationDispatchCheck? = nil,
                      grant: GrantAnswer? = nil, flowGrants: FlowInstallGrantsAnswer? = nil) async {
        let current = records[record.id] ?? record
        if let grant {
            guard flowGrants == nil, grant.choiceID == choiceID, answeringGrantIDs.contains(record.id) else { return }
            if let review {
                guard dispatchChecks[record.id] === review, let latest = openGrant(record, choice: nil, check: review)
                else { return }
                if case let .approve(approval) = grant, !signs(approval, latest) { return }
            } else {
                // Only a no goes out without the check that a signature is made under.
                guard case .decline = grant, current.isGrantCard, current.hasSameTerms(as: record) else { return }
            }
        } else {
            guard !current.isGrantCard, current.hasSameTerms(as: record) else { return }
        }
        // Only the specialized flow answer can allow fleet statements or
        // prepared grants. A decline carries no signatures or envelope.
        let requiresVaultFlowAnswer = current.flowSecrets?.requiresVaultFlowAnswer == true
            || record.flowSecrets?.requiresVaultFlowAnswer == true
        if let flowGrants {
            guard requiresVaultFlowAnswer, grant == nil, flowGrants.choiceID == choiceID,
                  let review, dispatchChecks[record.id] === review, review.allowsWrite(),
                  let body = flowInstallGrants(current), flowGrants.matches(body) else { return }
        } else if requiresVaultFlowAnswer, record.option(id: choiceID)?.effect.isDecline != true {
            return
        }
        guard current.isPending, !settledElsewhereIDs.contains(record.id),
              !isAwaitingFreshCard(record.id) else { return }
        // No specialized answer path may grant a card with unreadable inputs.
        if current.inputsUnreadable,
           record.option(id: choiceID)?.effect.isDecline != true { return }
        let declining = record.option(id: choiceID)?.effect.isDecline == true
        // An ambiguous choice or one with an ordinary permission cannot be
        // answered by the specialized pages. The shared page owns approvals
        // that need selected rows, a separate owner check or a preview challenge.
        guard current.options.count(where: { $0.id == choiceID }) <= 1,
              current.option(id: choiceID)?.carriesPermission != true else { return }
        if !declining, current.asksForPicks || current.requirePresence
            || current.option(id: choiceID)?.requirePresence == true || current.transientPreview != nil { return }
        let checksDispatch = !declining || record.isVaultAccess || record.isGrantCard
        let check: ElicitationDispatchCheck?
        if let review {
            if dispatchChecks[record.id] !== review { dispatchChecks[record.id]?.invalidate() }
            dispatchChecks[record.id] = review
            check = review
        } else {
            check = checksDispatch ? dispatchCheck(for: current) : nil
        }
        defer {
            check?.invalidate()
            if let check, dispatchChecks[record.id] === check { dispatchChecks[record.id] = nil }
        }
        let id = record.id
        answerReadFloor[id] = nextReadSequence()
        submittingID = id
        failure = nil
        settlingIDs.insert(id)
        defer {
            settlingIDs.remove(id)
            releaseAnswerSlot()
            restoreFreshPending(id)
        }

        if record.isGrantCard || flowGrants != nil {
            // Leaving the card can still veto the write. Once it has been sent,
            // the app keeps waiting for the reply or reads back what happened.
            await withTaskCancellationHandler {
                await Task {
                    await sendBound(choiceID: choiceID, record: record, feedback: feedback, check: check,
                                    grant: grant, flowGrants: flowGrants)
                }.value
            } onCancel: {
                check?.invalidate()
            }
        } else {
            await sendBound(choiceID: choiceID, record: record, envelope: envelope, signature: signature,
                            secretDispatch: secretDispatch, signed: signed, feedback: feedback, check: check)
        }
    }

    private func sendBound(choiceID: String, record: ElicitationRecord, envelope: Data? = nil,
                           signature: Data? = nil, secretDispatch: SecretApprovalDispatchCheck? = nil,
                           signed: ConfigConsentSignedAnswer? = nil, feedback: Bool,
                           check: ElicitationDispatchCheck?, grant: GrantAnswer? = nil,
                           flowGrants: FlowInstallGrantsAnswer? = nil) async {
        var attempted = AwaitedAnswer(effect: nil, choiceID: choiceID, record: record,
                                      signedEnvelope: signature == nil ? nil : envelope)
        let outcome: ElicitationAnswerOutcome
        let clock = servedClocks[record.computer]
        do {
            if let grant {
                outcome = try await clients[record.computer].answerGrant(
                    id: record.elicitationID, answer: grant, clock: clock, dispatchAllowed: { check?.allowsWrite() == true })
            } else if let flowGrants {
                outcome = try await clients[record.computer].answerFlowInstallGrants(
                    id: record.elicitationID, answer: flowGrants, clock: clock, dispatchAllowed: { check?.allowsWrite() == true })
            } else {
                let fleet = signature != nil || (record.isSecretUse && record.secretUseItems?.contains { item in
                    guard let bytes = item.statementB64URL.flatMap(Base64URL.decode) else { return false }
                    return (try? SecretUseStatement(bytes: bytes))?.isFleet == true
                } == true)
                outcome = try await clients[record.computer].answerElicitation(
                    id: record.elicitationID, choiceID: choiceID, envelope: envelope, signature: signature,
                    signed: signed,
                    // A settings-change answer names the round the person was shown.
                    expectedRound: record.isConfigPlan ? record.round : nil,
                    features: fleet ? CingulateClientFeatures.fleetSecretUseAnswer
                        : record.flowSecrets?.requiresVaultFlowAnswer == true ? flowInstallAnswerFeatures(record)
                        : record.isVaultAccess ? [VaultAccessCard.feature]
                        : record.isConfigPlan && configConsent.isEnabled ? [ConfigPlanCard.feature] : nil,
                    clock: clock,
                    dispatchAllowed: check.map { check in
                        { @Sendable in check.allowsWrite() && secretDispatch?.currentFault == nil }
                    })
            }
        } catch let tracked as ManagementTrackedCallError {
            let error = tracked.underlying
            let undispatched = error is UndispatchedCallError
            if !undispatched, let effect = tracked.lostReplyEffect {
                attempted.effect = effect
                await settleLostAnswer(attempted)
            } else {
                if feedback { playAnswerFailure(error) }
                await answerFailed(error, attempted: attempted)
            }
            return
        } catch {
            if feedback { playAnswerFailure(error) }
            await answerFailed(error, attempted: attempted)
            return
        }
        guard answerMatches(outcome, attempted: attempted) else {
            await readAfterInconsistentAnswer(attempted)
            return
        }
        if feedback {
            switch outcome {
            case .settled:
                if record.options.contains(where: { $0.id == choiceID && $0.effect.isGrant }) || envelope != nil
                    || signed != nil {
                    Haptics.play(.success)
                }
            case .conflict, .notFound, .roundChanged, .statementReused, .cardRefused: Haptics.play(.warning)
            }
        }
        await answerSettled(outcome, record: record)
    }

    /// Validate immediate and retained replies identically, before reporting success.
    private func answerMatches(_ outcome: ElicitationAnswerOutcome, attempted: AwaitedAnswer) -> Bool {
        let record = attempted.record
        // A receipt for an old review must not settle a different one. Ask
        // for the current card if a refresh contradicted the original terms.
        if record.isGrantCard,
           let held = records[record.id], !attempted.sameRequest(held) { return false }
        guard VaultAccessCard.answerMatches(outcome, attempted: record, choiceID: attempted.choiceID) else { return false }
        switch outcome {
        case let .settled(returned):
            return attempted.matchesChoice(in: returned)
        case let .conflict(returned):
            return attempted.sameRequest(returned) && !returned.isPending
        case let .cardRefused(_, returned, _):
            // A refusal can describe a new round. It cannot change which
            // request this phone is waiting for.
            return returned.elicitationID == record.elicitationID && returned.round >= record.round
        case .notFound, .roundChanged, .statementReused: return true
        }
    }

    private func readAfterInconsistentAnswer(_ attempted: AwaitedAnswer) async {
        var readBack = attempted
        readBack.effect = nil
        await readAfterLostAnswer(readBack, verdictIsFinal: true,
                                  error: ElicitationDecodeError(reason: "inconsistent consent answer"))
    }

    private func playAnswerFailure(_ error: any Error) {
        let changed = ["elicitation_expired", "elicitation_not_found", "elicitation_invalid_choice", "elicitation_already_settled"]
        Haptics.play(changed.contains(error.managementCode ?? "") ? .warning : .error)
    }

    /// Shows how an answer settled, from the provider's reply or from the
    /// reply the transport recorded after the connection lost it.
    private func answerSettled(_ outcome: ElicitationAnswerOutcome, record: ElicitationRecord) async {
        let id = record.id
        guard (records[id]?.round ?? record.round) == record.round else { return }
        switch outcome {
        case let .cardRefused(refusal, card, _):
            guard card.elicitationID == record.elicitationID, card.round >= record.round else { return }
            var returned = card
            returned.computer = record.computer
            returned.keepSignatureList(of: record)
            // Reads overlapping a decision can have seen either side of the
            // change. Don't let a delayed refusal undo a removal, or a read
            // from before the decision undo a new owner check.
            if let sent = answerReadFloor[id], let latest = latestObservation[id], sent < latest.began {
                guard !isAwaitingFreshCard(id), records[id]?.isPending != false else { return }
                if returned.hasSameTerms(as: record) {
                    // Report the refusal without undoing a later wait renewal.
                    if let held = records[id] {
                        guard held.hasSameTerms(as: record) else { return }
                        returned = held
                    }
                } else {
                    holdUnreadableCard(id, began: nextReadSequence())
                    guard let current = await loadRecord(id: id), current.isPending,
                          current.round == record.round, !isAwaitingFreshCard(id) else { return }
                    returned = current
                }
            }
            // A read already in flight must not roll the card back once this
            // decision (or the explicit reconciliation above) has arrived.
            guard acceptObservation(returned, began: nextReadSequence()) else { return }
            store(returned)
            switch refusal {
            case .previewRequired:
                failure = ElicitationFailure(cardKey: id, text: ElicitationFailure.notAnsweredLine)
            case .presenceRequired:
                let message = !record.requirePresence && returned.requirePresence
                    ? String(localized: .Elicitations.lineConfirmationNowNeeded)
                    : String(localized: .Elicitations.lineNothingApproved)
                failure = ElicitationFailure(cardKey: id, text: message)
            case .changed, .pickInvalid: break
            }
            return
        case .roundChanged, .statementReused:
            if case let .roundChanged(round) = outcome, round > record.round {
                requiredRound[id] = round
                holdUnreadableCard(id, began: nextReadSequence())
            }
            // Nothing was recorded and nothing is sent again: the card is read
            // fresh, and the sentence goes on the model for the round it is in
            // now, since a reopened card gets a new one.
            await loadRecord(id: id)
            let text = outcome == .statementReused ? ConfigPlanCard.statementReused : ConfigPlanCard.changed
            if record.isConfigPlan {
                configPlanModel(for: record).show(text)
            } else {
                failure = ElicitationFailure(cardKey: id, text: ElicitationFailure.notAnsweredLine)
            }
            return
        default: break
        }
        if var returned = outcome.record, returned.round != record.round {
            returned.computer = record.computer
            store(returned)
            return
        }
        switch outcome {
        case var .settled(settled):
            settled.computer = record.computer
            localOutcomes[id] = .answeredHere
            store(settled)
        case var .conflict(settled):
            settled.computer = record.computer
            localOutcomes[id] = .alreadySettled
            store(settled)
        case .notFound:
            localOutcomes[id] = .gone
        case .roundChanged, .statementReused, .cardRefused:
            return
        }
        pending.removeAll { $0.id == id }
        await onSettled?()
    }

    /// Handles an answer the provider refused, or whose failure says nothing
    /// about whether it landed.
    private func answerFailed(_ error: any Error, attempted: AwaitedAnswer) async {
        let record = attempted.record
        let id = record.id
        guard (records[id]?.round ?? record.round) == record.round else { return }
        // There is nothing to confirm when the transport never sent the answer.
        if error is UndispatchedCallError {
            showNotAnswered(record, error: error)
            return
        }
        // A settings-change card shows only this app's own sentences.
        if record.isConfigPlan, let code = error.managementCode {
            failure = ElicitationFailure(cardKey: id, text: code == "elicitation_expired" ? ConfigPlanCard.expired : ConfigPlanCard.notAccepted)
            await loadRecord(id: id)
            return
        }
        if record.isSecretApproval, let sentence = Self.secretCardRefusalSentence(record, code: error.managementCode) {
            failure = ElicitationFailure(cardKey: id, text: sentence)
            await loadRecord(id: id)
            return
        }
        switch error.managementCode {
        case "elicitation_invalid_choice":
            failure = ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.lineNotOffered))
        case "elicitation_operator_required", "consent_unavailable":
            failure = ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.requestUnavailableLater))
        default:
            // Only a read of the card can confirm whether the answer landed.
            await readAfterLostAnswer(attempted, verdictIsFinal: true, error: error,
                                      warnsWhenUnread: true)
        }
    }

    // MARK: Secret use

    /// The vault session for the computer at `computer`, an index into the
    /// paired computers.
    func secretSession(forComputer computer: Int) -> SecretVaultSession {
        if let session = secretSessions[computer] { return session }
        let session = makeSecretSession(clients[computer])
        session.useTime(of: servedClocks[computer])
        secretSessions[computer] = session
        return session
    }

    /// The paired computers as their vaults name them, which a card's
    /// statements are matched against.
    var secretVaultMembers: SecretVaultMembers {
        SecretVaultMembers(memberIDs: clients.map(\.vaultMemberID))
    }

    /// Whether a `secret_use` card with these items may offer Allow: always
    /// for statements with no mode, and for fleet statements only while this
    /// phone's consent key is registered on the computer whose vault checks
    /// the approval. A simulator build holds no consent key
    /// (`ConfigConsentBuild`), so it never offers Allow on a fleet card. Used
    /// for drawing the card; Allow signs only with `fleetApprovalKey`.
    func offersSecretApproval(_ items: [SecretUseCardItem]) -> Bool {
        guard items.contains(where: { $0.statement?.isFleet == true }) else { return true }
        guard let vault = SecretUseCard.vaultComputer(items), clients.indices.contains(vault) else { return false }
        return configConsent.registration(computerID: clients[vault].computerID) != nil
    }

    /// The key a fleet-mode vault on the computer at `computer` checks an
    /// approval with: this phone's consent key, through the one signer the
    /// permission cards use (`ConfigConsentKeyRegistry.signer(for:)`), and the
    /// fingerprint that computer reported for it, read over the session live
    /// now. Nil when no such registration is kept, which is never repaired
    /// from a tap, or when the stored key isn't the registered one.
    func fleetApprovalKey(forComputer computer: Int) async -> SecretFleetApprovalKey? {
        guard clients.indices.contains(computer), let computerID = clients[computer].computerID,
              let registration = await configConsent.current(computerID: computerID, client: clients[computer]),
              let signer = configConsent.signer(for: registration) else { return nil }
        return SecretFleetApprovalKey(fingerprint: registration.keyFingerprint, signer: signer)
    }

    func canApproveRecoveryPasskey(_ record: ElicitationRecord) -> Bool {
        guard record.isRecoveryPasskeyPhone, !record.inputsUnreadable, !record.inputSupplied,
              let statement = record.recoveryPasskeyPhone,
              RecoveryPasskeyPhoneCard.Choice.allow.isOffered(on: record),
              secretVaultMembers.computer(named: statement.computer) == record.computer else { return false }
        return canAnswer(record)
    }

    func canDeclineRecoveryPasskey(_ record: ElicitationRecord) -> Bool {
        clients.indices.contains(record.computer) && RecoveryPasskeyPhoneCard.Choice.decline.isOffered(on: record) && canAnswer(record)
    }

    func recoveryPasskeyFlow(for record: ElicitationRecord) -> RecoveryPasskeyPhoneFlow {
        RecoveryPasskeyPhoneFlow(passkey: SystemRecoveryPasskeyPhoneAuthorizer(), prepare: { [self] in
            guard canApproveRecoveryPasskey(record) else { throw RecoveryPasskeyPhoneStatement.Invalid.statement }
            try await secretSession(forComputer: record.computer).prepareRecoveryPasskeyPhone()
        }, sign: { [self] statement, payload, time in
            guard canApproveRecoveryPasskey(record) else { throw RecoveryPasskeyPhoneStatement.Invalid.statement }
            return try await secretSession(forComputer: record.computer).signRecoveryPasskeyPhone(
                statement, payload: payload, issuedAtMillis: time, reason: RecoveryPasskeyPhoneCard.title)
        }, seal: { [self] request, attempt, retrying in
            try await sealRecoveryPasskey(request, attempt: attempt, retrying: retrying)
        }, verified: { [self] in
            // The vault can withdraw after claiming. The consent answer must
            // not hold up a verified file or replace that success.
            Task { [self] in _ = await answerRecoveryPasskey(record, choice: .allow) }
        }, decline: { [self] in await answerRecoveryPasskey(record, choice: .decline) })
    }

    private func sealRecoveryPasskey(_ request: RecoveryPasskeyPhoneSeal.Request,
                                    attempt: RecoveryPasskeyPhoneAttempts.Attempt, retrying: Bool) async throws -> RecoveryPasskeySealReply {
        let record = attempt.record
        let statement = attempt.statement
        guard secretVaultMembers.computer(named: statement.computer) == record.computer else { return .notSent }
        let initial: ElicitationDispatchCheck?
        if retrying { initial = nil }
        else {
            guard canApproveRecoveryPasskey(record) else { return .notSent }
            initial = dispatchCheck(for: record, additionalExpiry: statement.expiresAtMillis)
        }
        let fence = RecoveryPasskeyReplayFence(statement: statement, now: nowMillis(for: record.computer))
        if !RecoveryPasskeyPhoneCard.canReplay(record, current: records[record.id] ?? record) { fence.invalidateCurrent() }
        recoveryReplayFences[record.id] = (record, fence)
        defer {
            recoveryReplayFences[record.id] = nil
            if let initial { releaseDispatchCheck(initial, for: record.id) }
        }
        return try await RecoveryPasskeySealReply.send(request, statement: statement, to: clients[record.computer],
            initialDispatchAllowed: initial.map { check in { @Sendable in check.allowsWrite() } },
            replayDispatchAllowed: { fence.allowsReplay(claimSeen: $0) }, retrying: retrying, claimAlreadySeen: attempt.claimSeen,
            onClaim: { await MainActor.run { attempt.claimSeen = true } })
    }

    private func answerRecoveryPasskey(_ record: ElicitationRecord, choice: RecoveryPasskeyPhoneCard.Choice) async -> RecoveryPasskeyPhoneCard.Answer {
        let check: ElicitationDispatchCheck?
        switch choice {
        case .allow:
            // This branch is reached only after the signed seal returns the file.
            check = nil
        case .decline:
            if record.expiresAtMs.map({ $0 <= Int64(clamping: nowMillis(for: record.computer)) }) == true { return .expired }
            guard canDeclineRecoveryPasskey(record) else { return .unconfirmed }
            check = dispatchCheck(for: record)
            submittingID = record.id
            settlingIDs.insert(record.id)
        }
        defer {
            if let check {
                releaseDispatchCheck(check, for: record.id)
                settlingIDs.remove(record.id)
                submittingID = nil
                restoreFreshPending(record.id)
            }
        }
        let outcome = await clients[record.computer].answerRecoveryPasskeyCard(record, choice: choice, clock: servedClocks[record.computer],
            dispatchAllowed: check.map { check in { @Sendable in check.allowsWrite() } })
        if case .settled(let result) = outcome { await answerSettled(result, record: record) }
        return outcome
    }

    /// The paired computer whose vault serves the approval a card approved
    /// through the vault asks for, as its statements' `member_id` names it,
    /// or nil when the card can't be read. That vault holds the pending
    /// requests and makes the grants, so `secret.approve` goes there, while
    /// the card itself is answered on the computer that filed it.
    func secretVaultComputer(for record: ElicitationRecord) -> Int? {
        if record.isSecretUse {
            return SecretUseCard.vaultComputer(SecretUseCard.items(record, members: secretVaultMembers))
        }
        if record.isFlowInstallSecrets {
            return FlowSecretsCard.body(record, members: secretVaultMembers)?.vaultComputer
        }
        return nil
    }

    /// The key of the computer that filed `record` (`PairedComputer.id`),
    /// which the journal of approvals keeps beside the vault's.
    func secretCardComputerKey(_ record: ElicitationRecord) -> String? {
        clients[record.computer].computerID
    }

    /// The unfinished approval of `record`, as the journal kept it, and the
    /// computer whose vault it was sent to. Every paired computer's session is
    /// asked, since a forwarded request's approval went to the home rather
    /// than to the card's computer.
    private func journaledSecretApproval(
        for record: ElicitationRecord
    ) -> (approval: SecretUnconfirmedApproval, vaultComputer: Int)? {
        guard let cardComputerKey = secretCardComputerKey(record) else { return nil }
        for computer in clients.indices {
            if let approval = secretSession(forComputer: computer).journaledApproval(
                cardID: record.elicitationID, cardComputerKey: cardComputerKey, round: record.round) {
                return (approval, computer)
            }
        }
        return nil
    }

    /// This phone's state for one `secret_use` card. A card with an approval
    /// in the journal, as after a relaunch, starts unconfirmed with the
    /// journal's envelope.
    func secretUseModel(for record: ElicitationRecord) -> SecretUseCardModel {
        let record = records[record.id] ?? record
        if let model = secretUseModels[record.id] { return model }
        let model = SecretUseCardModel()
        if let journaled = journaledSecretApproval(for: record) {
            model.restore(
                journaled.approval, for: record, items: SecretUseCard.items(record, members: secretVaultMembers),
                sentTo: journaled.vaultComputer)
        }
        secretUseModels[record.id] = model
        return model
    }

    /// This phone's state for one flow install card that asks for secrets,
    /// restored from the journal as `secretUseModel(for:)` is.
    func flowSecretsModel(for record: ElicitationRecord) -> FlowSecretsCardModel {
        let record = records[record.id] ?? record
        if let model = flowSecretsModels[record.id] { return model }
        let model = FlowSecretsCardModel()
        if let journaled = journaledSecretApproval(for: record) {
            if record.flowSecrets?.carriesGrants == true {
                // Without the signature over the card's records an entry can't
                // finish this card, and is left unused.
                model.listApproval = journaled.approval.listSignature.map {
                    .init(signed: .init(envelope: journaled.approval.envelope, signature: $0))
                }
            } else {
                model.restore(journaled.approval, for: record, sentTo: journaled.vaultComputer, members: secretVaultMembers)
            }
        }
        flowSecretsModels[record.id] = model
        return model
    }

    /// Resolves every approval in the journal whose card this phone can read,
    /// as the app starts: each card's model is restored from the journal and
    /// asks for the vault's recorded answer. A card that can't be read now
    /// keeps its entry for its next showing or the next start. Run once per
    /// store, after its first list read.
    ///
    /// Each entry is found under the computer its approval was sent to, and
    /// its card is read from the computer that filed it, which for a
    /// forwarded request is another one.
    func resolveJournaledSecretApprovals() async {
        guard !resolvedJournal else { return }
        resolvedJournal = true
        for computer in clients.indices {
            for card in secretSession(forComputer: computer).journaledCards() {
                guard let cardComputer = clients.firstIndex(where: { $0.computerID == card.cardComputerKey }),
                      let record = await loadRecord(id: ElicitationRecord.key(card.cardID, computer: cardComputer))
                else { continue }
                if record.isSecretUse {
                    await secretUseModel(for: record).resolveUnconfirmed(record, store: self)
                } else if record.isFlowInstallSecrets {
                    await resolveUnconfirmedFlow(record)
                }
            }
        }
    }

    /// Looks up a flow install card's lost vault answer in the transport's
    /// record of the call, however that card was approved. Sends nothing to
    /// the vault.
    func resolveUnconfirmedFlow(_ record: ElicitationRecord) async {
        let model = flowSecretsModel(for: record)
        guard let held = model.listApproval else { return await model.resolveUnconfirmed(record, store: self) }
        guard records[record.id]?.isPending != false else { return forgetListApproval(of: record) }
        guard !held.isGranted, let approval = journaledSecretApproval(for: record)?.approval,
              approval.listSignature == held.signed.signature else { return }
        let resolution = await secretSession(forComputer: record.computer).resolution(of: approval)
        guard model.listApproval == held else { return }
        switch resolution {
        case let .answered(results):
            guard results.allSatisfy(\.isGranted) else {
                forgetListApproval(of: record)
                failure = ElicitationFailure(cardKey: record.id, text: FlowSecretsCard.listRefusalLine(results))
                return
            }
            // The person said yes to exactly this, so the card's answer follows
            // with the same signature. Every check before it is made again.
            model.listApproval?.isGranted = true
            // The card's page cancels its lookup as soon as the approval is
            // known, which mustn't stop the answer.
            await Task { await approveFlowInstallGrants(record) }.value
        case let .refused(refusal):
            forgetListApproval(of: record)
            failure = ElicitationFailure(cardKey: record.id,
                                         text: FlowSecretsCard.connectionRefusalLine(code: refusal.code, refusal: refusal))
        case .notSent:
            forgetListApproval(of: record)
        case .unresolved:
            break
        }
    }

    /// Drops a card's signed list from this phone, once nothing is left to
    /// send with it.
    private func forgetListApproval(of record: ElicitationRecord) {
        flowSecretsModel(for: record).listApproval = nil
        guard let key = secretCardComputerKey(record) else { return }
        secretSession(forComputer: record.computer).forgetApprovals(cardID: record.elicitationID, cardComputerKey: key)
    }

    /// Answers a card approved through the vault (`isSecretApproval`) allow,
    /// carrying `envelope`: the exact bytes the vault was sent and answered.
    /// Call it only after the vault's answer, so the vault holds the grant
    /// before Cingulate wakes the agent or installs the flow.
    ///
    /// True when the card settled, by this answer or otherwise; false when it
    /// is still open, with the reason in `failure`.
    /// Recovery also answers cards; only a foreground action opts into haptic feedback.
    @discardableResult
    func answerSecretUse(_ record: ElicitationRecord, envelope: Data, feedback: Bool = false) async -> Bool {
        guard record.isSecretApproval, !record.inputsUnreadable, canAnswer(record) else { return !isPendingHere(record) }
        guard let allow = record.soleOrdinaryOption(effect: .grant) else { return !isPendingHere(record) }
        rememberIfMissing(record)
        await send(choiceID: allow.id, record: record, envelope: envelope, feedback: feedback)
        return !isPendingHere(record)
    }

    /// Answers a fleet-mode `secret_use` card allow with the approval this
    /// phone signed (`SecretVaultSession.signFleetApproval`): `consent.answer`
    /// carrying the envelope and its signature at the top level, which
    /// Cingulate keeps and the issuing vault reads on its next feed read.
    /// Nothing goes to the vault, and the signed answer is never sent again
    /// by itself: a lost reply is settled from the transport's record or by
    /// reading the card back, as every tracked card answer is.
    ///
    /// Returns where this device then stands on the card: `answeredHere`
    /// only when the card's recorded signed answer carries these exact
    /// envelope bytes, `settling` while a lost reply is still unsettled, and
    /// `none` when nothing was recorded, so the card is still open.
    func answerFleetSecretUse(
        _ record: ElicitationRecord, signed: SecretApproval.Signed, dispatchCheck: SecretApprovalDispatchCheck,
        feedback: Bool = true
    ) async -> ElicitationLocalState {
        guard record.isSecretUse, !record.inputsUnreadable, canAnswer(record),
              let allow = record.soleOrdinaryOption(effect: .grant) else { return localState(id: record.id) }
        rememberIfMissing(record)
        await send(choiceID: allow.id, record: record, envelope: signed.envelope, signature: signed.signature,
                   secretDispatch: dispatchCheck, feedback: feedback)
        return localState(id: record.id)
    }

    /// Settles a lost fleet-mode answer to the card keyed `id`, when one is
    /// still awaited, then says where this device stands on the card, as
    /// `answerFleetSecretUse` does. Sends nothing to the computer.
    func settleFleetSecretUse(id: String) async -> ElicitationLocalState {
        await resolveAwaitedAnswer(id: id)
        return localState(id: id)
    }

    /// Declines a card approved through the vault (`isSecretApproval`).
    /// Nothing goes to the vault.
    ///
    /// Refused while this phone's model for the card says Decline isn't
    /// offered: after an approval whose answer was lost, the vault may hold
    /// the grant, and declining only the card would leave that grant live.
    func declineSecretUse(_ record: ElicitationRecord) async {
        guard record.isSecretApproval, canAnswer(record) else { return }
        if record.isSecretUse, !secretUseModel(for: record).offersDecline { return }
        if record.isFlowInstallSecrets, !flowSecretsModel(for: record).offersDecline { return }
        // Not while this phone is signing for the vault or for Approvals.
        if record.flowSecrets?.requiresVaultFlowAnswer == true, signingGrantID == record.id { return }
        guard let decline = record.soleOrdinaryOption(effect: .decline) else { return }
        let choiceID = decline.id
        rememberIfMissing(record)
        await send(choiceID: choiceID, record: record, feedback: true)
    }

    /// The sentence for a refusal Cingulate gave a vault-approved card's
    /// answer, in that kind of card's words.
    ///
    /// `elicitation_invalid_answer` on a `secret_use` card is Cingulate
    /// refusing the answer's fields, such as a fleet allow without its
    /// signature: nothing was recorded, so the card stays open to answer
    /// again rather than waiting on a read-back to say whether it landed.
    /// The same holds on a flow install card whose entries are vault
    /// grants, refused for a signature missing, extra or malformed.
    private static func secretCardRefusalSentence(_ record: ElicitationRecord, code: String?) -> String? {
        if record.isSecretUse || record.flowSecrets?.requiresVaultFlowAnswer == true, code == invalidAnswerCode {
            return ElicitationFailure.notAnsweredLine
        }
        return record.isSecretUse
            ? SecretUseCard.cardRefusalSentence(code: code) : FlowSecretsCard.cardRefusalSentence(code: code)
    }

    /// The code Cingulate refuses an answer with when its fields don't make
    /// a valid answer to the card.
    static let invalidAnswerCode = "elicitation_invalid_answer"

    /// Whether the card is still open as far as this phone knows. A card
    /// whose answer was lost and isn't settled yet may still be open.
    private func isPendingHere(_ record: ElicitationRecord) -> Bool {
        if awaitedAnswers[record.id] != nil { return true }
        return localState(id: record.id) == .none && records[record.id]?.isPending != false
    }

    private static func unavailableAnswerReadFailure(_ id: String) -> ElicitationFailure {
        ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.answerUnconfirmedReopen))
    }

    /// A direct action can arrive before the card list. Never replace a newer
    /// waiting clock with the one captured by a button.
    private func rememberIfMissing(_ record: ElicitationRecord) {
        if records[record.id] == nil { records[record.id] = record }
    }

    private func store(_ record: ElicitationRecord) {
        // Even an equal subscript write tells observers to rebuild the card
        // and bell. A renewed wait changes the clock but not the terms.
        let changed: Bool
        if let held = records[record.id] {
            let termsChanged = !held.hasSameTerms(as: record)
            changed = termsChanged || held.blockUntilMs != record.blockUntilMs || held.replaces != record.replaces
            guard record.round >= held.round else { return }
            if record.round == held.round, !held.isPending, record.isPending { return }
            // The answer receipt predates execution. It can confirm who
            // answered without replacing a later report of what happened.
            if record.round == held.round, held.execution != nil, record.execution == nil { return }
            if termsChanged, !held.keepsGrantReviewOpen(with: record) { invalidateCardInput(record.id) }
            if record.round > held.round { clearOlderRound(of: record) }
        } else {
            changed = true
            if dispatchChecks[record.id] != nil { invalidateCardInput(record.id) }
        }
        if changed { records[record.id] = record }
        closeCards(replacedBy: record)
        if let replay = recoveryReplayFences[record.id], !RecoveryPasskeyPhoneCard.canReplay(replay.record, current: record) {
            replay.fence.invalidateCurrent()
        }
        // A fresh read can restore a missing bell row even when the detail
        // record was already up to date.
        if let index = pending.firstIndex(where: { $0.id == record.id }) {
            if !record.isPending { pending.remove(at: index) }
            else if pending[index] != record { pending[index] = record }
        } else if record.isPending, !isLocallySettled(record.id) {
            pending.append(record)
        }
    }

    /// A reopened card must not inherit permission or an uncertain answer from
    /// the round whose approval the computer could not verify.
    private func clearOlderRound(of record: ElicitationRecord) {
        let id = record.id
        awaitedAnswers[id] = nil
        answerReadFloor[id] = nil
        localOutcomes[id] = nil
        settlingIDs.remove(id)
        settledElsewhereIDs.remove(id)
        if failure?.cardKey == id { failure = nil }
        secretUseModels[id] = nil
        flowSecretsModels[id] = nil
        configPlanModels[id] = nil
        if let key = secretCardComputerKey(record) {
            for computer in clients.indices {
                _ = secretSession(forComputer: computer).journaledApproval(
                    cardID: record.elicitationID, cardComputerKey: key, round: record.round)
            }
        }
    }

    // MARK: Lost answers

    /// An answer whose reply could not be read. With an effect id, read its
    /// outcome from the transport first; otherwise only the card can settle it.
    private struct AwaitedAnswer {
        var effect: String?
        let choiceID: String
        let record: ElicitationRecord
        /// A fleet-mode `secret_use` allow's envelope. Only a card whose
        /// recorded signed answer carries these exact bytes was answered by
        /// this attempt.
        var signedEnvelope: Data? = nil

        // The reply has no local computer index. The client we sent the
        // answer to already identifies the computer.
        func sameRequest(_ returned: ElicitationRecord) -> Bool {
            guard returned.elicitationID == record.elicitationID, returned.round == record.round,
                  returned.kind == record.kind else { return false }
            if record.isGrantCard { return record.sameGrantStatement(as: returned) }
            return true
        }

        func matchesChoice(in returned: ElicitationRecord) -> Bool {
            guard sameRequest(returned), returned.state == ElicitationWireKeys.stateAnswered,
                  returned.answeredChoiceID?.utf8.elementsEqual(choiceID.utf8) == true else { return false }
            if let signedEnvelope { return returned.secretUseAnswerEnvelope == signedEnvelope }
            return true
        }
    }

    /// Lost answers whose outcome isn't known yet, by card key. Held in memory
    /// only, like every card: after a relaunch the card is read fresh, and an
    /// answer sent again to an answered card gets Cingulate's own outcome.
    private var awaitedAnswers: [String: AwaitedAnswer] = [:]
    /// Cards whose lost answer is being looked up right now, so one call is
    /// never asked about twice at once.
    private var resolvingAnswers = Set<String>()

    /// Asks the transport again what became of a lost answer to the card
    /// keyed `id`, and shows it when known. Sends nothing to the computer.
    /// Does nothing when no answer is awaited for the card, or a lookup for
    /// it is already running.
    func resolveAwaitedAnswer(id: String) async {
        guard let awaited = awaitedAnswers[id], !resolvingAnswers.contains(id) else { return }
        resolvingAnswers.insert(id)
        defer {
            resolvingAnswers.remove(id)
            restoreFreshPending(id)
        }
        await settleLostAnswer(awaited)
    }

    /// Decides an answer whose reply was lost from what the transport
    /// recorded for its effect id, never from the card merely reading
    /// pending: a pending read proves nothing while the transport may still
    /// deliver the answer.
    ///
    /// A recorded reply or refusal is shown as if it had come back directly,
    /// and an answer proved never sent can be given again. An answer settled
    /// as possibly delivered, or whose outcome the transport no longer holds,
    /// is final, so the card then decides it. When the outcome isn't known yet
    /// (the lookup timed out, found the store closed, or failed with an error
    /// that can't be sorted), the card can still show the answer landed;
    /// otherwise the answer stays awaited, and is asked about again later.
    private func settleLostAnswer(_ awaited: AwaitedAnswer) async {
        let id = awaited.record.id
        guard let effect = awaited.effect else {
            await readAfterLostAnswer(awaited, verdictIsFinal: true,
                                      error: ElicitationDecodeError(reason: "unreadable consent answer"))
            return
        }
        let settled = await clients[awaited.record.computer].settledMutation(
            effect: effect, method: FedOperation.consentAnswer.rawValue)
        guard (records[id]?.round ?? awaited.record.round) == awaited.record.round else { return }
        switch settled {
        case let .reply(body):
            awaitedAnswers[id] = nil
            do {
                let outcome = try ElicitationReplyParser.answerOutcome(data: body, vault: clients[awaited.record.computer].vaultMemberID)
                if answerMatches(outcome, attempted: awaited) {
                    await answerSettled(outcome, record: awaited.record)
                } else {
                    await readAfterInconsistentAnswer(awaited)
                }
            } catch {
                // The provider took the answer but its reply can't be read
                // here: the card decides.
                await readAfterLostAnswer(awaited, verdictIsFinal: true, error: error)
            }
        case let .refused(error):
            if preservePendingGrantReplacement(for: awaited, verdictIsFinal: true) { return }
            awaitedAnswers[id] = nil
            await answerFailed(error, attempted: awaited)
        case let .notSent(error):
            if preservePendingGrantReplacement(for: awaited, verdictIsFinal: true) { return }
            awaitedAnswers[id] = nil
            showNotAnswered(awaited.record, error: error)
        case let .indeterminate(error):
            await readAfterLostAnswer(awaited, verdictIsFinal: true, error: error)
        case let .unknown(error):
            await readAfterLostAnswer(awaited, verdictIsFinal: false, error: error)
        }
    }

    /// A different pending grant already held at the same id and round must
    /// survive every late result for the older attempt. A final result releases
    /// only that attempt. An unresolved one keeps its write barred without
    /// attaching its warning or outcome to the replacement.
    private func pendingGrantReplacement(for awaited: AwaitedAnswer) -> ElicitationRecord? {
        guard awaited.record.isGrantCard, let held = records[awaited.record.id],
              held.isPending, held.round == awaited.record.round, !awaited.sameRequest(held) else { return nil }
        return held
    }

    @discardableResult
    private func preservePendingGrantReplacement(for awaited: AwaitedAnswer, verdictIsFinal: Bool) -> Bool {
        guard pendingGrantReplacement(for: awaited) != nil else { return false }
        if verdictIsFinal {
            awaitedAnswers[awaited.record.id] = nil
        } else {
            awaitedAnswers[awaited.record.id] = awaited
        }
        return true
    }

    /// Reads the card once when a lost answer has no usable reply: the
    /// transport recorded none, or one this build can't read. A card that has
    /// settled shows how. A card still pending means the answer wasn't
    /// recorded only when `verdictIsFinal`, that is when the transport will
    /// never deliver it; otherwise, and when the card can't be read, the
    /// answer stays awaited. With `warnsWhenUnread`, a card that can't be
    /// read also shows a warning that the answer couldn't be confirmed.
    ///
    /// The whole attempt is kept while the answer stays awaited, so a later
    /// read credits this device only with the choice and signed envelope it sent.
    private func readAfterLostAnswer(_ awaited: AwaitedAnswer, verdictIsFinal: Bool, error: any Error,
                                     warnsWhenUnread: Bool = false) async {
        let id = awaited.record.id
        let record: ElicitationRecord?
        do {
            record = try await read(awaited.record.elicitationID, computer: awaited.record.computer)
        } catch {
            guard (records[id]?.round ?? awaited.record.round) == awaited.record.round else { return }
            if preservePendingGrantReplacement(for: awaited, verdictIsFinal: verdictIsFinal) { return }
            // The warning explains why there is no result; it doesn't make
            // another attempt safe while the original answer is unconfirmed.
            if warnsWhenUnread || awaited.record.isGrantCard { failure = Self.unavailableAnswerReadFailure(id) }
            awaitedAnswers[id] = awaited
            return
        }
        guard (records[id]?.round ?? awaited.record.round) == awaited.record.round else { return }
        if let held = pendingGrantReplacement(for: awaited) {
            let confirmsHeld = record.map { $0.isPending && held.sameGrantStatement(as: $0) } == true
            if !confirmsHeld {
                preservePendingGrantReplacement(for: awaited, verdictIsFinal: verdictIsFinal)
                return
            }
        }
        guard let record else {
            awaitedAnswers[id] = nil
            localOutcomes[id] = .gone
            failure = ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.answerUnconfirmedGone))
            pending.removeAll { $0.id == id }
            await onSettled?()
            return
        }
        if record.round < awaited.record.round {
            awaitedAnswers[id] = awaited
            return
        }
        if record.round > awaited.record.round { store(record); return }
        if awaited.record.isGrantCard, !awaited.sameRequest(record) {
            let confirmsHeldReplacement = pendingGrantReplacement(for: awaited)?.sameGrantStatement(as: record) == true
            // A pending read is conclusive only once transport cannot deliver
            // the answer again. A readable copy can then replace the one we
            // could only decline, without crediting it with the old decision.
            if verdictIsFinal, record.id == id, record.isPending,
               record.permissionCard != nil {
                awaitedAnswers[id] = nil
                store(record)
                let attemptedWasReadable = awaited.record.permissionCard != nil
                failure = ElicitationFailure(cardKey: id, text: attemptedWasReadable
                    ? String(localized: .Elicitations.answerUnconfirmedReview) : ElicitationFailure.notAnsweredLine)
                return
            }
            if !confirmsHeldReplacement {
                failure = ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.answerUnconfirmed))
            }
            awaitedAnswers[id] = awaited
            return
        }
        if awaited.record.isVaultAccess, !VaultAccessCard.sameCard(record, awaited.record) {
            failure = ElicitationFailure(cardKey: id, text: String(localized: .Elicitations.answerUnconfirmed))
            awaitedAnswers[id] = awaited
            return
        }
        if awaited.effect == nil, failure == Self.unavailableAnswerReadFailure(id) {
            failure = nil
        }
        store(record)
        if record.round != awaited.record.round { return }
        guard !record.isPending else {
            if verdictIsFinal {
                awaitedAnswers[id] = nil
                showNotAnswered(record, error: error)
            } else {
                awaitedAnswers[id] = awaited
            }
            return
        }
        awaitedAnswers[id] = nil
        localOutcomes[id] = awaited.matchesChoice(in: record) ? .answeredHere : .alreadySettled
        pending.removeAll { $0.id == id }
        await onSettled?()
    }

    /// Says on the card that its answer wasn't recorded, as a failed answer
    /// to a card still pending always has, so the reader can answer again.
    private func showNotAnswered(_ record: ElicitationRecord, error: any Error) {
        guard record.isSandboxEscape || (error.storeBusyRetryDelay == nil && !error.isCancellation) else { return }
        if let wait = awaitingFresh[record.id] {
            let text = wait.reason == .unreadable ? Self.awaitingUpdateLine : Self.noLongerAvailableLine
            failure = ElicitationFailure(cardKey: record.id, text: text)
            return
        }
        if let veto = error as? UndispatchedCallError, veto.underlying is ManagementDispatchVeto {
            let current = records[record.id] ?? record
            if let expiry = current.expiresAtMs, expiry <= Int64(clamping: nowMillis(for: current.computer)) {
                failure = ElicitationFailure(cardKey: record.id, text: String(localized: .Elicitations.nothingSentExpired))
            } else {
                failure = ElicitationFailure(cardKey: record.id, text: String(localized: .Elicitations.nothingSentChanged))
            }
            return
        }
        // An error's description can carry wording from the network or the computer.
        failure = ElicitationFailure(cardKey: record.id, text: ElicitationFailure.notAnsweredLine)
    }
}

private extension ElicitationListPage {
    /// The page with every card and unreadable row marked as served by one
    /// paired computer.
    func servedBy(computer: Int) -> ElicitationListPage {
        ElicitationListPage(
            records: records.map { record in
                var record = record
                record.computer = computer
                return record
            },
            unreadable: unreadable.map { row in
                var row = row
                row.computer = computer
                return row
            }, served: served)
    }
}

// MARK: Vault access

extension ElicitationStore {
    /// The phase of this card's vault approval attempt, so a reopened page can
    /// show the right actions without reading the signed approval.
    func vaultAccessAttemptPhase(for record: ElicitationRecord) -> VaultAccessAttemptPhase? {
        if let attempt = vaultAccessAttempt(for: record) {
            switch attempt.state {
            case .inProgress: return .inProgress
            case .uncertain: return .couldNotConfirm
            case .finished(.approved): return .approved
            case .finished: break
            }
        }
        return outstandingVaultAccess(for: record) == nil ? nil : .blocked
    }

    func vaultAccessOutcome(for record: ElicitationRecord) -> VaultAccessOutcome? {
        guard case let .finished(outcome)? = vaultAccessAttempt(for: record)?.state else { return nil }
        return outcome
    }

    private func vaultAccessAttempt(for record: ElicitationRecord) -> VaultAccessAttempt? {
        guard let id = record.vaultAccess?.requestID, let attempt = vaultAccessAttempts[id],
              attempt.record.id == record.id, VaultAccessCard.sameCard(attempt.record, record) else { return nil }
        return attempt
    }

    private func outstandingVaultAccess(for record: ElicitationRecord) -> VaultAccessAttempt? {
        vaultAccessAttempts.values.first { attempt in
            guard attempt.record.id == record.id || attempt.record.vaultAccess?.requestID == record.vaultAccess?.requestID else { return false }
            switch attempt.state {
            case .inProgress, .uncertain: return true
            case .finished: return false
            }
        }
    }

    func proveVaultAccessHome(_ record: ElicitationRecord) async -> Bool {
        guard let statement = record.vaultAccess, clients.indices.contains(record.computer),
              statement.computer == nil || statement.computer == clients[record.computer].vaultMemberID else { return false }
        // A vault access card goes only to the account's home, found through
        // the same probe as Secrets, not the computer that filed the card.
        let computers = clients.compactMap { client in
            client.computerID.map { SecretHomeComputer(key: $0, name: nil, client: client) }
        }
        let (resolution, _) = await SecretHomeProbe.resolve(computers, remembered: nil)
        guard case let .found(home, _) = resolution else { return false }
        let matches = clients.indices.filter { clients[$0].computerID == home.computerKey }
        return matches.count == 1 && matches.first == record.computer
    }

    func vetoVaultAccessReview(_ record: ElicitationRecord) {
        vaultAccessReviews[record.id]?.invalidate()
    }

    func approveVaultAccess(_ record: ElicitationRecord, reason: String) async -> VaultAccessOutcome {
        #if DEBUG
        onVaultAccessApprovalForTesting?()
        #endif
        guard let statement = record.vaultAccess, canSendVaultAccessChoice(.allow, on: record),
              outstandingVaultAccess(for: record) == nil, !vaultAccessIsFinal(record)
        else { return .notAnswerable }
        rememberIfMissing(record)
        vaultAccessAttempts[statement.requestID] = VaultAccessAttempt(record: record, state: .inProgress)
        let review = dispatchCheck(for: record, additionalExpiry: statement.expiresAtMillis)
        vaultAccessReviews[record.id] = review
        // Dismissing a page can veto the write, but not abandon a sent call's reply.
        return await Task { await runVaultAccess(record, statement: statement, review: review, reason: reason) }.value
    }

    private func runVaultAccess(_ record: ElicitationRecord, statement: VaultAccessStatement,
                                review: ElicitationDispatchCheck, reason: String) async -> VaultAccessOutcome {
        defer {
            if vaultAccessReviews[record.id] === review { vaultAccessReviews[record.id] = nil }
            releaseDispatchCheck(review, for: record.id)
        }
        guard await proveVaultAccessHome(record) else { return rememberVaultAccess(.unprovenHome, record: record) }
        guard review.allowsWrite(), canSendVaultAccessChoice(.allow, on: record) else {
            return rememberVaultAccess(.notAnswerable, record: record)
        }
        let signed: VaultAccessApproval.Signed
        do { signed = try await secretSession(forComputer: record.computer).signVaultAccess(statement, reason: reason) }
        catch {
            let outcome: VaultAccessOutcome = switch error {
            case SecretFault.signingKeyUnavailable(.authenticationRefused): .signingFailed(.cancelled)
            case let SecretFault.signingKeyUnavailable(state): .signingFailed(.keyUnavailable(state))
            case let failure as VaultAccessOutcome.SigningFailure: .signingFailed(failure)
            case VaultAccessApproval.Fault.invalidEnvelope: .notAnswerable
            case VaultAccessApproval.Fault.invalidSignature: .signingFailed(.keyUnavailable(.corruptStoredKey))
            default: .signingFailed(.keyUnavailable(.sealedStorageUnavailable))
            }
            return rememberVaultAccess(outcome, record: record)
        }
        // Check the authority again after Face ID. A cached pending copy is
        // not evidence that the card remained open during authentication.
        guard review.allowsWrite(),
              let fresh = await readCardAfterReview(record.elicitationID, computer: record.computer),
              fresh.hasSameTerms(as: record), canSendVaultAccessChoice(.allow, on: fresh), review.allowsWrite() else {
            return rememberVaultAccess(.notAnswerable, record: record)
        }
        // The session stamped the signature with this phone's clock, so its
        // age is measured by the same one, not by the card's computer.
        let result = await clients[record.computer].approveVaultAccess(signed, statement: statement, dispatchAllowed: { [now] in
            review.allowsWrite() && now().timeIntervalSince1970 * 1_000 <= Double(signed.issuedAtMillis) + 110_000
        })
        switch result.reply {
        case .approved: return await finishVaultAccessApproval(record)
        case .notSent: return rememberVaultAccess(.notSent, record: record)
        case let .refused(code) where code.isKnownNondecision || code.isFinalDecision:
            await secretSession(forComputer: record.computer).vaultAccessRefused(code)
            return rememberVaultAccess(.refused(code), record: record)
        case .refused, .unknown:
            var recovery = VaultAccessRecovery(signed: signed)
            recovery.rememberUnknown(effect: result.effect, replay: false)
            return rememberVaultAccessRecovery(recovery, record: record)
        }
    }

    /// Only an explicit check resends a lost approval. It can check the same
    /// request after withdrawal or expiry, but neither a different card nor a
    /// new signature can stand in for the original decision.
    func checkVaultAccess(_ record: ElicitationRecord) async -> VaultAccessOutcome {
        guard let attempt = vaultAccessAttempt(for: record), let statement = attempt.record.vaultAccess else { return .notAnswerable }
        if case .finished(.approved) = attempt.state { return .approved }
        guard case let .uncertain(recovery) = attempt.state else { return .notAnswerable }
        vaultAccessAttempts[statement.requestID]?.state = .inProgress
        let review = ElicitationDispatchCheck(expiresAtMs: nil, nowMs: nowMillis(for: record.computer))
        vaultAccessReviews[record.id] = review
        return await Task {
            defer { if vaultAccessReviews[record.id] === review { vaultAccessReviews[record.id] = nil } }
            return await recoverVaultAccess(attempt.record, statement: statement, original: recovery, replayReview: review)
        }.value
    }

    /// When a page opens, settles an approval whose reply was lost, from the
    /// transport's record of each tracked send. It only reads that record and
    /// never sends the approval again.
    func resolveVaultAccess(_ record: ElicitationRecord) async {
        guard let attempt = outstandingVaultAccess(for: record), let statement = attempt.record.vaultAccess,
              case let .uncertain(recovery) = attempt.state, !recovery.effects.isEmpty else { return }
        vaultAccessAttempts[statement.requestID]?.state = .inProgress
        _ = await Task {
            await recoverVaultAccess(attempt.record, statement: statement, original: recovery, replayReview: nil)
        }.value
    }

    private func recoverVaultAccess(_ record: ElicitationRecord, statement: VaultAccessStatement,
                                    original: VaultAccessRecovery, replayReview: ElicitationDispatchCheck?) async -> VaultAccessOutcome {
        var recovery = original
        let client = clients[record.computer]
        for effect in original.effects {
            let reply: VaultAccessVaultReply
            switch await client.settledMutation(effect: effect.id, method: FedOperation.accessApprove.rawValue) {
            case let .reply(body): reply = VaultAccessVaultReply(body: body, statement: statement)
            case let .refused(error): reply = .refused(.init(code: error.managementCode ?? ""))
            case .notSent: reply = .notSent
            case .indeterminate: reply = .unknown
            case .unknown: continue
            }
            recovery.effects.removeAll { $0 == effect }
            switch reply {
            case .approved: return await finishVaultAccessApproval(record)
            case .notSent: break
            case let .refused(code) where code.isFinalDecision:
                return rememberVaultAccess(.refused(code), record: record)
            case .refused(.approvalInvalid) where effect.replay:
                return rememberVaultAccess(.notSent, record: record)
            case let .refused(code) where code.isKnownNondecision:
                await secretSession(forComputer: record.computer).vaultAccessRefused(code)
                recovery.lastRefusal = code
            case .unknown, .refused:
                recovery.possiblyDeliveredWithoutEffect = true
            }
        }
        guard recovery.hasUnresolvedDelivery else {
            return rememberVaultAccess(recovery.lastRefusal.map(VaultAccessOutcome.refused) ?? .notSent, record: record)
        }
        guard let replayReview, replayReview.allowsWrite() else { return rememberVaultAccessRecovery(recovery, record: record) }
        let session = secretSession(forComputer: record.computer)
        var reregistered = false
        if recovery.lastRefusal == .phoneNotRegistered {
            guard case .ready = await session.prepare() else { return rememberVaultAccessRecovery(recovery, record: record) }
            reregistered = true
        }
        while replayReview.allowsWrite() {
            let result = await client.approveVaultAccess(recovery.signed, statement: statement, dispatchAllowed: { replayReview.allowsWrite() })
            switch result.reply {
            case .approved: return await finishVaultAccessApproval(record)
            case .refused(.approvalInvalid): return rememberVaultAccess(.notSent, record: record)
            case let .refused(code) where code.isFinalDecision:
                return rememberVaultAccess(.refused(code), record: record)
            case let .refused(code):
                await session.vaultAccessRefused(code)
                recovery.lastRefusal = code
                if code == .phoneNotRegistered, !reregistered, replayReview.allowsWrite(), case .ready = await session.prepare() {
                    reregistered = true
                    continue
                }
            case .notSent: break
            case .unknown: recovery.rememberUnknown(effect: result.effect, replay: true)
            }
            break
        }
        return rememberVaultAccessRecovery(recovery, record: record)
    }

    func declineVaultAccess(_ record: ElicitationRecord) async {
        guard canSendVaultAccessChoice(.decline, on: record), outstandingVaultAccess(for: record) == nil,
              !vaultAccessIsFinal(record) else { return }
        rememberIfMissing(record)
        await send(choiceID: VaultAccessCard.Choice.decline.rawValue, record: record)
    }

    private func canSendVaultAccessChoice(_ choice: VaultAccessCard.Choice, on record: ElicitationRecord) -> Bool {
        guard record.isVaultAccess, clients.indices.contains(record.computer), canAnswer(record),
              choice.isOffered(on: record),
              choice == .decline || (!record.inputsUnreadable && !record.inputSupplied && record.vaultAccess != nil)
        else { return false }
        return record.expiresAtMs.map { $0 > Int64(clamping: nowMillis(for: record.computer)) } ?? (choice == .decline)
    }

    private func vaultAccessIsFinal(_ record: ElicitationRecord) -> Bool {
        switch vaultAccessOutcome(for: record) {
        case .approved: true
        case let .refused(code): code.isFinalDecision
        default: false
        }
    }

    private func rememberVaultAccess(_ outcome: VaultAccessOutcome, record: ElicitationRecord) -> VaultAccessOutcome {
        if let id = record.vaultAccess?.requestID { vaultAccessAttempts[id]?.state = .finished(outcome) }
        return outcome
    }

    private func rememberVaultAccessRecovery(_ recovery: VaultAccessRecovery, record: ElicitationRecord) -> VaultAccessOutcome {
        if let id = record.vaultAccess?.requestID { vaultAccessAttempts[id]?.state = .uncertain(recovery) }
        return .couldNotConfirm(recovery.lastRefusal)
    }

    private func finishVaultAccessApproval(_ record: ElicitationRecord) async -> VaultAccessOutcome {
        let outcome = rememberVaultAccess(.approved, record: record)
        while submittingID != nil {
            await withCheckedContinuation { answerSlotWaiters.append($0) }
        }
        if let current = records[record.id], VaultAccessCard.sameCard(current, record),
           canSendVaultAccessChoice(.allow, on: current) {
            await send(choiceID: VaultAccessCard.Choice.allow.rawValue, record: current)
        }
        return outcome
    }
}

// MARK: Permission grants

extension ElicitationStore {
    /// Why a card's one signature couldn't be made, in the card's words.
    private struct CardSigningFailure: Error { let text: String }

    /// Asks the owner once, signs `input` with this phone's consent key for
    /// the card's computer, and checks the signature with the key registered
    /// there. The caller checks afterwards that the card still stands.
    ///
    /// With `ownerCheck` the signature is made under that check. The caller can
    /// use the same check for one more signature, without asking again.
    private func signCard(_ input: Data?, registration: ConfigConsentKeyRegistry.Registration, reason: String,
                          under ownerCheck: CardOwnerCheck? = nil) async throws(CardSigningFailure) -> Data {
        guard let input, let signer = configConsent.signer(for: registration),
              let key = try? signer.publicKeyX963() else { throw CardSigningFailure(text: ConfigPlanCard.keyFailed) }
        let signature: Data
        do { signature = try await (ownerCheck?.signer(signer) ?? signer).sign(input, reason: reason) }
        catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error {
                throw CardSigningFailure(text: ConfigPlanCard.cancelled)
            }
            throw CardSigningFailure(text: ConfigPlanCard.keyFailed)
        }
        guard signature.count <= 72, SecretSignature.isValid(signature, for: input, publicKey: key) else {
            throw CardSigningFailure(text: ConfigPlanCard.keyFailed)
        }
        return signature
    }

    /// Approves a card with one permission or several, with one signature.
    /// `choice` is the one that the person has made on a card with a choice of
    /// how long. It's settled with the tap, whatever the page shows later.
    ///
    /// Only the registered consent key for the computer that filed the card
    /// can sign. Do not repair a registration as a side effect of a tap.
    func approveGrant(_ tapped: ElicitationRecord, choice: String = PermissionCard.approve) async {
        await answerGrant(tapped, choice: choice)
    }

    func declineGrant(_ tapped: ElicitationRecord) async {
        await answerGrant(tapped, choice: nil)
    }

    /// A list refresh can arrive between the tap and the answer task's
    /// first turn. Use the latest copy only if the caller's wait alone changed.
    func currentGrant(for tapped: ElicitationRecord) -> ElicitationRecord? {
        guard tapped.isGrantCard, let current = records[tapped.id],
              current.hasSameTerms(as: tapped), canAnswer(current) else { return nil }
        return current
    }

    private func answerGrant(_ tapped: ElicitationRecord, choice: String?) async {
        let approving = choice != nil
        guard !Task.isCancelled, !answeringGrantIDs.contains(tapped.id),
              approving ? signingGrantID == nil : signingGrantID != tapped.id,
              let shown = currentGrant(for: tapped), clients.indices.contains(shown.computer) else { return }

        // A no to one request, or to a card this phone can't read, goes out as it is.
        if !approving, shown.permissionCard.map({ $0.permissions.count <= 1 }) ?? true {
            guard shown.soleOrdinaryOption(effect: .decline)?.id == GrantAnswer.decline.choiceID,
                  Int64(clamping: nowMillis(for: shown.computer)) < (shown.expiresAtMs ?? .max) else { return }
            answeringGrantIDs.insert(shown.id)
            defer { answeringGrantIDs.remove(shown.id) }
            await send(choiceID: GrantAnswer.decline.choiceID, record: shown, feedback: true, grant: .decline)
            return
        }

        guard let card = openGrant(shown, choice: choice)?.permissionCard else { return }
        let registration: ConfigConsentKeyRegistry.Registration?
        let authorization: (@Sendable () -> Bool)?
        if approving {
            let client = clients[shown.computer]
            guard let computerID = client.computerID,
                  let original = configPlanRegistration(shown),
                  let validity = configConsent.validity(for: original, computerID: computerID),
                  let snapshot = client as? any GrantBatchSessionSnapshot,
                  snapshot.presenceSessionSerial() == original.session else { return }
            registration = original
            authorization = { snapshot.presenceSessionSerial() == original.session && validity.isValid }
            signingGrantID = shown.id
        } else {
            registration = nil
            authorization = nil
        }

        answeringGrantIDs.insert(shown.id)
        failure = nil
        // The delivery cutoff is inclusive. The permission and review cutoffs
        // are exclusive. All three must hold even while waiting to connect.
        let check = dispatchCheck(for: shown, additionalExpiry: choice.map(card.cutoffMs), authorization: authorization)
        defer {
            if approving { signingGrantID = nil }
            answeringGrantIDs.remove(shown.id)
            releaseDispatchCheck(check, for: shown.id)
        }

        func current() -> ElicitationRecord? { openGrant(shown, choice: choice, check: check) }
        func registrationIsCurrent() async -> Bool {
            guard current() != nil else { return false }
            if let registration {
                guard await currentConfigPlanRegistration(shown, refreshing: false) == registration else { return false }
            }
            return current() != nil
        }
        func reread() async -> Bool {
            guard current() != nil,
                  let fresh = await readCardAfterReview(shown.elicitationID, computer: shown.computer),
                  shown.keepsGrantReviewOpen(with: fresh) else { return false }
            return await registrationIsCurrent()
        }
        func failed(_ text: String) {
            guard !Task.isCancelled, records[shown.id]?.round == shown.round else { return }
            failure = ElicitationFailure(cardKey: shown.id, text: text)
        }
        func reviewFailed() {
            if let latest = records[shown.id], !shown.keepsGrantReviewOpen(with: latest) {
                failed(ConfigPlanCard.changed)
            } else {
                failed(String(localized: .Elicitations.requestUnconfirmed))
            }
        }

        guard await registrationIsCurrent(), await reread(), let seen = current() else { return reviewFailed() }
        guard let registration, let choice else {
            await send(choiceID: GrantAnswer.decline.choiceID, record: seen, feedback: true, review: check, grant: .decline)
            return
        }

        let fingerprint = registration.keyFingerprint
        // Made before the owner is asked, from the card that is on the screen.
        let madeAtMs = Int64(clamping: nowMillis(for: seen.computer))
        guard let toSign = grantBytes(of: seen, choice: choice, key: fingerprint, madeAtMs: madeAtMs)
        else { return failed(ConfigPlanCard.keyFailed) }
        let signature: Data
        do {
            signature = try await signCard(toSign.bytes, registration: registration, reason: GrantCheckReason.permissions(card))
        } catch { return current() == nil ? reviewFailed() : failed(error.text) }
        guard await registrationIsCurrent(), await reread(), let current = current() else { return reviewFailed() }
        guard let key = try? configConsent.signer(for: registration)?.publicKeyX963(),
              let approval = GrantAnswer.Approval(choice, toSign, madeAtMs: madeAtMs, signer: fingerprint,
                                                    signature: signature, publicKey: key)
        else { return failed(ConfigPlanCard.keyFailed) }
        guard signs(approval, current) else { return reviewFailed() }
        await send(choiceID: choice, record: current, feedback: true, review: check, grant: .approve(approval))
    }

    /// The card as it is now, if it still asks what the person has seen on
    /// `shown` and can still be answered so. Without a `choice` it's declined.
    private func openGrant(_ shown: ElicitationRecord, choice: String?,
                           check: ElicitationDispatchCheck? = nil) -> ElicitationRecord? {
        guard !Task.isCancelled, clients.indices.contains(shown.computer),
              let latest = records[shown.id], shown.keepsGrantReviewOpen(with: latest), canAnswer(latest),
              check?.allowsWrite() != false, let card = latest.permissionCard else { return nil }
        let now = Int64(clamping: nowMillis(for: latest.computer))
        guard now < (latest.expiresAtMs ?? .max) else { return nil }
        guard let choice else { return latest }
        guard namesOwnVault(card, on: latest.computer), !card.signsList || latest.signatureList, card.timeState(choice, nowMs: now) == .open else { return nil }
        return latest
    }

    /// Whether a card asks only for the vault of the computer that it came from. A paired computer that somebody took
    /// over could name another one's vault, and would get a signature that opens a secret there. No vault files a card
    /// for another one, so nothing on such a card can be allowed.
    func namesOwnVault(_ card: PermissionCard, on computer: Int) -> Bool {
        card.vaults.allSatisfy { secretVaultMembers.computer(named: $0) == computer }
    }

    private func grantBytes(of record: ElicitationRecord, choice: String, key: String, madeAtMs: Int64) -> ToSign? {
        record.permissionCard?.prepare(choice, key: key, nowMs: madeAtMs, clock: servesTime(record.computer) ? .computer : .phone)
    }

    /// Whether this card still asks for exactly what was signed and can still
    /// be allowed. The bytes are made again for the time of the signature,
    /// because some of them hold it and the check on the person takes a while.
    /// Whether that is still in time, `openGrant` says by the time now.
    private func signs(_ approval: GrantAnswer.Approval, _ record: ElicitationRecord) -> Bool {
        grantBytes(of: record, choice: approval.choice, key: approval.signer, madeAtMs: approval.madeAtMs)?.bytes == approval.signed
            && openGrant(record, choice: approval.choice) != nil
    }
}

// MARK: Flow install grants

extension ElicitationStore {
    /// The machine id of the computer `record` was read from, read from
    /// `ComputerMachineIDs` now rather than kept. The id is that computer's
    /// own claim in its authenticated hello, so it binds a flow install
    /// card's vault grants to the computer the card is shown for: every grant
    /// must be held on that machine and list it among its computers. Nil
    /// when the phone doesn't know it, which leaves such a card unreadable.
    func filingMachineID(_ record: ElicitationRecord) -> String? {
        guard clients.indices.contains(record.computer), let computerID = clients[record.computer].computerID
        else { return nil }
        return machineIDs()[computerID]
    }

    /// A flow install card's body when its entries are the vault's grants
    /// (`FlowSecretsCard.grantsBody`), or nil when it can't be read.
    func flowInstallGrants(_ record: ElicitationRecord) -> FlowGrantsCardBody? {
        guard clients.indices.contains(record.computer) else { return nil }
        return FlowSecretsCard.grantsBody(record, filingMachineID: filingMachineID(record),
                                         filingMemberID: clients[record.computer].vaultMemberID)
    }

    private func flowInstallAnswerFeatures(_ record: ElicitationRecord) -> [String] {
        if let wire = record.flowSecrets, wire.carriesFleetStatements {
            return wire.carriesGrants ? FlowInstallGrantsAnswer.fleetMixedFeatures : FlowInstallGrantsAnswer.fleetEntryFeatures
        }
        let hasStatement = record.flowSecrets?.entries?.contains { $0.statementB64URL != nil } == true
        return hasStatement ? FlowInstallGrantsAnswer.mixedFeatures : FlowInstallGrantsAnswer.features
    }

    /// Approves a flow install card whose entries are the vault's grants.
    ///
    /// The owner is asked once and this phone's consent key for the computer
    /// that filed the card signs once: the card's only grant as a single grant
    /// card is signed, or one list (`SignatureList`) of every grant and of one
    /// vault envelope for all connections. The vault must grant every
    /// connection before the card is answered with that same signature in one
    /// tracked `consent.answer`. A card with only connections has no grant to
    /// sign: the vault approves each, and the answer carries no signature.
    ///
    /// The card is read again before the signature and before each send, and a
    /// card that no longer shows exactly the same grants stops the approval
    /// with nothing sent. A signed list whose vault answer was lost, or whose
    /// card isn't answered yet, is finished with the same bytes and without
    /// asking the owner again.
    func approveFlowInstallGrants(_ tapped: ElicitationRecord) async {
        guard signingGrantID == nil, !Task.isCancelled, clients.indices.contains(tapped.computer),
              let shown = records[tapped.id], shown.hasSameTerms(as: tapped), canAnswer(shown),
              let body = flowInstallGrants(shown), let allow = shown.soleOrdinaryOption(effect: .grant)
        else { return }
        let client = clients[shown.computer]
        guard let computerID = client.computerID,
              let registration = configPlanRegistration(shown),
              let validity = configConsent.validity(for: registration, computerID: computerID),
              let snapshot = client as? any GrantBatchSessionSnapshot,
              snapshot.presenceSessionSerial() == registration.session else { return }
        let authorization: @Sendable () -> Bool = {
            snapshot.presenceSessionSerial() == registration.session && validity.isValid
        }
        signingGrantID = shown.id
        failure = nil
        let check = dispatchCheck(for: shown, additionalExpiry: FlowSecretsCard.grantsDeadline(body),
                                  authorization: authorization)
        var grantedConnection = false
        defer {
            signingGrantID = nil
            releaseDispatchCheck(check, for: shown.id)
        }

        func current() -> ElicitationRecord? {
            guard !Task.isCancelled, check.allowsWrite(), let latest = records[shown.id], canAnswer(latest),
                  flowGrantsStillShown(shown, as: latest, body: body) else { return nil }
            let now = Int64(clamping: nowMillis(for: latest.computer))
            guard FlowSecretsCard.grantsAllowBlocker(latest, body: body, nowMillis: now) == nil,
                  body.items.allSatisfy({ $0.permission.record.issuedAtMs - 300_000 <= now }) else { return nil }
            return latest
        }
        func registrationIsCurrent() async -> Bool {
            guard current() != nil,
                  await currentConfigPlanRegistration(shown, refreshing: false) == registration else { return false }
            return current() != nil
        }
        func reread() async -> Bool {
            guard current() != nil,
                  let fresh = await readCardAfterReview(shown.elicitationID, computer: shown.computer),
                  flowGrantsStillShown(shown, as: fresh, body: body) else { return false }
            return await registrationIsCurrent()
        }
        func failed(_ text: String) {
            guard !Task.isCancelled, records[shown.id]?.round == shown.round else { return }
            failure = ElicitationFailure(cardKey: shown.id, text: text)
        }
        func reviewFailed() {
            if let latest = records[shown.id], !flowGrantsStillShown(shown, as: latest, body: body) {
                failed(ConfigPlanCard.changed)
            } else if grantedConnection {
                failed(FlowSecretsCard.unconfirmedAnswerLine)
            } else {
                failed(String(localized: .Elicitations.requestUnconfirmed))
            }
        }

        guard await registrationIsCurrent(), await reread() else { return reviewFailed() }
        let fingerprint = registration.keyFingerprint
        let requests = body.connections.map(\.request)
        var signature: GrantAnswerSignature?
        var envelope: Data?
        if body.items.isEmpty {
            let ownerCheck = CardOwnerCheck(reason: GrantCheckReason.automation(body))
            defer { ownerCheck.end() }
            let session = secretSession(forComputer: shown.computer)
            guard journaledSecretApproval(for: shown) == nil else {
                return failed(FlowSecretsCard.unconfirmedAnswerLine)
            }
            for connection in body.connections {
                guard current() != nil, let mode = await session.freshFlowConnectionMode(),
                      body.connections.allSatisfy({ mode.agrees(with: $0.statement) }) else {
                    return failed(FlowSecretsCard.unconfirmedAnswerLine)
                }
                guard current() != nil else { return reviewFailed() }
                let outcome = await session.approveFlowConnection(
                    connection.request, mode: mode, cardRef: shown.elicitationID, cardComputerKey: computerID,
                    round: shown.round, stillCurrent: { check.allowsWrite() }, ownerCheck: ownerCheck,
                    key: { @MainActor in await self.fleetApprovalKey(forComputer: shown.computer) })
                switch outcome {
                case let .answered(_, results):
                    guard let result = results.first else { return failed(FlowSecretsCard.unconfirmedAnswerLine) }
                    if case let .refused(code, refusal) = result.outcome {
                        return failed(FlowSecretsCard.connectionRefusalLine(code: code, refusal: refusal))
                    }
                    guard result.isGranted else { return failed(FlowSecretsCard.unconfirmedAnswerLine) }
                    grantedConnection = true
                case let .refused(refusal):
                    return failed(FlowSecretsCard.connectionRefusalLine(code: refusal.code, refusal: refusal))
                case .cancelled: return failed(FlowSecretsCard.cancelledLine)
                case let .cannotSign(state): return failed(state.sentence)
                case .notSent, .unconfirmed: return failed(FlowSecretsCard.unconfirmedAnswerLine)
                }
            }
        } else if body.connections.isEmpty {
            let list = body.signatureList(envelope: nil)
            let permission = body.items[0].permission
            guard list != nil || body.items.count == 1 else { return failed(ConfigPlanCard.keyFailed) }
            let der: Data
            do {
                der = try await signCard(list.map { $0.text(fingerprint: fingerprint) } ?? SignatureList.text(only: permission.served.record, fingerprint: fingerprint),
                                         registration: registration, reason: GrantCheckReason.automation(body))
            } catch { return current() == nil ? reviewFailed() : failed(error.text) }
            guard await registrationIsCurrent() else { return reviewFailed() }
            signature = list.map { .list($0, signer: fingerprint, der: der) } ?? .record(permission, signer: fingerprint, der: der)
        } else {
            let session = secretSession(forComputer: shown.computer)
            let model = flowSecretsModel(for: shown)
            let signed: SecretApproval.Signed
            if let held = model.listApproval {
                guard listStillVerifies(held.signed, on: shown, body: body, registration: registration) else {
                    forgetListApproval(of: shown)
                    return failed(ConfigPlanCard.changed)
                }
                signed = held.signed
            } else {
                guard let mode = await session.freshFlowConnectionMode() else {
                    return failed(FlowSecretsCard.unconfirmedAnswerLine)
                }
                // Only a vault that shares its permissions between computers
                // knows the key the list is signed with.
                guard mode == .fleet else { return failed(FlowSecretsCard.unsupportedAnswerLine) }
                guard current() != nil else { return reviewFailed() }
                guard let bytes = try? await session.flowEnvelope(requests, deviceFingerprint: fingerprint),
                      let list = body.signatureList(envelope: bytes) else { return failed(ConfigPlanCard.keyFailed) }
                do {
                    signed = .init(envelope: bytes, signature: try await signCard(
                        list.text(fingerprint: fingerprint), registration: registration, reason: GrantCheckReason.automation(body)))
                } catch { return current() == nil ? reviewFailed() : failed(error.text) }
                guard await registrationIsCurrent(), await reread() else { return reviewFailed() }
            }
            guard let list = body.signatureList(envelope: signed.envelope) else { return failed(ConfigPlanCard.keyFailed) }
            if model.listApproval?.isGranted != true {
                let outcome = await session.approveFlowList(
                    signed, list: list, requests: requests, cardID: shown.elicitationID, cardComputerKey: computerID,
                    round: shown.round, stillCurrent: { check.allowsWrite() })
                switch outcome {
                case let .answered(_, results):
                    guard results.allSatisfy(\.isGranted) else {
                        forgetListApproval(of: shown)
                        return failed(FlowSecretsCard.listRefusalLine(results))
                    }
                    model.listApproval = .init(signed: signed, isGranted: true)
                    _ = session.keepGranted(results, envelope: signed.envelope, listSignature: signed.signature,
                                            cardID: shown.elicitationID, cardComputerKey: computerID, round: shown.round)
                case let .refused(refusal):
                    forgetListApproval(of: shown)
                    return failed(FlowSecretsCard.connectionRefusalLine(code: refusal.code, refusal: refusal))
                case .unconfirmed:
                    model.listApproval = .init(signed: signed)
                    return failed(FlowSecretsCard.unconfirmedAnswerLine)
                case .cancelled, .cannotSign, .notSent:
                    // Nothing left the phone this time. An earlier send of the
                    // same bytes, if there was one, is still open.
                    return current() == nil ? reviewFailed() : failed(FlowSecretsCard.unconfirmedAnswerLine)
                }
            }
            grantedConnection = true
            envelope = signed.envelope
            signature = .list(list, signer: fingerprint, der: signed.signature)
        }
        guard await reread(), let latest = current() else { return reviewFailed() }
        await send(choiceID: allow.id, record: latest, feedback: true, review: check,
                   flowGrants: FlowInstallGrantsAnswer(choiceID: allow.id, signature: signature,
                       connections: requests, envelope: envelope))
        if envelope != nil, !isPendingHere(shown) { forgetListApproval(of: shown) }
    }

    /// Whether a kept signature is this phone's own over exactly what the card
    /// shows now. The list is made again from the card's records, so any other
    /// card, key or connection fails here.
    private func listStillVerifies(_ signed: SecretApproval.Signed, on record: ElicitationRecord, body: FlowGrantsCardBody,
                                   registration: ConfigConsentKeyRegistry.Registration) -> Bool {
        guard SecretApprovalBinding(record, envelope: signed.envelope)?.covers(body.connections.map(\.request)) == true,
              let input = body.signatureList(envelope: signed.envelope)?.text(fingerprint: registration.keyFingerprint),
              let key = try? configConsent.signer(for: registration)?.publicKeyX963() else { return false }
        return SecretSignature.isValid(signed.signature, for: input, publicKey: key)
    }

    /// Whether `latest` still shows what the person saw on `shown`: pending
    /// on the same computer, in the same round, with the same expiry and
    /// Approve choice, exactly the same grants, and the same word on whether
    /// its computer takes one signature for them all.
    private func flowGrantsStillShown(_ shown: ElicitationRecord, as latest: ElicitationRecord,
                                      body: FlowGrantsCardBody) -> Bool {
        latest.isPending && latest.computer == shown.computer
            && latest.round == shown.round && latest.expiresAtMs == shown.expiresAtMs
            && latest.soleOrdinaryOption(effect: .grant) == shown.soleOrdinaryOption(effect: .grant)
            && latest.signatureList == shown.signatureList && flowInstallGrants(latest) == body
    }
}

// MARK: Settings changes

extension ElicitationStore {
    /// This phone's state for one `config_plan` card, made fresh for each
    /// round the card is in.
    func configPlanModel(for record: ElicitationRecord) -> ConfigPlanCardModel {
        let record = records[record.id] ?? record
        if let model = configPlanModels[record.id], model.round == record.round { return model }
        let model = ConfigPlanCardModel(round: record.round)
        configPlanModels[record.id] = model
        return model
    }

    /// This phone's consent key registration on the computer that served
    /// `record`, as kept for drawing the card. Approve signs only with
    /// `currentConfigPlanRegistration`, which also checks the session.
    func configPlanRegistration(_ record: ElicitationRecord) -> ConfigConsentKeyRegistry.Registration? {
        guard clients.indices.contains(record.computer) else { return nil }
        return configConsent.registration(computerID: clients[record.computer].computerID)
    }

    /// The registration to sign with for `record`: read over the session that
    /// is live now on the computer that served the card. When none is kept
    /// for that session (the keychain was locked when it started, say), the
    /// status is read again first.
    /// With `refreshing` false the status is never read: the answer is
    /// nil unless the kept registration is still the live session's.
    func currentConfigPlanRegistration(_ record: ElicitationRecord,
                                       refreshing: Bool = true) async -> ConfigConsentKeyRegistry.Registration? {
        guard clients.indices.contains(record.computer), let computerID = clients[record.computer].computerID
        else { return nil }
        let client = clients[record.computer]
        if let current = await configConsent.current(computerID: computerID, client: client) { return current }
        guard refreshing else { return nil }
        await configConsent.sessionReady(computerID: computerID, client: client)
        return await configConsent.current(computerID: computerID, client: client)
    }

    /// One without an end waits until somebody answers it.
    func configPlanExpired(_ record: ElicitationRecord) -> Bool {
        guard let expiry = record.expiresAtMs else { return false }
        return Int64(clamping: nowMillis(for: record.computer)) >= expiry
    }

    /// Reads the card fresh from the computer that served it, and returns it
    /// only while it is still the card the person was shown: pending and
    /// answerable here, in the same round, with the same plan in full (the
    /// digest, the base revision and every change as drawn), and a plan the
    /// phone can still show in full. A failed read returns nil, never the copy
    /// already held; a card the computer no longer has is closed here.
    func currentConfigPlan(_ shown: ConfigPlanCard.Binding, plan: ConfigPlanCard.Plan,
                           computer: Int) async -> ElicitationRecord? {
        guard let fresh = await readCardAfterReview(shown.elicitationID, computer: computer) else { return nil }
        guard ConfigPlanCard.binding(fresh) == shown, fresh.configPlan == plan, ConfigPlanCard.isFullyShown(plan),
              fresh.isPending, !fresh.inputsUnreadable, canAnswer(fresh), !configPlanExpired(fresh) else { return nil }
        return fresh
    }

    /// Whether `option` is the decline a `config_plan` card offers: the
    /// `decline` id, served with a decline effect, among the card's options.
    /// It is the only option sent without a signed statement.
    static func isConfigPlanDecline(_ option: ElicitationRecord.Option, on record: ElicitationRecord) -> Bool {
        option.id == ConfigPlanCard.declineChoice && option.effect.isDecline
            && record.options.contains { $0.id == option.id && $0.effect.isDecline }
    }

    /// Sends the person's approval of `record` with its signed statement.
    /// Sent tracked: a reply lost on the way back is settled from the
    /// transport's recorded outcome and then by reading the card
    /// (`settleLostAnswer`), never by sending it again.
    func answerConfigPlan(_ record: ElicitationRecord, signed: ConfigConsentSignedAnswer) async {
        guard record.isConfigPlan, !record.inputsUnreadable, canAnswer(record), record.option(id: ConfigPlanCard.approveChoice) != nil
        else { return }
        rememberIfMissing(record)
        await send(choiceID: ConfigPlanCard.approveChoice, record: record, signed: signed, feedback: true)
    }

    /// Declines `record`. A decline carries no signature, so it needs no
    /// Face ID.
    func declineConfigPlan(_ record: ElicitationRecord) async {
        guard record.isConfigPlan, canAnswer(record), configPlanModel(for: record).offersDecline,
              let decline = record.option(id: ConfigPlanCard.declineChoice), Self.isConfigPlanDecline(decline, on: record)
        else { return }
        rememberIfMissing(record)
        await send(choiceID: decline.id, record: record, feedback: true)
    }
}
