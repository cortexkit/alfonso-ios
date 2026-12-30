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
    private(set) var pending: [ElicitationRecord] = [] {
        didSet { if pending != oldValue { handIn() } }
    }
    /// Rows the last successful read could not decode.
    private(set) var unreadable: [UnreadableElicitationRow] = [] {
        didSet { if unreadable != oldValue { handIn() } }
    }
    /// Whether the list has been read successfully at least once. Until then an
    /// empty list means "not known yet", not "nothing pending".
    private(set) var everLoaded = false
    /// The freshest copy of every record seen this session, pending or settled,
    /// so a card opened after its record settled shows how it ended. Keyed by
    /// `ElicitationRecord.id`, as are every set and map below.
    private(set) var records: [String: ElicitationRecord] = [:]
    /// The record whose answer is on the wire, if any. One at a time, as asks.
    private(set) var submittingID: String?
    /// Records that left the pending list without this device answering them.
    private(set) var settledElsewhereIDs = Set<String>()
    /// Cards another card said it took the place of (`ElicitationRecord.replaces`).
    /// Their computer withdrew them before it opened the newer card, so a copy
    /// that still says pending is old, however late it arrives.
    @ObservationIgnored private var replacedIDs = Set<String>()
    @ObservationIgnored private var dispatchChecks: [String: ElicitationDispatchCheck] = [:]
    @ObservationIgnored private var recoveryReplayFences: [String: (record: ElicitationRecord, fence: RecoveryPasskeyReplayFence)] = [:]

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
    /// By card key, cards whose answer buttons stay off until a read that
    /// started after `since` returns the card readable.
    private var awaitingFresh: [String: FreshWait] = [:]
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
    /// The common list of all computers, where the cards count for their Fonsos.
    @ObservationIgnored private let joined: JoinedLists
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

    /// Makes the vault session used by the shared approval page and by recovery passkey requests.
    @ObservationIgnored private let makeSecretSession: @MainActor (any ManagementClient) -> SecretVaultSession
    /// One vault session per computer, made on a card's first Allow, so the
    /// phone registers its keys once per computer rather than once per card.
    @ObservationIgnored private var secretSessions: [Int: SecretVaultSession] = [:]
    /// This phone's consent key registration on each computer, which a
    /// settings-change approval signs with.
    let configConsent: ConfigConsentKeyRegistry
    /// Current machine IDs name paired computers when `ApprovalDesk` opens a request.
    @ObservationIgnored private let machineIDs: @MainActor () -> [String: String]
    /// The app's vault session uses this phone's keys and pairing fingerprint.
    static func deviceSecretSession(_ client: any ManagementClient) -> SecretVaultSession {
        deviceSecretSession(client, in: AppStores.current)
    }

    private static func deviceSecretSession(_ client: any ManagementClient, in stores: AppStores) -> SecretVaultSession {
        let canUsePhoneKeys = stores.canUsePhoneKeys
        return SecretVaultSession(
            client: client, keyStore: canUsePhoneKeys ? .device : nil,
            deviceFingerprint: { [keychain = stores.keychain] in
                guard canUsePhoneKeys else { return nil }
                return await SecretVaultSession.thisPhoneFingerprint(in: keychain)
            },
            pairedComputers: { PairedComputerList.load(preferences: stores.sharedPreferences) })
    }

    convenience init(client: any ManagementClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(clients: [client], now: now)
    }

    /// `clients` holds every paired computer's client, and at least one.
    /// `noticeReadGap` is the shortest time between two reads that card
    /// notices start on one computer. It defaults to the regular poll's
    /// interval (`NoticeReadPacer`).
    init(clients: [any ManagementClient], joined: JoinedLists? = nil,
         now: @escaping @Sendable () -> Date = { Date() },
         dispatchNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         noticeReadGap: Duration = PollCadence.active,
         makeSecretSession: (@MainActor (any ManagementClient) -> SecretVaultSession)? = nil,
         configConsent: ConfigConsentKeyRegistry = .shared,
         machineIDs: @escaping @MainActor () -> [String: String] = { ComputerMachineIDs.load() }) {
        precondition(!clients.isEmpty, "the card store needs a computer to read")
        let stores = AppStores.current
        self.stores = stores
        self.configConsent = configConsent
        self.machineIDs = machineIDs
        noticeReads = NoticeReadPacer(gap: noticeReadGap)
        self.clients = clients
        self.joined = joined ?? JoinedLists(clients: clients)
        self.now = now
        self.dispatchNow = dispatchNow
        servedClocks = clients.map { _ in ServedClock(steadyNow: dispatchNow) }
        self.makeSecretSession = makeSecretSession ?? { Self.deviceSecretSession($0, in: stores) }
        listReads = ComputerReadBatch(count: clients.count, now: now, sleep: readSleep)
    }

    // MARK: The open request

    @ObservationIgnored private var openedDesk: ApprovalDesk?
    @ObservationIgnored private let stores: AppStores
    /// The names of the computers where no pairing gives them, as in a fixture.
    @ObservationIgnored var fixtureComputerNames: [String] = []
    @ObservationIgnored var creatures: AgentCreatureDirectory?

    /// The page of a request. Its rules are shared with the other apps (`ApprovalDriver`), and this store only tells it what the lists bring.
    var desk: ApprovalDesk {
        if let openedDesk { return openedDesk }
        let computers = clients.indices.map { index in
            ApprovalDesk.Computer(id: deskComputer(index), client: clients[index], clock: servedClocks[index]) { [weak self] in
                self?.secretSession(forComputer: index)
            }
        }
        let canUsePhoneKeys = stores.canUsePhoneKeys
        let desk = ApprovalDesk(computers: computers, registry: configConsent, names: { [weak self] in self?.deskNames() ?? .init() }, date: now,
                                kept: stores.vaultAnswers, recoveryKeys: stores.recoveryKeys, canCheckOwner: canUsePhoneKeys,
                                fingerprint: { [keychain = stores.keychain] in
                                    guard canUsePhoneKeys else { return nil }
                                    return await SecretVaultSession.thisPhoneFingerprint(in: keychain)
                                })
        desk.onSettled = { [weak self] in self?.settledOnPage($0) }
        desk.onUnnamed = { [weak self] in self?.readNames(of: $0) }
        openedDesk = desk
        return desk
    }

    /// The clock of that computer, by its key.
    func clock(of computer: String) -> ServedClock? { clients.indices.first { deskComputer($0) == computer }.map { servedClocks[$0] } }

    /// The key of the computer, or its place for one without a key.
    private func deskComputer(_ index: Int) -> String { clients[index].computerID ?? "computer-\(index)" }

    func deskRequest(for record: ElicitationRecord) -> ApprovalDesk.Request { .init(computer: deskComputer(record.computer), id: record.elicitationID) }

    func glanceFacts(computerNames: [String], directory: AgentCreatureDirectory) -> [Int: ApprovalGlance.Facts] {
        let names = deskNames(computerNames: computerNames, directory: directory)
        let keys = clients.indices.map(deskComputer)
        let vaultIDs = Dictionary(zip(keys, clients).compactMap { key, client in client.vaultMemberID.map { (key, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        let app = ApprovalDesk.appWords(names, vaultIDs: vaultIDs, computerKeys: keys)
        return Dictionary(uniqueKeysWithValues: keys.enumerated().map { index, key in
            let rules = ApprovalDesk.ruleNames(for: key, names: names, vaultIDs: vaultIDs, computerKeys: keys)
            return (index, ApprovalGlance.Facts(names: rules, app: app))
        })
    }

    private func deskNames(computerNames: [String]? = nil, directory: AgentCreatureDirectory? = nil) -> ApprovalDesk.Names {
        let shown = computerNames ?? displayComputerNames(fixtureNames: fixtureComputerNames), machines = machineIDs()
        var names = ApprovalDesk.Names(fonsos: (directory ?? creatures ?? .shared).namesByAgentID)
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
            defer { self.joined.wasRead(.approvals, of: computer) }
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
        handIn()
    }

    /// Tells the common list which cards wait for the person.
    private func handIn() {
        let cards = Dictionary(grouping: pending, by: \.computer), damaged = Dictionary(grouping: unreadable, by: \.computer)
        var answers: [(computer: Int, part: OneList.Said.Part)] = []
        for index in clients.indices where computerPages[index] != nil {
            var rows = (cards[index] ?? []).map(OneList.Approval.init)
            rows += (damaged[index] ?? []).map(OneList.Approval.init)
            answers.append((index, .approvals(rows)))
        }
        joined.hears(answers)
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

    /// Whether one read's copy of a card, started at `began`, may be applied.
    ///
    /// A settlement wins over a pending copy of its round. A newer round
    /// wins over a known earlier round, but not a subsequent omission.
    private func acceptObservation(_ record: ElicitationRecord, began: UInt64) -> Bool {
        let key = record.id
        let held = records[key]
        guard record.round >= (held?.round ?? 0) else { return false }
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
        if let wait = awaitingFresh[key], began > wait.since {
            awaitingFresh[key] = nil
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
    private func read(_ elicitationID: String, computer: Int) async throws -> ElicitationRecord? {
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
        guard acceptObservation(record, began: began) else { throw CardReadError.superseded }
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
        if answerIsInFlight(id) { return .settling }
        return localOutcomes[id] ?? .none
    }

    /// Whether this device answered, or is answering, the record. Such a settle
    /// is never reported back to the reader as news from elsewhere.
    func isLocallySettled(_ id: String) -> Bool {
        answerIsInFlight(id) || localOutcomes[id] != nil
    }

    private func answerIsInFlight(_ id: String) -> Bool {
        settlingIDs.contains(id)
    }

    private func restoreFreshPending(_ id: String) {
        // A merge can hide the row during a send even if its own computer
        // never re-listed it. Restore the current round unless withdrawn.
        guard !answerIsInFlight(id) else { return }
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

    /// Whether the card may still be answered from this device: not while it
    /// waits for a readable copy (`isAwaitingFreshCard`).
    func canAnswer(_ record: ElicitationRecord) -> Bool {
        let current = records[record.id] ?? record
        guard current.hasSameTerms(as: record), awaitingFresh[record.id] == nil else { return false }
        return current.isPending && submittingID == nil && !isLocallySettled(record.id)
            && !settledElsewhereIDs.contains(record.id)
    }

    /// Updates the list after the recovery passkey request settles.
    private func answerSettled(_ outcome: ElicitationAnswerOutcome, record: ElicitationRecord) async {
        let id = record.id
        guard (records[id]?.round ?? record.round) == record.round else { return }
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

    // MARK: Vault sessions and recovery passkeys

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
            if termsChanged { invalidateCardInput(record.id) }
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
        localOutcomes[id] = nil
        settlingIDs.remove(id)
        settledElsewhereIDs.remove(id)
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

private extension OneList.Approval {
    init(_ card: ElicitationRecord) {
        self.init(id: card.elicitationID, round: Int64(clamping: card.round), fonso: card.subject.headAgentID,
                  stops: card.blockUntilMs != nil, readable: true, counts: true)
    }

    init(_ card: UnreadableElicitationRow) {
        self.init(id: card.id, round: nil, fonso: card.headAgentID, stops: false, readable: false, counts: true)
    }
}
