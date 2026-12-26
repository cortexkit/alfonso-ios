import Foundation
import Observation

@MainActor @Observable final class CatalogInstalledStore {
    struct Computer: Sendable {
        let publicKey: String
        let client: any ManagementClient & AnyObject

        var clientID: ObjectIdentifier { ObjectIdentifier(client) }

        func installedBinding(accountID: String) -> CatalogInstalledBinding {
            .init(accountID: accountID, computerKey: publicKey, clientID: clientID)
        }
    }

    @MainActor private final class Run {
        struct Flight {
            let id: UUID
            let hint: UInt64?
            let started: ContinuousClock.Instant
            let task: Task<Void, Never>
        }

        let accountID: String
        let computers: [Computer]
        let watches = ComputerWatchLoops()
        let pacer: NoticeReadPacer
        var flights: [Int: Flight] = [:]
        var probes: [Int: Task<Void, Never>] = [:]
        var writeProbes: [Int: Task<Void, Never>] = [:]
        var followUps: Set<Int> = []
        var task: Task<Void, Never>?

        init(accountID: String, computers: [Computer], noticeGap: Duration) {
            self.accountID = accountID
            self.computers = computers
            self.pacer = NoticeReadPacer(gap: noticeGap)
        }

        func cancel() {
            task?.cancel()
            task = nil
            pacer.cancel()
            for flight in flights.values { flight.task.cancel() }
            flights.removeAll()
            for probe in probes.values { probe.cancel() }
            probes.removeAll()
            for probe in writeProbes.values { probe.cancel() }
            writeProbes.removeAll()
            followUps.removeAll()
        }
    }

    private(set) var snapshots: [String: CatalogInstalledSnapshot] = [:]
    private(set) var reviewSupport: [CatalogInstalledBinding: CatalogReviewOffer.Support] = [:]
    /// Whether each computer that answered offers `catalog.auto_updates_set`.
    /// Missing until checked; cleared with the binding or when its read fails.
    private(set) var autoUpdatesWritable: [CatalogInstalledBinding: Bool] = [:]
    private(set) var connectionRevision = 0
    @ObservationIgnored var probeReview: ((CatalogInstalledBinding) async -> CatalogReviewOffer.Support?)?
    @ObservationIgnored var didCompleteRead: ((CatalogInstalledCompletion) -> Void)?
    /// Every shared setting a successful read reported, as it arrives, so the
    /// newest log position seen is kept even while no page is drawing.
    @ObservationIgnored var didReadAutoUpdates: ((CatalogInstalledBinding, CatalogAutoUpdates) -> Void)?
    /// Runs synchronously after any computer's answer, freshness or write
    /// availability changes, so a write still waiting to leave the phone can
    /// be stopped before the transport checks it again.
    @ObservationIgnored var didChangeAutoUpdatesSources: (() -> Void)?
    @ObservationIgnored private var active: Run?
    @ObservationIgnored private var foreground = true
    private let pollInterval: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private let waitForPoll: @Sendable (Duration) async throws -> Void

    init(pollInterval: Duration = .seconds(5),
         now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
         waitForPoll: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.pollInterval = pollInterval
        self.now = now
        self.waitForPoll = waitForPoll
    }

    /// Bind one screen task to the ordered paired list and account. Replace the task
    /// when the order, a client, or the account changes, and stop on leaving the screen.
    func run(computers: [Computer], accountID: String) async {
        guard !Task.isCancelled else { return }
        let run = begin(computers: computers, accountID: accountID)
        guard let task = run.task else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor in self.end(run) }
        }
        end(run)
    }

    /// Rebind synchronously so publishing a new computer list cannot expose the old list's facts.
    func bind(computers: [Computer], accountID: String) {
        _ = begin(computers: computers, accountID: accountID)
    }

    func setForeground(_ value: Bool) {
        guard value != foreground else { return }
        foreground = value
        guard let active else { return }
        // A sleeping phone can miss a change. Retain the same clients' last
        // answers as stale, but never their in-flight reads or watch coverage.
        bind(computers: active.computers, accountID: active.accountID)
    }

    private func begin(computers: [Computer], accountID: String) -> Run {
        let previous = active
        let run = Run(accountID: accountID, computers: computers, noticeGap: pollInterval)
        previous?.cancel()
        active = run
        reviewSupport.removeAll()
        autoUpdatesWritable.removeAll()
        var retained: [String: ObjectIdentifier] = [:]
        if previous?.accountID == accountID {
            for computer in previous?.computers ?? [] { retained[computer.publicKey] = computer.clientID }
        }
        var initial: [String: CatalogInstalledSnapshot] = [:]
        for computer in computers {
            let key = computer.publicKey
            let previousSnapshot = retained[key] == computer.clientID ? snapshots[key] : nil
            initial[key] = .init(answer: previousSnapshot?.answer,
                                 freshness: previousSnapshot?.answer == nil ? .awaitingRead : .stale,
                                 readStartedAt: previousSnapshot?.readStartedAt)
        }
        snapshots = initial
        didChangeAutoUpdatesSources?()

        guard foreground, !computers.isEmpty else { return run }
        let task = Task { await runReaders(run) }
        run.task = task
        return run
    }

    func stop() {
        let run = active
        active = nil
        run?.cancel()
        snapshots = [:]
        reviewSupport.removeAll()
        autoUpdatesWritable.removeAll()
        didChangeAutoUpdatesSources?()
    }

    /// An applied outcome needs a fresh read, not the result of a read already in progress.
    func refreshInstalled(accountID: String, computerKey: String, startedAfter outcomeAt: ContinuousClock.Instant) {
        guard let run = active, isCurrent(run), run.accountID == accountID,
              let index = run.computers.firstIndex(where: { $0.publicKey == computerKey }) else { return }
        startRead(index, in: run, startedAfter: outcomeAt)
    }

    func refreshInstalled(accountID: String, startedAfter cutoff: ContinuousClock.Instant) {
        guard let run = active, isCurrent(run), run.accountID == accountID else { return }
        for index in run.computers.indices { startRead(index, in: run, startedAfter: cutoff) }
    }

    /// Reads every computer again, ignoring any read that started before now.
    func refreshInstalled(accountID: String) {
        refreshInstalled(accountID: accountID, startedAfter: now())
    }

    private func end(_ run: Run) {
        guard active === run else { return }
        stop()
    }

    private func isCurrent(_ run: Run) -> Bool {
        active === run && run.task?.isCancelled == false
    }

    private func runReaders(_ run: Run) async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.runWatches(run) }
            if probeReview != nil {
                for (index, computer) in run.computers.enumerated() {
                    guard let source = computer.client as? any ManagementCatalogSource else { continue }
                    group.addTask { await self.followAvailability(source, at: index, in: run) }
                }
            }
            while isCurrent(run), !Task.isCancelled {
                poll(run)
                do { try await waitForPoll(pollInterval) }
                catch { break }
            }
            group.cancelAll()
        }
    }

    private func followAvailability(_ source: any ManagementCatalogSource, at index: Int, in run: Run) async {
        let binding = run.computers[index].installedBinding(accountID: run.accountID)
        let changes = await source.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true)
        for await _ in changes {
            guard !Task.isCancelled, isCurrent(run) else { break }
            connectionRevision &+= 1
            run.probes.removeValue(forKey: index)?.cancel()
            reviewSupport[binding] = nil
            run.writeProbes.removeValue(forKey: index)?.cancel()
            autoUpdatesWritable[binding] = nil
            didChangeAutoUpdatesSources?()
            if snapshots[binding.computerKey]?.freshness == .current {
                checkReviewSupport(binding, at: index, in: run)
                checkAutoUpdatesWrite(binding, at: index, in: run)
            }
        }
    }

    private func runWatches(_ run: Run) async {
        await run.watches.run(Array(run.computers.indices)) { index, openChanged in
            WatchLoop(client: run.computers[index].client, request: {
                CatalogComputerReader.installedWatchRequest()
            }, apply: { [weak self, weak run] body in
                guard let self, let run, isCurrent(run) else { return }
                _ = try CatalogComputerWire.InstalledNotice.decode(body)
                noticed(index, in: run)
            }, openChanged: openChanged)
        }
    }

    private func poll(_ run: Run) {
        for index in run.computers.indices {
            let key = run.computers[index].publicKey
            guard !run.pacer.isWaiting(index) else { continue }
            // A watch may stay quiet, so polling must retry a stuck read even if no new notices arrive.
            if run.flights[index] != nil || !run.watches.isOpen(index) || run.watches.coverage.needsRead(index)
                || snapshots[key]?.freshness == .stale {
                startRead(index, in: run, replaceStuck: true)
            }
        }
    }

    private func noticed(_ index: Int, in run: Run) {
        let key = run.computers[index].publicKey
        run.watches.coverage.noticed(index)
        if let snapshot = snapshots[key], snapshot.freshness == .current {
            snapshots[key] = .init(answer: snapshot.answer, freshness: .awaitingRead, readStartedAt: snapshot.readStartedAt)
            didChangeAutoUpdatesSources?()
        }
        run.pacer.noticed(index) { [weak self, weak run] in
            guard let self, let run, isCurrent(run), let hint = run.watches.coverage.pendingHint(index)
            else { return }
            if let flight = run.flights[index] {
                if flight.hint != hint { run.followUps.insert(index) }
            } else {
                startRead(index, in: run)
            }
        }
    }

    private func startRead(_ index: Int, in run: Run, replaceStuck: Bool = false,
                           startedAfter cutoff: ContinuousClock.Instant? = nil) {
        let clockNow = self.now
        let now = clockNow()
        if let flight = run.flights[index] {
            if let cutoff {
                guard flight.started <= cutoff else { return }
            } else {
                guard replaceStuck, now >= flight.started + .seconds(ComputerReadPolicy.stuckReadAfter) else { return }
            }
            flight.task.cancel()
        }
        // Only a read started after a notice can cover it. Clear the queued
        // follow-up now that the new read captures the latest hint.
        run.followUps.remove(index)
        let hint = run.watches.coverage.pendingHint(index)
        let id = UUID()
        let reader = CatalogComputerReader(management: run.computers[index].client)
        let task = Task { [weak self, weak run] in
            guard !Task.isCancelled else { return }
            let startedAt = clockNow()
            let answer: CatalogInstalledAnswer?
            do {
                answer = try await ManagementReadPriority.withBackground { try await reader.installed() }
            } catch {
                answer = nil
            }
            guard !Task.isCancelled, let self, let run, isCurrent(run), run.flights[index]?.id == id else { return }
            finishRead(index, in: run, through: hint, startedAt: startedAt, answer: answer)
        }
        run.flights[index] = Run.Flight(id: id, hint: hint, started: now, task: task)
    }

    private func finishRead(_ index: Int, in run: Run, through hint: UInt64?, startedAt: ContinuousClock.Instant,
                            answer: CatalogInstalledAnswer?) {
        run.flights[index] = nil
        let binding = run.computers[index].installedBinding(accountID: run.accountID)
        let key = binding.computerKey
        if let answer {
            run.watches.coverage.answered(index, through: hint)
            run.watches.computerAnswered(index)
            let freshness: CatalogInstalledSnapshot.Freshness = run.watches.coverage.needsRead(index)
                ? .awaitingRead : .current
            snapshots[key] = .init(answer: answer, freshness: freshness, readStartedAt: startedAt)
            didCompleteRead?(.init(binding: binding, startedAt: startedAt, answer: answer))
            if let setting = answer.autoUpdates { didReadAutoUpdates?(binding, setting) }
            didChangeAutoUpdatesSources?()
            if freshness == .current {
                checkReviewSupport(binding, at: index, in: run)
                checkAutoUpdatesWrite(binding, at: index, in: run)
            }
        } else {
            run.probes.removeValue(forKey: index)?.cancel()
            reviewSupport[binding] = nil
            run.writeProbes.removeValue(forKey: index)?.cancel()
            autoUpdatesWritable[binding] = nil
            let previous = snapshots[key]
            snapshots[key] = .init(answer: previous?.answer, freshness: .stale, readStartedAt: previous?.readStartedAt)
            didChangeAutoUpdatesSources?()
        }
        if isCurrent(run), run.followUps.remove(index) != nil, run.watches.coverage.pendingHint(index) != nil {
            startRead(index, in: run)
        }
    }

    // Checking review support can start a connection. Only check computers
    // that answered, and never make one wait for another's lookup.
    private func checkReviewSupport(_ binding: CatalogInstalledBinding, at index: Int, in run: Run) {
        guard let probeReview, isCurrent(run), run.probes[index] == nil, reviewSupport[binding] == nil else { return }
        run.probes[index] = Task { [weak self, weak run] in
            guard !Task.isCancelled else { return }
            let support = await ManagementReadPriority.withBackground { await probeReview(binding) }
            guard !Task.isCancelled, let self, let run, isCurrent(run) else { return }
            run.probes[index] = nil
            reviewSupport[binding] = support
        }
    }

    /// Like the review check, this runs only for a computer that answered, and
    /// only when its answer reports the shared setting: there is nothing to
    /// change otherwise. A closed connection is a definite no until it
    /// reconnects, and is never dialled just to look up an operation.
    private func checkAutoUpdatesWrite(_ binding: CatalogInstalledBinding, at index: Int, in run: Run) {
        guard isCurrent(run), run.writeProbes[index] == nil, autoUpdatesWritable[binding] == nil,
              snapshots[binding.computerKey]?.answer?.autoUpdates != nil else { return }
        let client = run.computers[index].client
        if let fed = client as? FedManagementClient, case .closed = fed.reachabilitySnapshot.state {
            autoUpdatesWritable[binding] = false
            didChangeAutoUpdatesSources?()
            return
        }
        run.writeProbes[index] = Task { [weak self, weak run] in
            guard !Task.isCancelled else { return }
            let offered = await ManagementReadPriority.withBackground {
                await client.offersCatalogOperation(FedOperation.catalogAutoUpdatesSet.rawValue)
            }
            guard !Task.isCancelled, let self, let run, isCurrent(run) else { return }
            run.writeProbes[index] = nil
            autoUpdatesWritable[binding] = offered
            didChangeAutoUpdatesSources?()
        }
    }
}
