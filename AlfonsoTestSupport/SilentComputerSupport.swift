import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// The dial clock advances only when a test tells it to. The grace sleeper is
/// separately released so no wall-clock delay stands in for a completion.
final class ReadTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 100)
    let sleeper = ReadTestSleeper()
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
    func sleep(_ duration: Duration) async throws { try await sleeper.sleep(duration) }
}

actor ReadTestSleeper {
    private var waits: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var durations: [Duration] = []

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        durations.append(duration)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waits[id] = continuation }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func release() {
        let held = waits
        waits.removeAll()
        for continuation in held.values { continuation.resume() }
    }
    private func cancel(_ id: UUID) { waits.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
    var waiting: Bool { !waits.isEmpty }
}

/// Captures the reply at issuance, not release. Holding an old call while a
/// newer call completes therefore exercises real arrival-order inversions.
actor ReadTestComputer: ModuleRoutingClient {
    nonisolated let computerID: String?
    nonisolated let sessionID: String
    /// The chat of `sessionID`, for a test that has one.
    nonisolated let chat = ChatListComputer(lines: 1)
    nonisolated let fingerprint = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var name: String
    private var servedSession: String
    private var chatRunner: String?
    private var held: Set<String>
    private var failed: Set<String> = []
    private var waits: [String: [Int: CheckedContinuation<Void, Error>]] = [:]
    private(set) var calls: [String: Int] = [:]
    private(set) var cancellations = 0

    init(_ name: String, held: Set<String> = []) {
        self.name = name
        self.computerID = "public-key-\(name)"
        self.sessionID = "session-\(name)-\(UUID().uuidString)"
        self.servedSession = self.sessionID
        self.held = held
    }

    func hold(_ methods: Set<String>) { held = methods }
    func fail(_ methods: Set<String>) { failed = methods }
    func rename(_ name: String) { self.name = name }
    func changeSession(_ session: String) { servedSession = session }
    func serveChat(on runner: String) { chatRunner = runner }
    func count(_ method: String) -> Int { calls[method] ?? 0 }
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls[method, default: 0] += 1
        if failed.contains(method) { throw ManagementCallError(message: "read failed") }
        let number = calls[method]!
        let data = try response(method, params: params)
        if held.contains("*") || held.contains(method) {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else { waits[method, default: [:]][number] = continuation }
                }
            } onCancel: {
                Task { await self.cancel(method, number: number) }
            }
        }
        try Task.checkCancellation()
        return data
    }

    func release(_ method: String, number: Int? = nil) {
        if let number { waits[method]?.removeValue(forKey: number)?.resume() }
        else {
            let pending = waits.removeValue(forKey: method) ?? [:]
            for continuation in pending.values { continuation.resume() }
        }
    }
    func releaseAll() {
        for method in Array(waits.keys) { release(method) }
    }
    func cancelAll() {
        for (method, pending) in waits {
            for number in pending.keys { cancel(method, number: number) }
        }
    }
    private func cancel(_ method: String, number: Int) {
        if let continuation = waits[method]?.removeValue(forKey: number) {
            cancellations += 1
            continuation.resume(throwing: CancellationError())
        }
    }

    private func response(_ method: String, params: [String: any Sendable]) throws -> Data {
        switch method {
        case FedOperation.agentSessions.rawValue:
            return FleetTestReplies.data(["incarnation": "fixture", "sessions": [], "nextCursor": NSNull()])
        case FedOperation.agentSessionForHarness.rawValue:
            guard let chatRunner else { throw ManagementCallError(message: "no row", code: "not_found") }
            return FleetTestReplies.data(["agentId": name, "runner": chatRunner])
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half([[
                "agentId": name, "displayName": name, "labels": [],
                "residence": ["harness": "opencode", "state": "active", "session": servedSession],
                "avatar": ["fingerprint": fingerprint, "type": "creature.classic", "version": 2],
            ]], method: method)
        case FedOperation.agentWhereMany.rawValue:
            return FleetTestReplies.data(["agents": (params["agentIds"] as? [String] ?? []).map {
                ["agentId": $0, "known": true, "status": $0 == name ? "held_here" : "unclaimed",
                 "epoch": 1, "stale": false] as [String: Any]
            }])
        case FedOperation.agentAvatarRead.rawValue:
            return try JSONEncoder().encode(AgentAvatarReadReply(avatars: (params["agentIds"] as? [String] ?? []).map {
                AgentAvatarReadRow(agentId: $0, genome: "genome-\($0)", type: "creature.classic", version: 2)
            }))
        case FedOperation.askListPendingForUser.rawValue:
            return FleetTestReplies.data(["asks": [["requestID": name, "purpose": "decision",
                "askerSessionID": "session-\(name)", "question": "Continue?", "urgency": "normal", "askedAt": 1]]])
        case FedOperation.consentListPending.rawValue:
            return ConsentFixture.list([ConsentFixture.record(id: name, head: name)])
        case FedOperation.roomsListForUser.rawValue:
            return FleetTestReplies.data(["rooms": [["room": ["roomId": name, "title": name, "state": "active"], "headSeq": 1]]])
        case FedOperation.boardVersions.rawValue:
            return FleetTestReplies.data(["boards": []])
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }
}

@MainActor func readTestProgress(_ label: String = "controlled tasks did not make progress",
                                sourceLocation: SourceLocation = #_sourceLocation,
                                _ condition: @MainActor () async -> Bool) async throws {
    try await readTestProgress(describing: { label }, sourceLocation: sourceLocation, condition)
}

/// The same wait. What it says is only made after it has failed, so it can name how things stood then.
@MainActor func readTestProgress(describing label: @MainActor () -> String,
                                 sourceLocation: SourceLocation = #_sourceLocation,
                                 _ condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(60)) // the machines of the full check are slow
    var turn = 0
    while ContinuousClock.now < deadline {
        if await condition() { return }
        await Task.yield()
        if turn.isMultiple(of: 10) {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        turn += 1
    }
    let holds = await condition()
    #expect(holds, "\(label())", sourceLocation: sourceLocation)
    throw ReadTestFailure.noProgress
}

enum ReadTestFailure: Error { case noProgress }

enum ReadTestSurface: CaseIterable, Sendable { case fleet, asks, cards, rooms }

@MainActor final class ReadTestModel {
    let surface: ReadTestSurface
    let fleet: AgentFleetStore
    let asks: AskListViewModel
    let cards: ElicitationStore
    let rooms: RoomsViewModel
    init(_ surface: ReadTestSurface, clients: [any ManagementClient], clock: ReadTestClock) {
        self.surface = surface
        fleet = AgentFleetStore(clients: clients, now: clock.now, readSleep: clock.sleep)
        asks = AskListViewModel(clients: clients, now: clock.now, readSleep: clock.sleep)
        cards = ElicitationStore(clients: clients, now: clock.now, readSleep: clock.sleep)
        rooms = RoomsViewModel(clients: clients, now: clock.now, readSleep: clock.sleep)
    }
    func poll(fresh: Bool = false) async {
        switch surface {
        case .fleet: _ = try? await fleet.fetch(fresh: fresh)
        case .asks: _ = await asks.refresh(fresh: fresh)
        case .cards: _ = await cards.refresh(fresh: fresh)
        case .rooms:
            if fresh { await rooms.refreshRooms() }
            else { await rooms.pollTick(refreshList: true) }
        }
    }
    var ids: Set<String> {
        switch surface {
        case .fleet: Set(fleet.snapshot?.rows.map(\.agentId) ?? [])
        case .asks: Set(asks.asks.map(\.requestID))
        case .cards: Set(cards.pending.map(\.elicitationID))
        case .rooms: Set(rooms.rooms.map(\.id))
        }
    }
    var states: [Int: ComputerReadState] {
        switch surface {
        case .fleet: fleet.computerStates
        case .asks: asks.computerStates
        case .cards: cards.computerStates
        case .rooms: rooms.computerStates
        }
    }
    var unreachable: Set<Int> {
        switch surface {
        case .fleet: fleet.unreachable
        case .asks: asks.unreachableComputers
        case .cards: cards.unavailableComputers
        case .rooms: rooms.unreachableComputers
        }
    }
    var methods: [String] {
        switch surface {
        case .fleet: [FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue]
        case .asks: [FedOperation.askListPendingForUser.rawValue]
        case .cards: [FedOperation.consentListPending.rawValue]
        case .rooms: [FedOperation.roomsListForUser.rawValue]
        }
    }
}


extension ReadTestComputer {
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params)
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        try await openWatch(method, params: params)
    }

    private func openWatch(_ method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        calls[method, default: 0] += 1
        guard chatRunner != nil else { throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported) }
        return try await chat.watch(method: method, params: params)
    }
}
