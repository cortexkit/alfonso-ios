import Foundation
import Observation

enum FolderApprovalAction: Equatable, Sendable {
    case approve(FolderApprovalTarget)
    case approved
    case unavailable
    case unverified
    case pending
    case blocked
}

/// One visit's displayed inventory and offers. The coordinator owns attempts
/// once a call can leave the visit, including when the page is dismissed.
@MainActor @Observable
final class FolderApprovalModel {
    typealias OfferCheck = @Sendable (any ManagementClient, FedOperation) async -> Bool
    typealias SessionSerial = @Sendable () -> UInt64?

    struct Choice {
        fileprivate let visit: UUID
        fileprivate let revision: UInt64
        fileprivate let target: FolderApprovalTarget
        fileprivate let path: FolderApprovalPath
    }

    enum ReadState: Equatable, Sendable {
        case idle
        case reading
        case loaded
        case unreadable
    }

    static let unavailableMessage = String(localized: .FolderApprovals.foldersApprovalUnavailable)
    static let unreadableMessage = String(localized: .FolderApprovals.projectFoldersNotRead)
    static let emptyMessage = String(localized: .FolderApprovals.foldersNone)
    static let waitingMessage = String(localized: .FolderApprovals.foldersWaiting)

    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let offerCheck: OfferCheck
    @ObservationIgnored private let sessionSerial: SessionSerial?
    @ObservationIgnored private let binding: CatalogReviewStore.Binding?
    @ObservationIgnored private let coordinator: FolderApprovalCoordinator?
    @ObservationIgnored private let visitID = UUID()
    @ObservationIgnored private var visit = CatalogReviewLifetime()
    @ObservationIgnored private var catalogStart: Task<Bool, Never>?
    @ObservationIgnored private var catalogWatch: Task<Void, Never>?
    @ObservationIgnored private var readWatch: Task<Void, Never>?
    @ObservationIgnored private var recoveryRefresh: Task<Void, Never>?
    @ObservationIgnored private var catalogRevision: UInt64 = 0
    @ObservationIgnored private var offerSerial: UInt64?
    @ObservationIgnored private var permits: [UUID: FolderApprovalCoordinator.Attempt] = [:]
    @ObservationIgnored private var noticeOwner: UUID?
    @ObservationIgnored private var readGeneration: UInt64 = 0
    @ObservationIgnored private var startedReadRevision: UInt64?
    /// The read generation of the refresh still in flight, if any.
    @ObservationIgnored private var activeLoad: UInt64?
    private var selectionRevision: UInt64 = 0
    private var displayedReadRevision: UInt64 = 0
    private var presented = true
    private(set) var scope: FolderApprovalScope?
    private(set) var computerLabel: String
    private(set) var notice: FolderApprovalCoordinator.Notice?
    private(set) var state: ReadState = .idle
    private(set) var inventory: FolderApprovalInventory?
    private(set) var offered: Set<FedOperation> = []
    /// Results of this binding's attempts that settled while no page listed
    /// them, handed to this visit once by the coordinator.
    private var claimedResults: [FolderApprovalCoordinator.Status] = []

    init(client: any ManagementClient, offerCheck: OfferCheck? = nil) {
        self.client = client
        self.offerCheck = offerCheck ?? Self.productionOffer
        binding = nil
        coordinator = nil
        sessionSerial = nil
        scope = .computer
        computerLabel = ""
    }

    init(binding: CatalogReviewStore.Binding, coordinator: FolderApprovalCoordinator,
         computerLabel: String, scope: FolderApprovalScope? = .computer,
         offerCheck: OfferCheck? = nil, sessionSerial: SessionSerial? = nil) {
        client = binding.client
        self.binding = binding
        self.coordinator = coordinator
        self.computerLabel = computerLabel
        self.scope = scope
        self.offerCheck = offerCheck ?? Self.productionOffer
        if let fed = binding.client as? FedManagementClient {
            self.sessionSerial = { fed.presenceSessionSerial() }
        } else {
            self.sessionSerial = sessionSerial
        }
    }

    deinit {
        visit.revoke()
        catalogStart?.cancel()
        catalogWatch?.cancel()
        readWatch?.cancel()
        recoveryRefresh?.cancel()
    }

    var rows: [FolderApprovalRow] { inventory?.rows ?? [] }
    var projectRows: [FolderApprovalRow] { inventory?.projectRows ?? [] }
    var workspaceRows: [FolderApprovalRow] { inventory?.workspaceRows ?? [] }

    var scopedProjectRows: [FolderApprovalRow]? {
        guard isPresented, case let .project(_, projectID) = scope else { return nil }
        return inventory?.projectFolders(projectID: projectID)
    }

    private func hasCurrentListing(in read: FolderApprovalInventory?) -> Bool {
        guard case let .project(_, projectID) = scope else { return true }
        return read?.projectFolders(projectID: projectID) != nil
    }

    var emptyMessage: String? {
        state == .loaded && rows.isEmpty ? Self.emptyMessage : nil
    }

    var unreadableMessage: String? {
        state == .unreadable ? Self.unreadableMessage : nil
    }

    func action(for row: FolderApprovalRow) -> FolderApprovalAction {
        guard displayedReadRevision == sharedReadRevision else { return .unverified }
        return displayedAction(for: row)
    }

    // Keep the last read's passive labels during the wait. Only choice(for:)
    // can supply a tap, and it still requires the current read revision.
    func displayedAction(for row: FolderApprovalRow) -> FolderApprovalAction {
        guard isPresented, row.status != .unverified, let target = row.target, scope?.includes(target) == true,
              hasCurrentListing(in: inventory),
              let inventory, inventory.currentStatus(for: target) == row.status
        else { return .unverified }
        if let binding, let reserved = coordinator?.reservedTarget(for: target, on: binding) {
            return reserved == target ? .pending : .blocked
        }
        if row.showsApproved { return .approved }
        return hasCurrentOffer(for: target) ? .approve(target) : .unavailable
    }

    func hasCurrentOffer(for target: FolderApprovalTarget) -> Bool {
        if let sessionSerial, offerSerial == nil || offerSerial != sessionSerial() { return false }
        return offered.contains(target.operation)
    }

    var pending: [FolderApprovalCoordinator.Status] {
        guard isPresented, let binding, let scope, let coordinator else { return [] }
        return coordinator.statuses(on: binding, in: scope)
    }

    var settled: [FolderApprovalCoordinator.Status] { isPresented ? claimedResults : [] }

    var isPresented: Bool { presented && binding?.isLive != false }
    private var sharedReadRevision: UInt64 {
        guard let binding, let coordinator else { return 0 }
        return coordinator.readRevision(on: binding)
    }

    func updateComputerLabel(_ label: String) { computerLabel = label }

    /// Call synchronously when the live holder identity changes, before
    /// scheduling a refresh. A presentation-only rename does not call this.
    func updateScope(_ scope: FolderApprovalScope?) {
        guard scope != self.scope else { return }
        invalidate()
        self.scope = scope
    }

    func close() {
        invalidate()
        presented = false
    }

    func enterBackground() { close() }

    func resume() { presented = true }

    /// Invalidates every read and offer callback that is still in flight.
    func invalidate() {
        visit.revoke()
        visit = CatalogReviewLifetime()
        revokePermits()
        catalogStart?.cancel()
        catalogStart = nil
        catalogWatch?.cancel()
        catalogWatch = nil
        readWatch?.cancel()
        readWatch = nil
        recoveryRefresh?.cancel()
        recoveryRefresh = nil
        startedReadRevision = nil
        catalogRevision &+= 1
        readGeneration &+= 1
        selectionRevision &+= 1
        state = .idle
        inventory = nil
        offered = []
        offerSerial = nil
        noticeOwner = nil
        notice = nil
        claimedResults = []
    }

    func message(for action: FolderApprovalAction) -> String? {
        switch action {
        case .unavailable: Self.unavailableMessage
        case .unverified: FolderApprovalRow.unverifiedMessage
        case .approve, .approved, .pending, .blocked: nil
        }
    }

    /// Reads only the injected computer, with enumerate's empty parameter body.
    /// The two writes require independent positive answers from their own offers.
    func refresh() async {
        guard isPresented, let scope else { return }
        if let binding, let coordinator {
            claimedResults += coordinator.openVisit(visit, on: binding, in: scope)
        }
        followCompletedReads()
        readGeneration &+= 1
        let generation = readGeneration
        activeLoad = generation
        defer { if activeLoad == generation { activeLoad = nil } }
        let revision = sharedReadRevision
        startedReadRevision = revision
        var readID: UInt64?
        var observed = false
        state = .reading
        if binding == nil {
            inventory = nil
            offered = []
        }
        do {
            let subscribed = await subscribeBeforeOffer()
            guard canPublish(generation, revision) else { return }
            // Take the ID only now: a refresh that waited for its subscription
            // still sends its request after any tap reserved meanwhile.
            readID = binding.flatMap { coordinator?.beginInventoryRead(on: $0) }
            let read = try await FolderApprovalCoordinator.read(client)
            // Queued approvals are judged by when this read began, not by
            // whether this page may still display it.
            observe(read, readID: readID)
            observed = true
            guard canPublish(generation, revision) else { return }
            try Task.checkCancellation()
            var answers: Set<FedOperation> = []
            let serial = sessionSerial?()
            if binding == nil || (subscribed && serial != nil) {
                let operations: [FedOperation] = scope == .computer
                    ? [.projectApproveRootConfirmed, .workspaceApproveRootConfirmed] : [.projectApproveRootConfirmed]
                for operation in operations {
                    let offerID = coordinator?.beginOfferCheck()
                    let offered = await offerCheck(client, operation)
                    // Report the answer before asking whether this page may
                    // still show it; an answer from another session is dropped.
                    let sameSession = serial == sessionSerial?()
                    if sameSession, let binding, let offerID {
                        coordinator?.observeOffer(offered, for: operation, offerID: offerID, on: binding)
                    }
                    guard canPublish(generation, revision) else { return }
                    if !sameSession {
                        answers.removeAll()
                        break
                    }
                    if offered { answers.insert(operation) }
                }
            }
            try Task.checkCancellation()
            guard canPublish(generation, revision) else { return }
            offered = answers
            offerSerial = serial
            publish(read, revision: revision)
        } catch is CancellationError {
            guard canPublish(generation, revision) else { return }
            if !observed { observe(nil, readID: readID) }
            publish(nil, revision: revision, cancelled: true)
        } catch {
            // A failed read is lost evidence, so queued approvals stop before
            // sending whether or not this page can still show the failure.
            if !observed { observe(nil, readID: readID) }
            guard canPublish(generation, revision) else { return }
            publish(nil, revision: revision, cancelled: Task.isCancelled)
        }
    }

    private func observe(_ read: FolderApprovalInventory?, readID: UInt64?) {
        guard let binding, let coordinator, let readID else { return }
        coordinator.observe(read, readID: readID, on: binding)
    }

    private func canPublish(_ generation: UInt64, _ revision: UInt64) -> Bool {
        isPresented && generation == readGeneration && revision == sharedReadRevision
    }

    private func followCompletedReads() {
        guard readWatch == nil, let coordinator, let binding else { return }
        let events = coordinator.completedReads(on: binding)
        let visit = visit
        readWatch = Task { [weak self] in
            for await event in events {
                guard visit.isLive, !Task.isCancelled else { return }
                self?.refreshAfterRecovery(event, visit: visit)
            }
        }
    }

    private func refreshAfterRecovery(_ event: FolderApprovalCoordinator.ReadCompletion, visit: CatalogReviewLifetime) {
        // The visit receiving the recovery read can use it directly. Other
        // visits refresh once, unless their own read already began after it.
        guard event.recipient != ObjectIdentifier(visit), isPresented, scope != nil,
              (startedReadRevision ?? 0) < event.revision else { return }
        recoveryRefresh?.cancel()
        recoveryRefresh = Task { [weak self] in
            guard visit.isLive, !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    /// Callers report each read to the coordinator, with its read ID, before
    /// publishing it.
    private func publish(_ read: FolderApprovalInventory?, revision: UInt64, cancelled: Bool = false) {
        selectionRevision &+= 1
        displayedReadRevision = revision
        inventory = read
        if let read {
            state = read.rows.isEmpty && !read.canProveNoFolders ? .unreadable : .loaded
        } else {
            state = cancelled ? .idle : .unreadable
        }
    }

    private func subscribeBeforeOffer() async -> Bool {
        guard let source = client as? any ManagementCatalogSource, binding != nil else { return false }
        if let catalogStart { return await catalogStart.value }
        let visit = visit
        let start = Task { [weak self] in
            let stream = await source.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true)
            var events = stream.makeAsyncIterator()
            // The first yield is the subscription's baseline. Nothing has
            // been probed yet; changes from the next yield revoke permission.
            guard await events.next(isolation: #isolation) != nil, visit.isLive, !Task.isCancelled, let self else { return false }
            self.catalogWatch = Task { [weak self] in
                while await events.next(isolation: #isolation) != nil {
                    guard visit.isLive, !Task.isCancelled else { return }
                    self?.catalogChanged(visit: visit)
                }
                if visit.isLive && !Task.isCancelled { self?.catalogChanged(visit: visit, refresh: false) }
            }
            return true
        }
        catalogStart = start
        return await start.value
    }

    private func catalogChanged(visit: CatalogReviewLifetime, refresh: Bool = true) {
        guard isPresented, visit.isLive else { return }
        revokePermits()
        catalogRevision &+= 1
        readGeneration &+= 1
        selectionRevision &+= 1
        offered = []
        offerSerial = nil
        if refresh {
            Task { [weak self] in
                guard visit.isLive else { return }
                await self?.refresh()
            }
        } else {
            catalogStart = nil
            catalogWatch = nil
        }
    }

    private func revokePermits() {
        for attempt in permits.values { coordinator?.abandonBeforeCall(attempt) }
    }

    func choice(for row: FolderApprovalRow) -> Choice? {
        guard state == .loaded, case .approve(let target) = action(for: row), inventory?.canSelect(target) == true,
              let root = row.displayPath, let path = FolderApprovalPath(root) else { return nil }
        return Choice(visit: visitID, revision: selectionRevision, target: target, path: path)
    }

    func approve(_ choice: Choice) async {
        guard isPresented, state == .loaded, let binding, let coordinator, let scope,
              choice.visit == visitID, choice.revision == selectionRevision,
              displayedReadRevision == sharedReadRevision,
              hasCurrentListing(in: inventory), inventory?.canSelect(choice.target) == true,
              offered.contains(choice.target.operation), let sessionSerial, let serial = offerSerial,
              sessionSerial() == serial, Self.mayUseTrackedClient(client),
               let attempt = coordinator.reserve(choice.target, path: choice.path, on: binding, in: scope) else { return }
        noticeOwner = attempt.id
        notice = nil
        permits[attempt.id] = attempt
        let visit = visit
        let sessionIsCurrent: @Sendable () -> Bool = { sessionSerial() == serial }
        let catalog = catalogRevision
        // Closing the visit revokes its permit synchronously, without cancelling
        // the tracked call or its recovery if the frame may already be sent.
        let task = Task {
            defer { permits[attempt.id] = nil }
            await run(attempt, coordinator: coordinator, visit: visit, catalog: catalog,
                      sessionIsCurrent: sessionIsCurrent)
        }
        await task.value
    }

    private func run(_ attempt: FolderApprovalCoordinator.Attempt, coordinator: FolderApprovalCoordinator,
                     visit: CatalogReviewLifetime, catalog: UInt64,
                     sessionIsCurrent: @escaping @Sendable () -> Bool) async {
        func mayProceed() -> Bool {
            visit.isLive && scope == attempt.scope && catalog == catalogRevision
                && attempt.mayDispatch(sessionIsCurrent: sessionIsCurrent)
                && inventory?.canSelect(attempt.target) == true
        }
        guard mayProceed() else { coordinator.abandonBeforeCall(attempt); return }
        let generation = readGeneration
        let revision = sharedReadRevision
        let readID = coordinator.beginInventoryRead(on: attempt.binding)
        let read = try? await FolderApprovalCoordinator.read(client)
        coordinator.observe(read, readID: readID, on: attempt.binding)
        let selectable = hasCurrentListing(in: read) && read?.canSelect(attempt.target) == true
        guard selectable, mayProceed() else {
            coordinator.abandonBeforeCall(attempt)
            guard !selectable, visit.isLive else { return }
            // This tap's own read shows the displayed folder is stale. The
            // message belongs to the tap only while it is still the latest.
            if read != nil, noticeOwner == attempt.id { notice = .changed }
            if canPublish(generation, revision) { publish(read, revision: revision) }
            return
        }
        let offerID = coordinator.beginOfferCheck()
        let presentOffer = await offerCheck(client, attempt.target.operation)
        let sameSession = sessionIsCurrent()
        if sameSession {
            coordinator.observeOffer(presentOffer, for: attempt.target.operation, offerID: offerID, on: attempt.binding)
        }
        // A no-offer answer always stops this tap, even when a newer answer
        // keeps it from withdrawing attempts reserved after this check began.
        guard presentOffer, mayProceed() else {
            coordinator.abandonBeforeCall(attempt)
            guard !presentOffer, sameSession, visit.isLive else { return }
            offered.remove(attempt.target.operation)
            selectionRevision &+= 1
            return
        }
        let recovery = await coordinator.dispatch(attempt, recipient: ObjectIdentifier(visit), sessionIsCurrent: sessionIsCurrent)
        accept(recovery, visit: visit, attemptID: attempt.id)
    }

    func checkStatus(_ status: FolderApprovalCoordinator.Status) async {
        guard isPresented, let binding, let coordinator, let scope,
              status.phase == .unresolved, pending.contains(status) else { return }
        noticeOwner = status.id
        notice = nil
        let visit = visit
        let task = Task {
            guard visit.isLive else { return nil as FolderApprovalCoordinator.Recovery? }
            return await coordinator.checkStatus(status.id, on: binding, in: scope, recipient: ObjectIdentifier(visit))
        }
        accept(await task.value, visit: visit, attemptID: status.id)
    }

    private func accept(_ recovery: FolderApprovalCoordinator.Recovery?, visit: CatalogReviewLifetime, attemptID: UUID) {
        guard let recovery, visit.isLive, isPresented, recovery.binding.isLive,
              recovery.binding.client === binding?.client else { return }
        // Different folders may settle in reverse order. Both can update the
        // list, but only the most recent action owns the page's one message.
        if attemptID == noticeOwner { notice = recovery.notice }
        guard recovery.canPresentInventory, recovery.revision == sharedReadRevision else { return }
        // Publishing here stops a refresh still in flight, and its offer checks
        // with it. Refresh once more so this visit can offer a replacement.
        // That refresh never comes back here, so it cannot repeat itself.
        let displacedLoad = activeLoad == readGeneration
        readGeneration &+= 1
        startedReadRevision = recovery.revision
        publish(recovery.inventory, revision: recovery.revision)
        guard displacedLoad else { return }
        recoveryRefresh?.cancel()
        recoveryRefresh = Task { [weak self] in
            guard visit.isLive, !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    nonisolated private static func mayUseTrackedClient(_ client: any ManagementClient) -> Bool {
        #if targetEnvironment(simulator) || DEBUG
        return !(client is FedManagementClient)
        #else
        return true
        #endif
    }

    /// Other clients answer no offer. A general availability indication alone
    /// does not prove that the current paired computer offers these writes.
    nonisolated private static func productionOffer(client: any ManagementClient, operation: FedOperation) async -> Bool {
        guard mayUseTrackedClient(client), let live = client as? FedManagementClient else { return false }
        return await live.offersProfileOperation(operation.rawValue)
    }
}
