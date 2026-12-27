import Foundation
import Observation

/// Keeps check attempts across page visits. Pages own the refresh and check tasks;
/// reading the store's rows starts no work.
@MainActor
@Observable
final class DiagnosticsComputerStore {
    struct Sources {
        let account: UUID?
        let computers: [DiagnosticsComputerSource]
    }

    private struct Route: Equatable {
        let session: DiagnosticsReadySession
        let path: FedManagementClient.ConnectionPath

        var isDirect: Bool { path == .lanDirect || path == .wanDirect }
    }

    private struct Attempt {
        let id = UUID()
        var kind: DiagnosticsConnectionAttempt.Kind
        var outcome: DiagnosticsConnectionAttempt.Outcome
        var time: Date
        var directRoute: Route?

        var fact: DiagnosticsConnectionAttempt {
            .init(kind: kind, outcome: outcome, time: time, isCurrentDirectConnection: directRoute != nil)
        }
    }

    private struct Entry {
        let identity: ObjectIdentifier
        var reading: DiagnosticsComputerReading?
        var route: Route?
        var attempt: Attempt?
    }

    private let sources: () -> Sources
    private let computers: ComputersModel
    private let now: () -> Date
    private var account: UUID?
    private var entries: [String: Entry] = [:]
    @ObservationIgnored private var reads: [String: UUID] = [:]

    init(computers: ComputersModel, sources: @escaping () -> Sources, now: @escaping () -> Date = Date.init) {
        self.computers = computers
        self.sources = sources
        self.now = now
    }

    convenience init(computers: ComputersModel, environment: AppEnvironment) {
        self.init(computers: computers, sources: { [weak environment] in
            guard let environment, let account = try? environment.deletionGate.activeGeneration() else {
                return Sources(account: nil, computers: [])
            }
            return Sources(account: account, computers: environment.computerClients.map(DiagnosticsComputerSource.live))
        })
    }

    var rows: [DiagnosticsComputerFacts] {
        let current = sources()
        return current.computers.map { source in
            let status = computers.computers.first { $0.key == source.key }
            let entry = current.account == account && entries[source.key]?.identity == source.identity
                ? entries[source.key] : nil
            let live: DiagnosticsComputerFacts.LiveConnection
            if let route = entry?.route, let reading = entry?.reading {
                live = .path(route.path, localNetworkUnavailable: reading.snapshot.lanPathUnavailable)
            } else if case .notAnswering? = status?.state {
                live = .status(.notAnswering)
            } else if status?.state == .unpaired {
                live = .status(.unpaired)
            } else {
                live = .status(.notChecked)
            }
            let snapshot = entry?.reading.map { reading in
                entry?.route == nil ? ComputerConnectionSnapshot(isReady: reading.snapshot.isReady) : reading.snapshot
            }
            return DiagnosticsComputerFacts(key: source.key, name: status?.name ?? source.name,
                liveConnection: live, connectionSnapshot: snapshot, timings: entry?.reading?.timings,
                canCheckDirectConnection: entry?.route?.isDirect == true, lastAttempt: entry?.attempt?.fact)
        }
    }

    var pairingStatus: DiagnosticsStatus? { rows.isEmpty ? .notPaired : nil }

    func refresh() async {
        let current = synchronizeSources()
        guard let generation = current.account else { return }
        for source in current.computers {
            guard !Task.isCancelled else { break }
            _ = await refresh(source, account: generation)
        }
    }

    /// The page can observe its computers while open and cancel on departure.
    /// Each event rereads local state, without contacting the computer.
    func observeConnections() async {
        let current = synchronizeSources()
        guard let generation = current.account else { return }
        await withTaskGroup(of: Void.self) { group in
            for source in current.computers {
                group.addTask { [weak self] in
                    for await _ in await source.changes() {
                        guard !Task.isCancelled else { return }
                        _ = await self?.refresh(source, account: generation)
                    }
                }
            }
        }
    }

    func checkConnection(for key: String, kind: DiagnosticsConnectionAttempt.Kind = .connection) async {
        let current = synchronizeSources()
        guard !Task.isCancelled, let generation = current.account,
              let source = current.computers.first(where: { $0.key == key }),
              let entry = entries[key], entry.attempt?.outcome != .status(.checking) else { return }
        let directRoute = kind == .directConnection ? entry.route : nil
        guard kind != .directConnection || directRoute?.isDirect == true else { return }
        let attempt = Attempt(kind: kind, outcome: .status(.checking), time: now(), directRoute: directRoute)
        entries[key]?.attempt = attempt

        if directRoute != nil {
            let verified = await refresh(source, account: generation)
            guard isChecking(attempt, source: source, account: generation) else { return }
            guard verified else { interruptCheck(for: key); return }
        }
        let outcome = await source.check()
        guard isChecking(attempt, source: source, account: generation) else { return }
        let verified = if directRoute != nil { await refresh(source, account: generation) } else { true }
        guard isChecking(attempt, source: source, account: generation) else { return }
        if Task.isCancelled || !verified {
            interruptCheck(for: key)
        } else {
            entries[key]?.attempt?.outcome = outcome
            entries[key]?.attempt?.time = now()
        }
    }

    func cancelCheck(for key: String) {
        _ = synchronizeSources()
        interruptCheck(for: key)
    }

    private func interruptCheck(for key: String) {
        guard entries[key]?.attempt?.outcome == .status(.checking) else { return }
        entries[key]?.attempt?.outcome = .status(.couldntCheck)
        entries[key]?.attempt?.time = now()
        entries[key]?.attempt?.directRoute = nil
    }

    private func synchronizeSources() -> Sources {
        let current = sources()
        if account != current.account {
            account = current.account
            entries.removeAll()
            reads.removeAll()
        }
        let installed = current.computers
        for key in Array(entries.keys) where !installed.contains(where: { $0.key == key && $0.identity == entries[key]?.identity }) {
            entries[key] = nil
            reads[key] = nil
        }
        for source in installed where entries[source.key] == nil {
            entries[source.key] = Entry(identity: source.identity)
        }
        return current
    }

    private func isCurrent(_ source: DiagnosticsComputerSource, account: UUID) -> Bool {
        let current = synchronizeSources()
        return current.account == account && entries[source.key]?.identity == source.identity
    }

    private func isChecking(_ attempt: Attempt, source: DiagnosticsComputerSource, account: UUID) -> Bool {
        isCurrent(source, account: account) && entries[source.key]?.attempt?.id == attempt.id
            && entries[source.key]?.attempt?.outcome == .status(.checking)
    }

    private func refresh(_ source: DiagnosticsComputerSource, account: UUID) async -> Bool {
        guard !Task.isCancelled, isCurrent(source, account: account) else { return false }
        let read = UUID()
        reads[source.key] = read
        let reading = await source.read()
        guard !Task.isCancelled, isCurrent(source, account: account), reads[source.key] == read,
              var entry = entries[source.key] else { return false }

        if let session = reading.readySession, let path = reading.snapshot.connectedVia {
            entry.route = Route(session: session, path: path)
        } else {
            entry.route = nil
        }
        entry.reading = reading
        let lostDirectRoute = entry.attempt?.directRoute != nil && entry.attempt?.directRoute != entry.route
        if lostDirectRoute { entry.attempt?.directRoute = nil }
        entries[source.key] = entry
        if lostDirectRoute { interruptCheck(for: source.key) }
        return true
    }
}
