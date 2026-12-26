import Foundation

/// What the computers have shown not to know. An older basal refuses `changes`
/// and `only_removed` with `invalid_params`; it is then asked in the older form
/// until its session ends, since a newer basal can only come with a new one.
@MainActor
final class FlowOlderForms {
    private var wholeListsOnly: Set<String> = []
    private var removedWithLive: Set<String> = []

    func sendsChanges(_ computerID: String) -> Bool { !wholeListsOnly.contains(computerID) }
    func readsOnlyRemoved(_ computerID: String) -> Bool { !removedWithLive.contains(computerID) }
    func refusedChanges(_ computerID: String) { wholeListsOnly.insert(computerID) }
    func refusedOnlyRemoved(_ computerID: String) { removedWithLive.insert(computerID) }

    func sessionEnded(_ computerID: String) {
        wholeListsOnly.remove(computerID)
        removedWithLive.remove(computerID)
    }
}

/// The flow watches of one stretch in front: one per computer, from the moment
/// a page of the flows shows until it goes away or its filter changes. It
/// decides when a list has to be read all the same.
@MainActor
final class FlowWatches {
    /// What the model does for the watches.
    struct Handlers {
        /// The watch's request, from what the computer is known to take.
        let params: (FlowsModel.Computer) async -> [String: any Sendable]
        let show: (FlowsModel.Computer, FlowOverview, [FlowSummary]) -> Void
        let openChanged: (FlowsModel.Computer, Bool) -> Void
        let read: (FlowsModel.Computer) async -> Void
    }

    /// The least time between two reads that hints start.
    static let hintGap: Duration = .seconds(10)
    /// How long the first list is awaited from the watch before it is read.
    static let patience: Duration = .seconds(10)

    private let computers: [FlowsModel.Computer]
    private let older: FlowOlderForms
    private let handlers: Handlers
    private let loops = ComputerWatchLoops()
    private let pacer: NoticeReadPacer
    private var states: [Int: FlowWatchState] = [:]
    private var reading: Set<Int> = []
    /// The computers whose watch has sent something, or won't for now.
    private var settled: Set<Int> = []
    private var waiting: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(computers: [FlowsModel.Computer], older: FlowOlderForms, handlers: Handlers,
         pacer: NoticeReadPacer = NoticeReadPacer(gap: hintGap)) {
        self.computers = computers
        self.older = older
        self.handlers = handlers
        self.pacer = pacer
    }

    private func index(_ computerID: String) -> Int? { computers.firstIndex { $0.id == computerID } }

    func isOpen(_ computerID: String) -> Bool { index(computerID).map(loops.isOpen) ?? false }

    /// Keeps the watches until the calling task ends.
    func run() async {
        let patience = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            self?.settleAll()
        }
        await loops.run(Array(computers.indices)) { index, openChanged in
            let computer = computers[index]
            return WatchLoop(client: computer.client, request: { [handlers] in
                (FedOperation.flowOverviewWatch.rawValue, await handlers.params(computer))
            }, apply: { [weak self] body in
                try self?.receive(body, from: index)
            }, openChanged: { [weak self] open in
                openChanged(open)
                if open { self?.states[index] = FlowWatchState() }
                self?.handlers.openChanged(computer, open)
            }, onError: { [weak self] error in
                if (error as? ManagementWatchEnd)?.reason == ManagementWatchEnd.sessionLost {
                    self?.older.sessionEnded(computer.id)
                }
                self?.settle(index)
            }, retryRefused: { [older] error, params in
                guard params["changes"] != nil, FlowRefusal.isUnknownParameter(error) else { return false }
                older.refusedChanges(computer.id)
                return true
            })
        }
        patience.cancel()
        pacer.cancel()
        settleAll()
    }

    /// Reads the lists that no watch keeps current. The first time, each watch
    /// gets the chance to send its list, so that it isn't sent twice.
    func readUnwatched() async {
        await withTaskGroup(of: Void.self) { group in
            for index in computers.indices {
                group.addTask { await self.readIfUnwatched(index) }
            }
        }
    }

    private func readIfUnwatched(_ index: Int) async {
        if !settled.contains(index) {
            await withCheckedContinuation { waiting[index, default: []].append($0) }
        }
        guard !Task.isCancelled, !reading.contains(index) else { return }
        guard !loops.isOpen(index) || loops.coverage.needsRead(index) && !pacer.isWaiting(index) else { return }
        await read(index)
    }

    private func read(_ index: Int) async {
        reading.insert(index)
        await handlers.read(computers[index])
        reading.remove(index)
        // A hint that came during the read isn't answered by it.
        if loops.isOpen(index), loops.coverage.pendingHint(index) != nil { readForHint(index) }
    }

    private func readForHint(_ index: Int) {
        pacer.noticed(index) { [weak self] in
            guard let self, loops.coverage.pendingHint(index) != nil, !reading.contains(index) else { return }
            reading.insert(index)
            Task { await self.read(index) }
        }
    }

    /// The hint that a read started now will answer.
    func pendingHint(_ computerID: String) -> UInt64? { index(computerID).flatMap(loops.coverage.pendingHint) }

    /// Notes that a list was read, which also lets a watch that had no session
    /// try again.
    func listRead(_ computerID: String, through hint: UInt64?) {
        guard let index = index(computerID) else { return }
        loops.coverage.answered(index, through: hint)
        loops.computerAnswered(index)
    }

    private func receive(_ body: Data, from index: Int) throws {
        switch try states[index, default: FlowWatchState()].receive(body) {
        case let .show(overview, named):
            loops.coverage.answered(index, through: loops.coverage.pendingHint(index))
            handlers.show(computers[index], overview, named)
        case .readList:
            loops.coverage.noticed(index)
            readForHint(index)
        case .openAnew:
            throw WatchLoop.OpenAnew()
        }
        settle(index)
    }

    private func settle(_ index: Int) {
        settled.insert(index)
        waiting.removeValue(forKey: index)?.forEach { $0.resume() }
    }

    private func settleAll() { computers.indices.forEach(settle) }
}
