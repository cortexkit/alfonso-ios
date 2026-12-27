import Foundation
import Observation
import os

typealias ConnectionWire = ConnectionsWire

struct ConnectionKey: Hashable, Sendable {
    let computerID: String
    let connectionID: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.computerID.utf8.elementsEqual(rhs.computerID.utf8) && lhs.connectionID.utf8.elementsEqual(rhs.connectionID.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(computerID.utf8))
        hasher.combine(Data(connectionID.utf8))
    }
}

struct ConnectionRow: Equatable, Identifiable {
    let connection: ConnectionWire.Connection
    let listing: ConnectionListing
    let searchProof: ConnectionWire.SearchLink?

    var id: ConnectionKey { listing.key }
}

/// Identifies a row opened from Sign-ins & keys. Before loading its rules or
/// history, Connections checks these fields against a new `connections.overview`
/// reply from the computer that listed it. Status may change without replacing the row.
struct ConnectionListing: Hashable, Sendable, CustomReflectable {
    private enum Credential: Hashable {
        case id(Data), search(Data), null, omitted, invalidID(Data), unreadable, unprovenSearch
    }

    let key: ConnectionKey
    private let app: Data
    private let account: Data?
    private let name: Data
    private let credential: Credential

    private init(computerID: String, row: ConnectionsWire.Connection, credential: Credential) {
        key = ConnectionKey(computerID: computerID, connectionID: row.id)
        app = Data(row.appKey.utf8)
        account = row.account.map { Data($0.utf8) }
        name = Data(row.name.utf8)
        self.credential = credential
    }

    var customMirror: Mirror { Mirror(self, children: ["key": key], displayStyle: .struct) }

    var effectiveCredential: Data? {
        switch credential {
        case .id(let id), .search(let id): id
        default: nil
        }
    }

    var allowsEdits: Bool {
        switch credential {
        case .id, .search, .null, .omitted: true
        case .invalidID, .unreadable, .unprovenSearch: false
        }
    }

    static func rows(computerID: String, in overview: ConnectionWire.Overview) -> [ConnectionRow] {
        let counts = Dictionary(grouping: overview.connections) { Data($0.id.utf8) }.mapValues(\.count)
        var connectedLinks: [Data: [ConnectionWire.SearchLink]] = [:]
        for link in overview.search where link.connected {
            if let id = link.connectionID { connectedLinks[Data(id.utf8), default: []].append(link) }
        }
        return overview.connections.map { row in
            let id = Data(row.id.utf8)
            let links = connectedLinks[id] ?? []
            let credential: Credential
            var searchProof: ConnectionWire.SearchLink?
            switch row.credential {
            case .id(let value):
                credential = nonblank(value) ? .id(Data(value.utf8)) : .invalidID(Data(value.utf8))
            case .null: credential = .null
            case .unreadable: credential = .unreadable
            case .omitted:
                // A missing connection credential is not an explicit null. Only one
                // readable, connected link for this exact row can stand in for it.
                if overview.hasUnreadableSearchRows || counts[id] != 1 {
                    credential = .unprovenSearch
                } else if links.isEmpty {
                    credential = .omitted
                } else if links.count == 1, let link = links.first, let value = link.credential, nonblank(value) {
                    credential = .search(Data(value.utf8))
                    searchProof = link
                } else {
                    credential = .unprovenSearch
                }
            }
            return ConnectionRow(connection: row, listing: .init(computerID: computerID, row: row, credential: credential),
                                 searchProof: searchProof)
        }
    }

    private static func nonblank(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum ConnectionOverviewState: Equatable {
    case loading, offline, unavailable, unreadable
    case answered([ConnectionRow], partial: Bool)

    var rows: [ConnectionRow] {
        if case .answered(let rows, _) = self { rows } else { [] }
    }
}

enum ConnectionRead<Value: Sendable>: Sendable {
    case loading, unavailable, failed, loaded(Value)

    var value: Value? {
        if case .loaded(let value) = self { value } else { nil }
    }
}

struct ConnectionPresentation: Hashable {
    let key: ConnectionKey
    fileprivate let contextID: UUID
    fileprivate let visitID: UUID
}

enum ConnectionDetailState: Equatable {
    case loading, unpaired, unavailable, missing, offline, unreadable
    case ready(ConnectionPresentation)
}

/// A pre-send check runs outside the main actor, including after transport admission waits.
final class ConnectionDispatchGate: Sendable {
    private let open = OSAllocatedUnfairLock(initialState: true)
    var allows: Bool { open.withLock { $0 } }
    func invalidate() { open.withLock { $0 = false } }
}

@MainActor @Observable
final class ConnectionsModel {
    struct Context {
        let id = UUID()
        let gate = ConnectionDispatchGate()
        let listing: ConnectionListing
    }

    private(set) var removals: PermissionRuleRemovalCoordinator
    private(set) var computerIDs: [String] = []
    private(set) var computerNames: [String: String] = [:]
    private(set) var overviews: [String: ConnectionOverviewState] = [:]
    private(set) var selectedKey: ConnectionKey?
    private var selectedListing: ConnectionListing?
    private(set) var detailState: ConnectionDetailState = .loading
    private var sandboxKey: ConnectionKey?
    private var sandboxPage: ConnectionPresentation?
    private var sandbox: ConnectionSandbox?
    var policies: ConnectionRead<ConnectionWire.PolicyList> = .loading
    var inventory: ConnectionRead<[PermissionGrant]> = .loading
    var roster: ConnectionRead<[AgentFleetAvatarRow]> = .loading
    var operations: Set<FedOperation> = []
    private(set) var isCheckingEditOperations = true
    var recent = ConnectionHistory()
    var history = ConnectionHistory()
    var draft: ConnectionRuleDraft?
    var mutationFeedback: [ConnectionKey: ConnectionMutationFeedback] = [:]
    var mutationOperations: [ConnectionKey: FedOperation] = [:]
    var pending: [ConnectionKey: ConnectionPendingMutation] = [:]
    var invalidatedSends: [ConnectionKey: UUID] = [:]
    /// The last change of whether Fonsos may ask for more access, while it is
    /// under way or if it failed.
    var accessChanges: [ConnectionKey: ConnectionAccessChange] = [:]
    /// The tools of the open connection that wait for the person.
    var toolReview = ConnectionToolReview()
    /// How long a list that has just changed under the person's finger can't be approved.
    @ObservationIgnored var toolRearmDelay: Duration = .seconds(1)

    @ObservationIgnored private var computers: [String: PermissionsComputer] = [:]
    @ObservationIgnored private var accountID: String?
    @ObservationIgnored private var contexts: [ConnectionKey: Context] = [:]
    @ObservationIgnored private var overviewTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var detailTasks: [DetailRead: Task<Void, Never>] = [:]
    @ObservationIgnored private var visitID = UUID()
    @ObservationIgnored private var readsID = UUID()
    @ObservationIgnored private var overviewID = UUID()
    @ObservationIgnored private var historyID = UUID()
    @ObservationIgnored private var policyReadID = UUID()
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var isOverviewOpen = false
    @ObservationIgnored private var isForeground = true
    @ObservationIgnored private var isHistoryOpen = false
    @ObservationIgnored var decisionID = UUID()

    private enum DetailRead: Hashable { case policies, permissions, roster, operations, recent, history, tools }

    init(removals: PermissionRuleRemovalCoordinator = PermissionRuleRemovalCoordinator()) {
        self.removals = removals
    }

    var rows: [ConnectionRow] { computerIDs.flatMap { overviews[$0]?.rows ?? [] } }

    var isEmpty: Bool {
        !computerIDs.isEmpty && computerIDs.allSatisfy { overviews[$0] == .answered([], partial: false) }
    }

    var presentation: ConnectionPresentation? {
        if case .ready(let presentation) = detailState { presentation } else { nil }
    }

    var selectedConnection: ConnectionWire.Connection? {
        guard let presentation else { return nil }
        return overviews[presentation.key.computerID]?.rows.first { $0.id == presentation.key }?.connection
    }

    var feedback: ConnectionMutationFeedback? {
        guard let key = selectedKey else { return nil }
        return pending[key]?.feedback ?? mutationFeedback[key]
    }

    var feedbackOperation: FedOperation? { selectedKey.flatMap { mutationOperations[$0] } }

    private var readsActive: Bool { isOpen && isForeground }

    /// Call with the current paired sources whenever the account or pairing list changes.
    /// Reordering or renaming computers does not change a connection's identity.
    func updateComputers(_ sources: [PermissionsComputer], accountID: String?, reread: Bool = false) {
        let oldIDs = Set(computerIDs)
        let switchedAccount = self.accountID != accountID
        if switchedAccount, self.accountID != nil || !computerIDs.isEmpty {
            removals.retire()
            removals = PermissionRuleRemovalCoordinator()
        }
        self.accountID = accountID
        var paired: [String: PermissionsComputer] = [:]
        var order: [String] = []
        for source in sources where source.isCurrentRuleSource && paired[source.id] == nil {
            paired[source.id] = source
            order.append(source.id)
        }
        let newIDs = Set(order)
        let removed = oldIDs.subtracting(newIDs)
        for key in Array(contexts.keys) where switchedAccount || removed.contains(key.computerID) {
            invalidate(key)
        }
        computers = paired
        computerIDs = order
        computerNames = paired.mapValues(\.name)
        if switchedAccount {
            overviews = [:]
            resetDetails()
        } else {
            for id in removed { overviews[id] = nil }
        }
        if let key = selectedKey, paired[key.computerID] == nil { detailState = .unpaired }
        if switchedAccount || oldIDs != newIDs || reread { startOverviews(manual: false) }
    }

    func open(connection: ConnectionKey? = nil, listedAs: ConnectionListing? = nil) {
        guard !isOpen else { return }
        isOverviewOpen = connection == nil
        if let connection { show(connection, listedAs: listedAs) }
        isOpen = true
        startOverviews(manual: false)
    }

    func close() {
        isOpen = false
        isOverviewOpen = false
        stopOverviewReads()
        closeDetails()
    }

    func setForeground(_ foreground: Bool) {
        guard isForeground != foreground else { return }
        isForeground = foreground
        if foreground {
            startOverviews(manual: false)
        } else {
            stopOverviewReads()
            stopDetailReads()
        }
    }

    func refresh() { startOverviews(manual: true) }

    func show(_ key: ConnectionKey, listedAs: ConnectionListing? = nil) {
        guard selectedKey != key || selectedListing != listedAs else { return }
        closeDetails()
        selectedKey = key
        selectedListing = listedAs
        guard source(for: key) != nil else { detailState = .unpaired; return }
        guard readsActive else { return }
        if listedAs != nil {
            startOverview(for: key.computerID, manual: false)
            return
        }
        guard overviewTasks[key.computerID] == nil else { return }
        adoptSelection(overview: overviews[key.computerID] ?? .loading, manual: false)
    }

    func closeDetails() {
        if let key = selectedKey, pending[key] == nil {
            mutationFeedback[key] = nil
            mutationOperations[key] = nil
        }
        if let key = selectedKey, accessChanges[key]?.isUnderWay == false { accessChanges[key] = nil }
        selectedKey = nil
        selectedListing = nil
        sandboxKey = nil
        isHistoryOpen = false
        resetDetails()
    }

    func leaveDetails() {
        if isOverviewOpen { closeDetails() } else { close() }
    }

    func showHistory(_ presentation: ConnectionPresentation) {
        guard accepts(presentation), !isHistoryOpen else { return }
        isHistoryOpen = true
        loadAudit(.full, restart: true)
    }

    func closeHistory() {
        isHistoryOpen = false
        historyID = UUID()
        detailTasks.removeValue(forKey: .history)?.cancel()
        history = ConnectionHistory()
    }

    func loadMoreHistory(_ presentation: ConnectionPresentation) {
        guard accepts(presentation), isHistoryOpen else { return }
        loadAudit(.full, restart: false)
    }

    func retryRecentHistory(_ presentation: ConnectionPresentation) {
        guard accepts(presentation) else { return }
        loadAudit(.recent, restart: true)
    }

    /// The detail page opts in separately; opening Connections does not read sandbox facts.
    func openSandbox(for key: ConnectionKey) {
        guard selectedKey == key else { return }
        sandboxKey = key
        if let presentation, accepts(presentation) { resumeSandbox(for: presentation) }
    }

    func openSandbox(for page: ConnectionPresentation) {
        guard accepts(page) else { return }
        openSandbox(for: page.key)
    }

    func sandboxState(for page: ConnectionPresentation) -> ConnectionSandboxState {
        guard sandboxPage == page, presentation == page else { return .notOffered }
        return sandbox?.state ?? .notOffered
    }

    func refreshSandbox(for page: ConnectionPresentation) {
        guard sandboxPage == page, accepts(page) else { return }
        sandbox?.refresh()
    }

    func closeSandbox(for page: ConnectionPresentation) {
        guard sandboxPage == page else { return }
        sandbox?.pause()
        sandbox = nil
        sandboxPage = nil
        sandboxKey = nil
    }

    private func resumeSandbox(for page: ConnectionPresentation, refreshing: Bool = false) {
        guard sandboxKey == page.key else { return }
        guard accepts(page), let row = selectedConnection, row.kind == "local", let server = row.server,
              let source = source(for: page.key), let client = LocalMCPSandboxClient(client: source.client) else {
            sandbox?.pause()
            sandbox = nil
            return
        }
        if sandboxPage != page || sandbox?.server.utf8.elementsEqual(server.utf8) != true {
            sandbox?.pause()
            sandbox = ConnectionSandbox(server: server, client: client)
        }
        sandboxPage = page
        sandbox?.resume(on: client, refreshing: refreshing)
    }

    func source(for key: ConnectionKey) -> PermissionsComputer? {
        source(forComputerID: key.computerID)
    }

    func source(forComputerID id: String) -> PermissionsComputer? {
        guard let source = computers[id], source.id.utf8.elementsEqual(id.utf8), source.isCurrentRuleSource else { return nil }
        return source
    }

    func context(for key: ConnectionKey) -> Context? { contexts[key] }

    func accepts(_ presentation: ConnectionPresentation) -> Bool {
        readsActive && self.presentation == presentation && overviewTasks[presentation.key.computerID] == nil
            && source(for: presentation.key) != nil
    }

    func connectionWasRefused(_ key: ConnectionKey) {
        invalidate(key)
        if case .answered(let rows, let partial) = overviews[key.computerID] {
            overviews[key.computerID] = .answered(rows.filter { $0.id != key }, partial: partial)
        }
        if selectedKey == key { detailState = .missing }
    }

    /// The list of tools is newer than the count its connection's row came with.
    func recordWaitingTools(_ count: Int, for key: ConnectionKey) {
        updateConnection(key) { $0.waitingTools = count }
    }

    /// Puts what a later reply said about one connection into the list, without reading the list again.
    func updateConnection(_ key: ConnectionKey, _ change: (inout ConnectionWire.Connection) -> Void) {
        guard case .answered(var rows, let partial) = overviews[key.computerID],
              let index = rows.firstIndex(where: { $0.id == key }) else { return }
        var connection = rows[index].connection
        change(&connection)
        guard connection != rows[index].connection else { return }
        rows[index] = ConnectionRow(connection: connection, listing: rows[index].listing, searchProof: rows[index].searchProof)
        overviews[key.computerID] = .answered(rows, partial: partial)
    }

    private func invalidate(_ key: ConnectionKey) {
        contexts.removeValue(forKey: key)?.gate.invalidate()
        if let mutation = pending.removeValue(forKey: key) {
            mutation.gate.invalidate()
            if case .sending = mutation.phase { invalidatedSends[key] = mutation.id }
        }
        mutationFeedback[key] = nil
        mutationOperations[key] = nil
        accessChanges[key] = nil
        if selectedKey == key { resetDetails() }
    }

    private func stopOverviewReads() {
        overviewID = UUID()
        overviewTasks.values.forEach { $0.cancel() }
        overviewTasks.removeAll()
    }

    private func stopDetailReads(pausingSandbox: Bool = true) {
        readsID = UUID()
        detailTasks.values.forEach { $0.cancel() }
        detailTasks.removeAll()
        if pausingSandbox { sandbox?.pause() }
        recent.isLoading = false
        history.isLoading = false
    }

    func isCurrentVisit(_ page: ConnectionPresentation) -> Bool {
        selectedKey == page.key && contexts[page.key]?.id == page.contextID && visitID == page.visitID
    }

    func latestEntry(_ entry: ConnectionWire.AuditEntry, in page: ConnectionPresentation) -> ConnectionWire.AuditEntry? {
        guard presentation == page else { return nil }
        return recent.entries.first { $0.id == entry.id } ?? history.entries.first { $0.id == entry.id } ?? entry
    }

    private func resetDetails(keepingVisit: Bool = false) {
        stopDetailReads()
        if !keepingVisit {
            sandbox = nil
            sandboxPage = nil
            visitID = UUID()
            isHistoryOpen = false
            toolReview = ConnectionToolReview()
        }
        decisionID = UUID()
        detailState = .loading
        policies = .loading
        inventory = .loading
        roster = .loading
        operations = []
        isCheckingEditOperations = true
        recent = ConnectionHistory()
        history = ConnectionHistory()
        draft = nil
    }
}

extension ConnectionsModel {
    private func startOverviews(manual: Bool) {
        guard readsActive else { return }
        stopOverviewReads()
        // An explicit refresh keeps the watch for the current visit. The list is
        // read again after the overview confirms that the same server is shown.
        stopDetailReads(pausingSandbox: !manual)
        let sources: [String]
        if isOverviewOpen {
            sources = computerIDs
        } else {
            guard let key = selectedKey else { return }
            guard source(for: key) != nil else { detailState = .unpaired; return }
            sources = [key.computerID]
        }
        for id in sources { startOverview(for: id, manual: manual) }
    }

    private func startOverview(for id: String, manual: Bool) {
        let token = overviewID
        if overviews[id] == nil { overviews[id] = .loading }
        overviewTasks[id]?.cancel()
        overviewTasks[id] = Task { [weak self] in
            guard let self, let client = self.computers[id]?.client, !Task.isCancelled else { return }
            let overview = await Self.readOverview(id: id, client: client)
            guard !Task.isCancelled, self.overviewID == token, self.computers[id] != nil else { return }
            self.overviewTasks[id] = nil
            self.applyOverview(overview, computerID: id, manual: manual)
        }
    }

    static func readOverview(id: String, client: any ManagementClient) async -> ConnectionOverviewState {
        let request = ConnectionWire.Request.overview
        guard await client.isOperationAvailable(request.method), !Task.isCancelled else { return .unavailable }
        let body: Data
        // The live client reports invalid JSON as a reply error before the
        // model decodes it. Only a failure to get an answer means offline.
        do { body = try await client.call(method: request.method, params: request.checkedParams()) }
        catch is ManagementCallError { return .unreadable }
        catch { return error.managementCode == nil ? .offline : .unreadable }
        guard let overview = try? JSONDecoder().decode(ConnectionWire.Overview.self, from: body) else { return .unreadable }
        let keyed = ConnectionListing.rows(computerID: id, in: overview)
        let groups = Dictionary(grouping: keyed, by: \.id)
        let rows = keyed.filter { groups[$0.id]?.count == 1 }
        return .answered(rows, partial: overview.hasUnreadableRows || rows.count != keyed.count)
    }

    private func applyOverview(_ overview: ConnectionOverviewState, computerID: String, manual: Bool) {
        if case .answered(let rows, let partial) = overview {
            let current = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.listing) })
            for key in Array(contexts.keys) where key.computerID == computerID {
                let listing = current[key]
                if listing == contexts[key]?.listing { continue }
                if partial && listing == nil {
                    // A duplicate or unreadable row cannot identify a connection,
                    // but it also cannot retire a call whose receipt we still need.
                    pending[key]?.gate.invalidate()
                } else {
                    invalidate(key)
                }
            }
            for row in rows where contexts[row.id] == nil { contexts[row.id] = Context(listing: row.listing) }
        }
        overviews[computerID] = overview
        for key in Array(pending.keys) where key.computerID == computerID { checkSettlement(for: key) }
        if selectedKey?.computerID == computerID { adoptSelection(overview: overview, manual: manual) }
    }

    private func adoptSelection(overview: ConnectionOverviewState, manual: Bool) {
        guard let key = selectedKey, source(for: key) != nil else { detailState = .unpaired; return }
        switch overview {
        case .loading: detailState = .loading
        case .offline: resetDetails(keepingVisit: true); detailState = .offline
        case .unavailable: resetDetails(keepingVisit: true); detailState = .unavailable
        case .unreadable: resetDetails(keepingVisit: true); detailState = .unreadable
        case .answered(let rows, let partial):
            guard rows.contains(where: { $0.id == key }), let context = contexts[key] else {
                resetDetails(keepingVisit: partial)
                detailState = partial ? .unreadable : .missing
                return
            }
            if let selectedListing, selectedListing != context.listing {
                resetDetails()
                detailState = .missing
                return
            }
            detailState = .ready(.init(key: key, contextID: context.id, visitID: visitID))
            loadDetails(manual: manual)
            if let presentation { resumeSandbox(for: presentation, refreshing: manual) }
        }
    }

    private func loadDetails(manual: Bool) {
        guard let key = selectedKey, let source = source(for: key) else { return }
        let reads = readsID
        reloadPolicies(for: key, manual: manual)
        reloadInventory(for: key, on: source, manual: manual)
        reloadTools(for: key)
        roster = .loading
        detailTasks[.roster] = Task { [weak self] in
            let loader = AgentFleetAvatarLoader(client: source.client)
            guard !Task.isCancelled else { return }
            let agents = try? await loader.fetch()
            guard let self, self.readsID == reads, !Task.isCancelled else { return }
            if let agents, loader.staleSources.isEmpty, loader.computerStates[0] == .answered,
               !loader.unreachable.contains(0) {
                self.roster = .loaded(agents)
            } else {
                self.roster = .failed
            }
            self.revalidateDraft()
            self.revalidateQueuedEdit(for: key)
            self.detailTasks[.roster] = nil
        }
        operations = []
        isCheckingEditOperations = true
        detailTasks[.operations] = Task { [weak self] in
            let methods: [FedOperation] = [.policiesSet, .rulesAdd, .permissionsRevoke, .connectionsToolsApprove,
                                            .connectionsAskForAccessSet]
            await withTaskGroup(of: (FedOperation, Bool).self) { group in
                for method in methods {
                    group.addTask { (method, await source.client.isOperationAvailable(method.rawValue)) }
                }
                for await (method, available) in group {
                    guard let self, self.readsID == reads, !Task.isCancelled else { group.cancelAll(); return }
                    if available { self.operations.insert(method) }
                }
            }
            guard let self, self.readsID == reads, !Task.isCancelled else { return }
            self.isCheckingEditOperations = false
        }
        loadAudit(.recent, restart: true)
        if isHistoryOpen { loadAudit(.full, restart: true) }
    }

    func reloadPolicies(for key: ConnectionKey, manual: Bool = false) {
        guard readsActive, presentation?.key == key, let source = source(for: key) else { return }
        detailTasks[.policies]?.cancel()
        let token = UUID()
        policyReadID = token
        let reads = readsID
        let pendingReadback = pending[key]?.readbackID
        let mayReleaseUnconfirmed = manual && pending[key]?.isUnconfirmed == true
        policies = .loading
        detailTasks[.policies] = Task { [weak self] in
            let result: ConnectionRead<ConnectionWire.PolicyList> = await ConnectionWire.read(
                .policies(connectionID: key.connectionID), on: source.client)
            guard let self, self.readsID == reads, self.policyReadID == token, !Task.isCancelled else { return }
            self.policies = result
            self.detailTasks[.policies] = nil
            self.revalidateDraft()
            self.revalidateQueuedEdit(for: key)
            self.didReadPolicies(result.value, for: key, readbackID: pendingReadback, mayReleaseUnconfirmed: mayReleaseUnconfirmed)
        }
    }

    /// Reads the tools if some wait, or if only their list can say what became
    /// of an approval. What the page shows stays until the answer is here.
    func reloadTools(for key: ConnectionKey, evenIfNoneWait: Bool = false) {
        guard readsActive, presentation?.key == key, let source = source(for: key) else { return }
        detailTasks.removeValue(forKey: .tools)?.cancel()
        let settling = pending[key].flatMap { $0.isApprovalAwaitingList ? $0.id : nil }
        guard evenIfNoneWait || settling != nil || (selectedConnection?.waitingTools ?? 0) > 0 else {
            toolReview = ConnectionToolReview()
            return
        }
        toolReview.status = .loading
        let reads = readsID
        detailTasks[.tools] = Task { [weak self] in
            let result: ConnectionRead<ConnectionWire.ToolList> = await ConnectionWire.read(
                .tools(connectionID: key.connectionID), on: source.client)
            guard let self, self.readsID == reads, !Task.isCancelled else { return }
            self.detailTasks[.tools] = nil
            self.didReadTools(result, for: key, settling: settling)
        }
    }

    #if DEBUG
    var toolReadInProgress: Task<Void, Never>? { detailTasks[.tools] }
    var policyReadInProgress: Task<Void, Never>? { detailTasks[.policies] }
    var sandboxReadInProgress: Task<Void, Never>? { sandbox?.readInProgress }
    #endif

    func readInventory(on source: PermissionsComputer) async -> ConnectionRead<[PermissionGrant]> {
        guard !Task.isCancelled, await source.client.isOperationAvailable(FedOperation.permissionsListAll.rawValue),
              !Task.isCancelled else { return .unavailable }
        guard case let .inventory(_, modules, _)? = try? await removals.readInventory(on: source),
              let grants = PermissionRuleRemovalCoordinator.completePlexusGrants(in: modules) else { return .failed }
        return .loaded(grants)
    }

    private func reloadInventory(for key: ConnectionKey, on source: PermissionsComputer, manual: Bool = false) {
        detailTasks[.permissions]?.cancel()
        inventory = .loading
        let reads = readsID
        let review = manual && pending[key]?.isUnconfirmed == true ? pending[key]?.id : nil
        detailTasks[.permissions] = Task { [weak self] in
            let result = await self?.readInventory(on: source)
            guard let self, let result, self.readsID == reads, !Task.isCancelled else { return }
            self.inventory = result
            self.detailTasks[.permissions] = nil
            self.revalidateQueuedEdit(for: key)
            if let review, self.pending[key]?.id == review { self.releaseAfterManualReview(key) }
            if case .removalPending(let grant, _) = self.mutationFeedback[key], let grants = result.value,
               !grants.contains(where: { $0.id == grant.id && $0.revokePending }),
               !self.removals.isPending(computerID: key.computerID, ruleID: grant.id) {
                self.mutationFeedback[key] = nil
                self.mutationOperations[key] = nil
            }
        }
    }

    func refreshAfterMutation(for key: ConnectionKey) {
        guard readsActive, presentation?.key == key, overviewTasks[key.computerID] == nil,
              let source = source(for: key) else { return }
        reloadPolicies(for: key)
        switch pending[key]?.edit {
        case .add, .remove: reloadInventory(for: key, on: source)
        case .approve: reloadTools(for: key)
        case .set, nil: break
        }
    }

    private func loadAudit(_ limit: ConnectionWire.AuditLimit, restart: Bool) {
        guard readsActive, let key = presentation?.key, let source = source(for: key) else { return }
        let slot: DetailRead = limit == .recent ? .recent : .history
        var page = limit == .recent ? recent : history
        if restart {
            detailTasks[slot]?.cancel()
            page = ConnectionHistory()
        } else {
            guard !page.isLoading, !page.finished else { return }
        }
        let cursor = page.nextCursor
        page.isLoading = true
        if limit == .recent { recent = page } else { history = page }
        let reads = readsID
        let historyVisit = historyID
        detailTasks[slot] = Task { [weak self] in
            let result: ConnectionRead<ConnectionWire.AuditPage> = await ConnectionWire.read(
                .audit(connectionID: key.connectionID, limit: limit, cursor: cursor), on: source.client)
            guard let self, self.readsID == reads, !Task.isCancelled,
                  limit == .recent || self.historyID == historyVisit else { return }
            // Both lists can contain the same decision. Its dispatch outcome
            // arrives separately, so update both copies on each accepted read.
            if limit == .recent {
                self.recent.apply(result, requested: cursor)
                if self.recent.problem == nil { self.history.refreshExisting(from: result.value) }
            } else {
                self.history.apply(result, requested: cursor)
                if self.history.problem == nil { self.recent.refreshExisting(from: result.value) }
            }
            self.detailTasks[slot] = nil
        }
    }
}
