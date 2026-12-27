import Foundation
import Observation

@MainActor @Observable
final class BudgetsModel {
    struct Computer: Sendable {
        let key: String
        let name: String
        let client: any ManagementClient
    }

    struct Reading: Sendable {
        let computer: Computer
        let status: BudgetStatus
        let events: [BudgetEvents.Event]
        let readAt: Date
    }

    struct Failure {
        let kind: BudgetUnavailable
        /// Nil when no computer was asked.
        let computerName: String?
    }

    let computers: [Computer]
    private(set) var reading: Reading?
    private(set) var failure: Failure?
    @ObservationIgnored private let watches = ComputerWatchLoops()
    @ObservationIgnored private var eventsByKey: [String: EventHistory] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let clock: () -> Date

    private struct EventHistory {
        var after: String?
        var rows: [BudgetEvents.Event] = []
    }

    init(computers: [Computer], reading: Reading? = nil, failure: Failure? = nil,
         clock: @escaping () -> Date = { Date() }) {
        self.computers = computers
        self.reading = reading
        self.failure = failure
        self.clock = clock
    }

    /// Picks one complete fleet snapshot. Ties keep pairing order, including
    /// when none of the answering computers has synced yet.
    nonisolated static func newest(_ statuses: [(Int, BudgetStatus)]) -> (Int, BudgetStatus)? {
        statuses.min { left, right in
            let a = left.1.syncedAtMs ?? .min
            let b = right.1.syncedAtMs ?? .min
            return a == b ? left.0 < right.0 : a > b
        }
    }

    func refresh() async {
        generation += 1
        let ticket = generation
        let results = await withTaskGroup(of: (Int, Result<BudgetStatus, BudgetUnavailableError>).self) { group in
            for (index, computer) in computers.enumerated() {
                group.addTask {
                    do { return (index, .success(try await computer.client.budgetStatus())) }
                    catch { return (index, .failure(.init(kind: BudgetUnavailable(error: error)))) }
                }
            }
            var results: [(Int, Result<BudgetStatus, BudgetUnavailableError>)] = []
            for await result in group { results.append(result) }
            return results
        }
        guard !Task.isCancelled, generation == ticket else { return }

        let statuses = results.compactMap { index, result in (try? result.get()).map { (index, $0) } }
        guard let (index, status) = Self.newest(statuses) else {
            let failures = results.sorted { $0.0 < $1.0 }.compactMap { index, result -> Failure? in
                guard case let .failure(error) = result else { return nil }
                return Failure(kind: error.kind, computerName: computers[index].name)
            }
            failure = failures.first { $0.kind != .notAnswering }
                ?? failures.first ?? Failure(kind: .notAnswering, computerName: nil)
            if failure?.kind != .notAnswering { reading = nil }
            return
        }

        for (index, _) in statuses { watches.computerAnswered(index) }
        let computer = computers[index]
        let readAt = clock()
        let held = eventsByKey[computer.key] ?? EventHistory()
        // Show the readings without waiting for the event history to catch up.
        reading = Reading(computer: computer, status: status, events: held.rows, readAt: readAt)
        failure = nil
        // Without a limit the page has no list of reached ones.
        guard !status.hasNoLimits else { return }
        let history = await readEvents(of: computer.client, starting: held)
        guard !Task.isCancelled, generation == ticket else { return }
        eventsByKey[computer.key] = history
        reading = Reading(computer: computer, status: status, events: history.rows, readAt: readAt)
    }

    func follow() async {
        let (hints, enqueue) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { enqueue.finish() }
        await withDiscardingTaskGroup { group in
            group.addTask { await self.watchAll(enqueue: enqueue) }
            group.addTask { await self.pollUnwatched(enqueue: enqueue) }
            await refresh()
            for await _ in hints {
                await ManagementReadPriority.withBackground { await self.refresh() }
            }
            group.cancelAll()
        }
    }

    private func watchAll(enqueue: AsyncStream<Void>.Continuation) async {
        await watches.run(Array(computers.indices)) { index, opened in
            let client = computers[index].client
            return WatchLoop(client: client,
                request: { (FedOperation.spendLimitsSubscribe.rawValue, [:]) },
                apply: { data in
                    _ = try BudgetWire.decode(BudgetNotice.self, from: data)
                    enqueue.yield(())
                }, openChanged: { open in
                    opened(open)
                    // The first reading may have been over before the watch was open, and a decision between the two is announced to
                    // nobody. An older tracker isn't read twice for that: its whole answer is large.
                    if !open { enqueue.yield(()) } else { Task { if await client.hasBudgetScreenReads() { enqueue.yield(()) } } }
                })
        }
    }

    private func pollUnwatched(enqueue: AsyncStream<Void>.Continuation) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            if computers.indices.contains(where: { !watches.isOpen($0) }) { enqueue.yield(()) }
        }
    }

    private func readEvents(of client: any ManagementClient, starting held: EventHistory) async -> EventHistory {
        var history = held
        var retriedCursor = false
        while !Task.isCancelled {
            let page: BudgetEvents
            do {
                if history.after == nil, await client.hasBudgetScreenReads() {
                    page = try await client.newestBudgetEvents()
                    history = EventHistory(after: page.through, rows: page.rows)
                    return history
                }
                page = try await client.budgetEvents(after: history.after)
            } catch {
                // A tracker can reset its ledger. Only a cursor refusal warrants
                // dropping the cursor and starting over from the first page.
                guard !retriedCursor, history.after != nil, error.managementCode == "invalid_request" else {
                    return history
                }
                retriedCursor = true
                history = EventHistory()
                continue
            }
            guard let last = page.rows.last, last.cursor != history.after else { return history }
            history.after = last.cursor
            history.rows = Array((history.rows + page.rows).suffix(BudgetWire.shownEvents))
            if last.cursor == page.through { return history }
        }
        return history
    }
}

private struct BudgetUnavailableError: Error {
    let kind: BudgetUnavailable
}
