import Foundation
import Observation
import os

/// Every paired computer's flows, for the menu's Flows page.
///
/// The page tells the model whether it shows (`setInView`) and whether the
/// app is active (`setSceneActive`). While both hold, one watch per computer
/// sends the list and then what changes in it (`FlowWatches`). A computer that
/// keeps no watch open is read at once and every `refreshInterval` after.
/// Otherwise nothing is watched or read. A computer whose read fails, other
/// than by a refusal of this device, keeps the list it last served, marked as
/// such.
///
/// Filters narrow the read on the computer itself: to one workspace's flows,
/// or to the flows that reach one agent, and removed flows are left out
/// unless asked for. Changing a filter drops the lists read under the old
/// one and reads at once.
@MainActor
@Observable
final class FlowsModel {
    nonisolated static let refreshInterval: Duration = .seconds(30)
    nonisolated static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "flows")

    struct Computer: Identifiable {
        let id: String
        let name: String
        let client: any ManagementClient
        let keyBinding: CatalogReviewStore.Binding?

        init(id: String, name: String, client: any ManagementClient, keyBinding: CatalogReviewStore.Binding? = nil) {
            self.id = id
            self.name = name
            self.client = client
            self.keyBinding = keyBinding
        }
    }

    enum Filter: Equatable, Sendable {
        case none
        /// Only flows whose audience is this workspace.
        case workspace(id: String)
        /// The flows that reach this agent. `computerID` names the computer
        /// running it: another computer's flows can't reach the agent, and
        /// its global flows would wrongly look as if they did, so only that
        /// computer is read. Nil reads every computer.
        case agent(id: String, computerID: String?)
    }

    /// What one computer has served under the current filter.
    struct Served: Equatable {
        var overview: FlowOverview?
        /// The computer doesn't offer `flow.overview`, or its latest read was
        /// refused with one of `FlowRefusal.unavailableCodes` (`refusalCode`).
        var unavailable = false
        var refusalCode: String?
        /// The latest read failed; `overview` is the one before it.
        var lastReadFailed = false
        /// Why it failed, if the computer has said it.
        var causes: Trouble.Causes?
        /// The actions whose operation the computer's catalog has.
        var serves: Set<FlowAction> = []
    }

    /// A workspace the filter can select.
    struct WorkspaceChoice: Equatable, Identifiable {
        let id: String
        /// Null when basal couldn't read it.
        let name: String?
    }

    let computers: [Computer]
    private(set) var filter: Filter = .none
    private(set) var showRemoved = false
    private(set) var served: [String: Served] = [:]
    private(set) var unfilteredOverviews: [String: FlowOverview] = [:]
    private(set) var answeredComputers: Set<String> = []
    /// The computers whose list an open watch keeps current.
    private(set) var watched: Set<String> = []
    let actions = FlowActions()
    /// What waits for the person's choice after a computer was brought back.
    let reviews: AutomationReviews
    /// What the computers don't know, shared with the page of removed flows.
    @ObservationIgnored let older = FlowOlderForms()
    /// The flow whose uninstall is waiting for its reply.
    var uninstallingFlowID: String? { actions.uninstalling?.flowID }

    /// The workspace audiences each computer's unfiltered list held, kept
    /// while a filter narrows the list so the choices don't vanish with it.
    @ObservationIgnored private var workspacesSeen: [String: [WorkspaceChoice]] = [:]
    private(set) var workspaces: [WorkspaceChoice] = []

    /// Bumped when the filter changes, so a reply read under the old one is
    /// dropped.
    @ObservationIgnored private var generation = 0
    /// The pages of the flows that show now. One can appear before the one
    /// below it has gone. The list's own page is nil.
    @ObservationIgnored private var pagesInView: Set<ObjectIdentifier?> = []
    @ObservationIgnored private var sceneActive = true
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watches: FlowWatches?
    /// How many frames each computer's watches have shown, so that a list that
    /// was asked for before the newest one doesn't replace it.
    @ObservationIgnored private var frames: [String: Int] = [:]
    /// The actions each computer's catalog had when its watch was last opened.
    @ObservationIgnored private var catalogs: [String: Set<FlowAction>] = [:]
    /// Waits between reads. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// How long an open watch may take to show what a pause or resume changed
    /// before the list is read.
    @ObservationIgnored var changePatience: Duration = .seconds(10)

    init(computers: [Computer], reviews: AutomationReviews? = nil) {
        self.computers = computers
        self.reviews = reviews ?? AutomationReviews(computers: computers)
    }

    /// The computers the current filter reads.
    var computersInScope: [Computer] {
        guard case let .agent(_, computerID?) = filter else { return computers }
        return computers.filter { $0.id == computerID }
    }

    /// Each computer in scope that served a list, in pairing order, with its
    /// flows in attention order (`FlowPresentation.sorted`).
    var lists: [(computer: Computer, flows: [FlowSummary])] {
        computersInScope.compactMap { computer in
            served[computer.id]?.overview.map { (computer, FlowPresentation.sorted($0.flows)) }
        }
    }

    /// Some computer read for one agent couldn't tell which workspace the
    /// agent is in, so its list lacks the flows that reach the agent only
    /// through that workspace.
    var membershipUnavailable: Bool {
        computersInScope.contains { served[$0.id]?.overview?.membershipUnavailable == true }
    }

    /// How many rows of each computer's list this build can't read.
    var unreadable: [(computer: Computer, count: Int)] {
        computersInScope.compactMap { computer in
            guard let count = served[computer.id]?.overview?.unreadable, count > 0 else { return nil }
            return (computer, count)
        }
    }

    /// Whether this flow's page offers Uninstall.
    func offersUninstall(_ flow: FlowSummary, computerID: String) -> Bool {
        FlowPresentation.offered(flow, served: served[computerID]?.serves ?? []).contains(.uninstall)
    }

    /// The buttons and the newest state of one flow, for its page. `serves` is
    /// what the computer's catalog has, for a page of a flow whose list this
    /// model didn't keep.
    func controls(flowID: String, computerID: String, serves: Set<FlowAction>? = nil) -> FlowControls {
        let opened = serves ?? served[computerID]?.serves ?? []
        return FlowControls(
            actions: actions, key: .init(computerID: computerID, flowID: flowID),
            row: { [weak self] in self?.row(flowID: flowID, computerID: computerID) },
            served: { [weak self] in
                guard let now = self?.served[computerID], now.overview != nil else { return opened }
                return now.serves
            },
            held: { [reviews] in reviews.held[computerID]?[flowID] },
            change: { [weak self] in await self?.change($0, flowID: flowID, computerID: computerID) })
    }

    private func row(flowID: String, computerID: String) -> FlowSummary? {
        func find(_ overview: FlowOverview?) -> FlowSummary? { overview?.flows.first { $0.flowId == flowID } }
        return find(served[computerID]?.overview) ?? find(unfilteredOverviews[computerID])
    }

    func setInView(_ inView: Bool, page: ObjectIdentifier? = nil) {
        if inView { pagesInView.insert(page) } else { pagesInView.remove(page) }
        reviews.setInView(!pagesInView.isEmpty)
        updateLoop()
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        updateLoop()
    }

    func setFilter(_ filter: Filter) {
        guard self.filter != filter else { return }
        self.filter = filter
        restartReads()
    }

    func setShowRemoved(_ showRemoved: Bool) {
        guard self.showRemoved != showRemoved else { return }
        self.showRemoved = showRemoved
        restartReads()
    }

    /// Drops what the old filter read and, while the page shows, reads at
    /// once under the new one.
    private func restartReads() {
        generation += 1
        served = [:]
        loop?.cancel()
        loop = nil
        updateLoop()
    }

    private func updateLoop() {
        if !pagesInView.isEmpty && sceneActive {
            guard loop == nil else { return }
            let watches = makeWatches()
            self.watches = watches
            watched = []
            loop = Task { [weak self] in
                async let _: Void = watches.run()
                var firstRead = true
                while !Task.isCancelled {
                    await ManagementReadPriority.withBackground(if: !firstRead) { await watches.readUnwatched() }
                    firstRead = false
                    guard let sleep = self?.sleep else { break }
                    await sleep(Self.refreshInterval)
                }
            }
        } else {
            loop?.cancel()
            loop = nil
            watches = nil
            watched = []
        }
    }

    private func makeWatches() -> FlowWatches {
        let (generation, computers) = (generation, computersInScope)
        let queries = Dictionary(uniqueKeysWithValues: computers.map { ($0.id, query(for: $0)) })
        // Watches opened before the filter or the computers changed can end later. They must not speak for the new ones.
        weak var current: FlowWatches?
        let watches = FlowWatches(computers: computers, older: older, handlers: .init(
            params: { [weak self, older] computer in
                let query = queries[computer.id] ?? FlowOverviewQuery()
                let serves = await FlowAction.served(by: computer.client)
                self?.catalogs[computer.id] = serves
                var params = query.params
                // basal refuses the two together, since a page of removed flows moves with every removal.
                if !query.includeRemoved, older.sendsChanges(computer.id) { params["changes"] = true }
                return params
            },
            show: { [weak self] computer, list, named in
                guard let self, generation == self.generation, let query = queries[computer.id] else { return }
                frames[computer.id, default: 0] += 1
                watched.insert(computer.id)
                actions.ledger.listed(named, computerID: computer.id, asked: actions.ledger.moment)
                take(list, from: computer, query: query, serves: catalogs[computer.id] ?? [])
            },
            openChanged: { [weak self] computer, open in
                guard let self, let current, current === self.watches, !open else { return }
                watched.remove(computer.id)
            },
            read: { [weak self] computer in
                guard let self, let query = queries[computer.id] else { return }
                await read(computer, query: query, generation: generation)
            }))
        current = watches
        return watches
    }

    /// Reads every computer in scope at the same time.
    func refresh() async {
        let generation = generation
        await withTaskGroup(of: Void.self) { group in
            for computer in computersInScope {
                let query = query(for: computer)
                group.addTask { await self.read(computer, query: query, generation: generation) }
            }
        }
    }

    /// The read the current filter makes of one computer.
    func query(for computer: Computer) -> FlowOverviewQuery {
        var query = FlowOverviewQuery(includeRemoved: showRemoved)
        switch filter {
        case .none: break
        case let .workspace(id): query.workspaceID = id
        case let .agent(id, _): query.agentID = id
        }
        return query
    }

    private func read(_ computer: Computer, query: FlowOverviewQuery, generation: Int) async {
        let asked = actions.ledger.moment
        let hint = watches?.pendingHint(computer.id)
        let frame = frames[computer.id]
        let outcome = await Self.outcome(of: computer, query: query)
        guard generation == self.generation else { return }
        if case let .read(list, _) = outcome {
            actions.ledger.listed(list.flows, computerID: computer.id, asked: asked)
            watches?.listRead(computer.id, through: hint)
            if isWatched(computer.id) { watched.insert(computer.id) }
        }
        // The watch showed the list in the meantime.
        guard frame == frames[computer.id] else { return }
        switch outcome {
        case let .read(list, serves):
            take(list, from: computer, query: query, serves: serves)
        case let .unavailable(code):
            served[computer.id] = Served(unavailable: true, refusalCode: code)
            unfilteredOverviews[computer.id] = nil
            answeredComputers.remove(computer.id)
        case let .failed(causes):
            var now = served[computer.id] ?? Served()
            now.lastReadFailed = true
            now.causes = causes
            served[computer.id] = now
        }
    }

    /// Shows one computer's list, whether it was read or came from the watch.
    private func take(_ list: FlowOverview, from computer: Computer, query: FlowOverviewQuery, serves: Set<FlowAction>) {
        let overview = actions.ledger.corrected(list, computerID: computer.id)
        served[computer.id] = Served(overview: overview, serves: serves)
        answeredComputers.insert(computer.id)
        guard query.agentID == nil && query.workspaceID == nil else { return }
        if !query.includeRemoved { unfilteredOverviews[computer.id] = overview }
        reviews.listed(overview.flows, on: computer.id)
        workspacesSeen[computer.id] = Self.workspaces(in: overview.flows)
        workspaces = Self.merged(computers.compactMap { workspacesSeen[$0.id] })
    }

    /// Uninstalls one flow on the computer that listed it, then reads that
    /// computer again once the flow is gone, unless its watch says so. One
    /// uninstall at a time: a tap while another waits for its reply sends
    /// nothing (`busy`).
    func uninstall(flowID: String, computerID: String) async -> FlowUninstallOutcome {
        guard uninstallingFlowID == nil else { return .busy }
        guard let computer = computers.first(where: { $0.id == computerID }) else { return .notSent }
        return await actions.uninstall(.init(computerID: computerID, flowID: flowID), through: computer.client) {
            guard !isWatched(computerID) else { return }
            await read(computer, query: query(for: computer), generation: generation)
        }
    }

    private func isWatched(_ computerID: String) -> Bool { watches?.isOpen(computerID) == true }

    /// Pauses or resumes one flow on the computer that listed it. The answered
    /// state stands in the lists at once. The rest of the row comes with the
    /// next list, from the watch or a read.
    func change(_ action: FlowAction, flowID: String, computerID: String) async {
        guard let computer = computers.first(where: { $0.id == computerID }) else { return }
        let key = FlowActions.Key(computerID: computerID, flowID: flowID)
        await actions.change(action, key, through: computer.client, answered: {
            let ledger = actions.ledger
            // Read before it's written: `served[…]?.overview = served[…]` opens the property for writing first and then
            // reads it, which ends the app.
            if let listed = served[computerID]?.overview {
                let corrected = ledger.corrected(listed, computerID: computerID)
                served[computerID]?.overview = corrected
            }
            unfilteredOverviews[computerID] = unfilteredOverviews[computerID].map { ledger.corrected($0, computerID: computerID) }
            if isWatched(computerID) {
                // The watch stays silent when somebody undid the change at once,
                // and then only a read can tell.
                try? await Task.sleep(for: changePatience)
                guard actions.ledger.isAheadOfLists(key), loop != nil else { return }
            }
            await read(computer, query: query(for: computer), generation: generation)
        }, readList: {
            await read(computer, query: query(for: computer), generation: generation)
        })
    }

    /// One flow's manifest, installs and newest runs, read when its page
    /// opens.
    func details(flowID: String, computerID: String) async throws -> FlowDetails {
        guard let computer = computers.first(where: { $0.id == computerID }) else {
            throw ManagementCallError(message: "flow.details: no paired computer \(computerID)")
        }
        return try await computer.client.flowDetails(flowID: flowID)
    }

    /// Opens a permission's installed version without changing the Flows
    /// page's filter or its saved lists. A stale grant must not open a newer
    /// installation that happens to reuse the same flow id.
    func installedFlow(
        flowID: String, version: Int64, computerID: String
    ) async throws -> (flow: FlowSummary, computer: Computer, serves: Set<FlowAction>)? {
        guard let computer = computers.first(where: { $0.id == computerID }) else {
            throw ManagementCallError(message: "The flow's computer is no longer paired.")
        }
        switch await Self.outcome(of: computer, query: FlowOverviewQuery()) {
        case let .read(overview, _) where overview.unreadableIDs.contains(flowID):
            // It is still there, so it mustn't read as uninstalled.
            throw ManagementCallError(message: "The flow could not be read. Try again.")
        case let .read(overview, serves):
            guard let flow = overview.flows.first(where: {
                $0.flowId == flowID && $0.version.map(Int64.init) == version
                    && $0.state != FlowState.removed && $0.projected != true
            }) else { return nil }
            return (flow, computer, serves)
        case .unavailable, .failed:
            throw ManagementCallError(message: "The flow could not be read. Try again.")
        }
    }

    /// The distinct workspace audiences in a list, in the order first seen.
    nonisolated static func workspaces(in flows: [FlowSummary]) -> [WorkspaceChoice] {
        merged([flows.compactMap { flow in
            guard let audience = flow.audience, audience.kind == FlowAudience.workspace,
                  let id = audience.id else { return nil }
            return WorkspaceChoice(id: id, name: audience.name)
        }])
    }

    /// One choice per workspace id, keeping the first name any list knew.
    nonisolated static func merged(_ lists: [[WorkspaceChoice]]) -> [WorkspaceChoice] {
        var order: [String] = []
        var names: [String: String?] = [:]
        for choice in lists.joined() {
            if let known = names[choice.id] {
                if known == nil, let name = choice.name { names[choice.id] = name }
            } else {
                order.append(choice.id)
                names[choice.id] = choice.name
            }
        }
        return order.map { WorkspaceChoice(id: $0, name: names[$0] ?? nil) }
    }

    /// Reads one computer. A computer that doesn't offer the read costs no
    /// failed call.
    private nonisolated static func outcome(of computer: Computer, query: FlowOverviewQuery) async -> Outcome {
        let client = computer.client
        guard await client.isOperationAvailable(FedOperation.flowOverview.rawValue) else {
            return .unavailable(code: nil)
        }
        do {
            let overview = try await client.flowOverview(query)
            return .read(overview, serves: await FlowAction.served(by: client))
        } catch {
            log.error("flow.overview failed on \(computer.name, privacy: .public): \(String(describing: error), privacy: .public)")
            if FlowRefusal.isUnavailable(error) { return .unavailable(code: error.managementCode) }
            return .failed(Trouble.Causes(refusal: error))
        }
    }

    private enum Outcome: Sendable {
        case read(FlowOverview, serves: Set<FlowAction>)
        case unavailable(code: String?)
        case failed(Trouble.Causes?)
    }
}

/// The flows that reach one agent, for the Flows tab of its "made of" page,
/// read from the computer running it.
///
/// Read when the tab comes into view, again every `refreshInterval` while it
/// stays there, and never while it's off screen or the app is in the
/// background. When the agent moves to another computer, what the old one
/// served is dropped, and so is any reply from it still on its way. Template
/// titles come from the page's own `flow.templates` read, never from here.
@MainActor
@Observable
final class AgentFlowsModel {
    nonisolated static let refreshInterval: Duration = .seconds(30)

    enum Phase: Equatable {
        /// Nothing read yet.
        case unread
        /// The computer answered at least once.
        case read
        /// The computer doesn't offer the read, or its latest read was
        /// refused with one of `FlowRefusal.unavailableCodes` (`refusalCode`).
        case unavailable
    }

    let agentID: String
    private(set) var phase: Phase = .unread
    /// In attention order (`FlowPresentation.sorted`).
    private(set) var flows: [FlowSummary] = []
    /// basal couldn't tell which workspace the agent is in, so the flows
    /// that reach it only through its workspace are missing. The tab must
    /// say so.
    private(set) var membershipUnavailable = false
    /// The latest read failed; the tab keeps what it last read and says so.
    private(set) var lastReadFailed = false
    private(set) var refusalCode: String?
    /// The actions whose operation the computer's catalog has.
    private(set) var serves: Set<FlowAction> = []
    /// The computer serves `flow.uninstall`.
    var computerServesUninstall: Bool { serves.contains(.uninstall) }
    /// What is under way on the agent's computer. Another computer starts with
    /// new ones, because its flows can have the same ids.
    private(set) var actions = FlowActions()
    /// The flow whose uninstall is waiting for its reply.
    var uninstallingFlowID: String? { actions.uninstalling?.flowID }

    @ObservationIgnored private var client: any ManagementClient
    /// Bumped when the agent's computer changes, so a reply from the computer
    /// it left is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inView = false
    @ObservationIgnored private var sceneActive = true
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Waits between refreshes. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    init(agentID: String, client: any ManagementClient) {
        self.agentID = agentID
        self.client = client
    }

    func offersUninstall(_ flow: FlowSummary) -> Bool {
        FlowPresentation.offered(flow, served: serves).contains(.uninstall)
    }

    /// The buttons and the newest state of one flow, for its page.
    func controls(flowID: String) -> FlowControls {
        let actions = actions
        return FlowControls(
            actions: actions, key: Self.key(flowID),
            row: { [weak self] in
                guard let self, self.actions === actions else { return nil }
                return flows.first { $0.flowId == flowID }
            },
            served: { [weak self] in
                guard let self, self.actions === actions else { return [] }
                return serves
            },
            change: { [weak self] in
                guard let self, self.actions === actions else { return }
                await change($0, flowID: flowID)
            })
    }

    private static let computerKey = "agent"
    private static func key(_ flowID: String) -> FlowActions.Key { .init(computerID: computerKey, flowID: flowID) }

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
    /// whose flows are different ones.
    func setClient(_ client: any ManagementClient) {
        guard (client as AnyObject) !== (self.client as AnyObject) else { return }
        self.client = client
        generation += 1
        phase = .unread
        flows = []
        membershipUnavailable = false
        lastReadFailed = false
        refusalCode = nil
        serves = []
        actions = FlowActions()
        loop?.cancel()
        loop = nil
        updateLoop()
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

    /// Reads the flows that reach the agent. Checks first that the computer
    /// offers the read, so a computer without it costs no failed call.
    func refresh() async {
        let generation = generation
        let client = client
        let asked = actions.ledger.moment
        guard await client.isOperationAvailable(FedOperation.flowOverview.rawValue) else {
            if generation == self.generation { phase = .unavailable }
            return
        }
        do {
            let overview = try await client.flowOverview(FlowOverviewQuery(agentID: agentID))
            let serves = await FlowAction.served(by: client)
            guard generation == self.generation else { return }
            actions.ledger.listed(overview.flows, computerID: Self.computerKey, asked: asked)
            flows = FlowPresentation.sorted(actions.ledger.corrected(overview, computerID: Self.computerKey).flows)
            membershipUnavailable = overview.membershipUnavailable
            self.serves = serves
            refusalCode = nil
            phase = .read
            lastReadFailed = false
        } catch {
            guard generation == self.generation else { return }
            if FlowRefusal.isUnavailable(error) {
                phase = .unavailable
                refusalCode = error.managementCode
            } else {
                lastReadFailed = true
            }
        }
    }

    /// Uninstalls one flow, then reads the list again once the flow is gone.
    /// One uninstall at a time: a tap while another waits for its reply
    /// sends nothing (`busy`).
    func uninstall(flowID: String) async -> FlowUninstallOutcome {
        let generation = generation
        return await actions.uninstall(Self.key(flowID), through: client) {
            if generation == self.generation { await refresh() }
        }
    }

    /// Pauses or resumes one flow, then reads the list again.
    func change(_ action: FlowAction, flowID: String) async {
        let (generation, actions) = (generation, actions)
        await actions.change(action, Self.key(flowID), through: client, answered: {
            guard generation == self.generation else { return }
            flows = FlowPresentation.sorted(flows.map { actions.ledger.corrected($0, computerID: Self.computerKey) })
            await refresh()
        }, readList: {
            if generation == self.generation { await refresh() }
        })
    }

    /// One flow's manifest, installs and newest runs, read when its page
    /// opens. Throws `CancellationError` when the agent moved to another
    /// computer while the read was out.
    func details(flowID: String) async throws -> FlowDetails {
        let generation = generation
        let details = try await client.flowDetails(flowID: flowID)
        guard generation == self.generation else { throw CancellationError() }
        return details
    }
}
