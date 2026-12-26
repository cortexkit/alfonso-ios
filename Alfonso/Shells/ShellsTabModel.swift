import Foundation
import Observation

/// One agent's Shells tab: the shells it runs (and, with the second chip,
/// its workers'), kept live while the tab is on screen.
///
/// While the tab shows and the app is in the foreground, `follow()` keeps
/// one `shells.watch` open on the agent's computer and applies its notices
/// (`ShellListState`). While that watch isn't open, because the computer
/// refuses it or it hasn't opened yet, `shells.list` is read every two
/// seconds instead. Leaving the tab, or the app going to the background,
/// cancels the task running `follow()`, which closes the watch.
@MainActor
@Observable
final class ShellsTabModel {
    /// Whether the agent's computer offers the Shells tab at all.
    enum Offer: Equatable, Sendable {
        case unknown
        case offered
        /// The computer's catalog doesn't list `shells.list`: it runs no AFT
        /// that serves shells, so the page shows no Shells tab.
        case notOffered
    }

    static let pollInterval: Duration = .seconds(2)
    static let maximumPages = 10

    let agentID: String
    private(set) var offer: Offer = .unknown
    /// Which shells the tab asks for. Changing it starts the list again.
    var filter: ShellsFilter = .thisAgent {
        didSet {
            guard filter != oldValue else { return }
            state.reset()
            pendingTaskID = nil
            lastReadFailed = false
        }
    }
    private(set) var state = ShellListState()
    /// Whether the last read of the list failed. The tab keeps its rows.
    private(set) var lastReadFailed = false
    /// Whether a watch is open now, so the list needn't be read.
    private(set) var watchOpen = false
    private(set) var pendingTaskID: String?
    private(set) var stop: ShellStopModel

    var rows: [ShellRow] {
        var displayed = state
        for row in state.rows.values {
            if let reply = stop.replyRow(for: row.taskId), row != reply, ShellStopModel.latest(row, reply) == reply {
                displayed.record(reply)
            }
        }
        return displayed.ordered
    }

    @ObservationIgnored private var client: any ManagementClient
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var loop: WatchLoop? {
        didSet { if loop != nil { followGeneration &+= 1 } }
    }
    @ObservationIgnored private var followGeneration = 0

    init(agentID: String, client: any ManagementClient,
         stopWait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.agentID = agentID
        self.client = client
        stop = ShellStopModel(client: client, wait: stopWait)
        self.sleep = sleep
    }

    /// Moves the tab to the computer the agent now runs on. Its list is that
    /// computer's, so the old one is dropped.
    func setClient(_ client: any ManagementClient) {
        guard (client as AnyObject) !== (self.client as AnyObject) else { return }
        self.client = client
        stop = ShellStopModel(client: client)
        state.reset()
        pendingTaskID = nil
        offer = .unknown
    }

    /// Asks the computer's catalog whether it serves `shells.list`.
    func checkOffered() async {
        let client = self.client
        let offered = await client.isOperationAvailable(FedOperation.shellsList.rawValue)
        guard (client as AnyObject) === (self.client as AnyObject) else { return }
        let next: Offer = offered ? .offered : .notOffered
        if offer != next { offer = next }
    }

    /// Keeps the list current until the calling task is cancelled.
    func follow() async {
        let filter = self.filter
        let loop = makeWatchLoop(filter: filter)
        self.loop = loop
        defer { if self.loop === loop { self.loop = nil } }
        await withDiscardingTaskGroup { group in
            group.addTask { await loop.run() }
            var firstRead = true
            while !Task.isCancelled, self.filter == filter {
                if !watchOpen {
                    await ManagementReadPriority.withBackground(if: !firstRead) { await refresh() }
                    firstRead = false
                }
                await sleep(Self.pollInterval)
            }
            group.cancelAll()
        }
        if watchOpen { watchOpen = false }
    }

    /// Reads the whole list, page by page.
    func refresh() async {
        let client = self.client
        let filter = self.filter
        var rows: [ShellRow] = []
        var cursor: String?
        do {
            for _ in 0..<Self.maximumPages {
                let data = try await client.call(
                    method: FedOperation.shellsList.rawValue,
                    params: ShellsRequest.list(agentID: agentID, filter: filter, cursor: cursor))
                let reply = try ShellsWire.decoder().decode(ShellListReply.self, from: data)
                rows += reply.rows
                cursor = reply.nextCursor
                if cursor == nil { break }
            }
        } catch {
            guard (client as AnyObject) === (self.client as AnyObject), filter == self.filter else { return }
            if !lastReadFailed { lastReadFailed = true }
            return
        }
        // An answer for another computer or filter than the tab shows now is
        // dropped.
        guard (client as AnyObject) === (self.client as AnyObject), filter == self.filter else { return }
        if lastReadFailed { lastReadFailed = false }
        if offer != .offered { offer = .offered }
        // A watch opened while the read was out has the newer list.
        guard !watchOpen else { return }
        var next = state
        next.replace(with: rows)
        if next != state { state = next }
        // The computer answered, so a watch that waits for a new session can
        // try again now.
        loop?.retryAfterReconnect()
    }

    /// The shell page needs current rows even when it covers the list.
    func refreshForShellPage() async {
        guard loop == nil, !watchOpen else { return }
        await refresh()
    }

    /// Hold a task selection until the details page mounts the Shells tab.
    func queueOpeningTask(_ taskID: String) -> Bool {
        guard offer == .offered, state.rows[taskID] != nil else { return false }
        pendingTaskID = taskID
        return true
    }

    func takePendingTask() -> ShellRow? {
        guard let taskID = pendingTaskID else { return nil }
        pendingTaskID = nil
        return state.rows[taskID]
    }

    /// Read the list once if a page needs a task the held rows don't contain.
    /// While the tab follows, its watch or poll keeps the rows current. Drop
    /// replies after 1.5 seconds or if the tab began following during the read.
    func loadForToolPage(taskIDs: Set<String>) async {
        guard offer == .offered, loop == nil, !watchOpen, !Task.isCancelled,
              !taskIDs.isSubset(of: state.rows.keys) else { return }
        let generation = followGeneration
        let client = self.client
        let filter = self.filter
        let params = ShellsRequest.list(agentID: agentID, filter: filter)
        let (replies, reply) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let read = Task {
            defer { reply.finish() }
            if let data = try? await client.call(method: FedOperation.shellsList.rawValue, params: params) {
                reply.yield(data)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .milliseconds(1_500)) } catch { return }
            reply.finish()
        }
        defer { read.cancel(); timeout.cancel() }
        var iterator = replies.makeAsyncIterator()
        guard let data = await iterator.next(), !Task.isCancelled,
              let response = try? ShellsWire.decoder().decode(ShellListReply.self, from: data),
              (client as AnyObject) === (self.client as AnyObject), filter == self.filter,
              generation == followGeneration, loop == nil, !watchOpen,
              !taskIDs.isSubset(of: state.rows.keys) else { return }
        var next = state
        next.replace(with: response.rows)
        state = next
    }

    /// A page uses its own list and cursor so it cannot change the Shells tab's filter or watch.
    func listForCallPage() -> ShellsTabModel {
        let list = ShellsTabModel(agentID: agentID, client: client, sleep: sleep)
        list.filter = .withWorkers
        list.offer = offer
        return list
    }

    /// The output of one of the tab's shells, read from the same computer.
    func outputModel(for taskID: String) -> ShellOutputModel {
        ShellOutputModel(taskID: taskID, client: client)
    }

    /// Applies one watch notice; throws when it can't be read, which closes
    /// the watch rather than apply part of it.
    func apply(notice body: Data) throws {
        let notice = try ShellsWire.decoder().decode(ShellWatchNotice.self, from: body)
        var next = state
        try next.apply(notice)
        if next != state { state = next }
    }

    private func makeWatchLoop(filter: ShellsFilter) -> WatchLoop {
        let agentID = self.agentID
        return WatchLoop(client: client, request: { [weak self] in
            (FedOperation.shellsWatch.rawValue,
             ShellsRequest.watch(agentID: agentID, filter: filter, cursor: self?.state.cursor))
        }, apply: { [weak self] body in
            guard let self, self.filter == filter else { return }
            try self.apply(notice: body)
        }, openChanged: { [weak self] open in
            guard let self, self.watchOpen != open else { return }
            self.watchOpen = open
        })
    }
}
