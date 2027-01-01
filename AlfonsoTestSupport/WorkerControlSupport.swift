import Foundation
import SignedKit
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// Time that moves only when the test says so.
@MainActor
final class WorkerTestClock {
    private(set) var now: Int64 = 0
    private var waits: [UUID: (until: Int64, wake: CheckedContinuation<Void, any Error>)] = [:]

    /// How many are waiting now.
    var waiting: Int { waits.count }
    /// The earliest time that somebody waits for.
    var nextWake: Int64? { waits.values.map(\.until).min() }

    var timing: WorkerControl.Timing {
        WorkerControl.Timing(now: { self.now }, wait: { try await self.wait(until: $0) })
    }

    private func wait(until time: Int64) async throws {
        try Task.checkCancellation()
        guard time > now else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waits[id] = (time, $0) }
        } onCancel: {
            Task { @MainActor in self.waits.removeValue(forKey: id)?.wake.resume(throwing: CancellationError()) }
        }
    }

    func advance(by milliseconds: Int64) async {
        now += milliseconds
        for (id, wait) in waits where wait.until <= now {
            waits[id] = nil
            wait.wake.resume()
        }
        await WatchTestSupport.settle()
    }
}

/// A computer with one Fonso's work and a worker that can be controlled. It answers from a script and writes down what it was asked.
actor WorkerComputer: ManagementCatalogSource, GrantBatchSessionSnapshot {
    enum Answer: Sendable {
        case body(Data)
        case refused(code: String, retryAfter: Int64? = nil)
        /// The connection ends without an answer. The effect is what the connection remembers the change by.
        case lost(effect: String? = nil)
        /// Answers only when the test calls `release`.
        case held
    }

    /// Which session is open, or none.
    nonisolated let session = Mutex<UInt64?>(1)
    private var provides: Bool
    private let listsChange: Bool?
    private var details: Data
    private var states: [Answer]
    private var changes: [Answer]
    /// What the connection's record says about a lost change.
    private var record: Answer?
    private var held: [CheckedContinuation<Answer, Never>] = []
    private var observers: [AsyncStream<Void>.Continuation] = []

    private(set) var asked: [String] = []
    private(set) var sent: [[String: String]] = []
    private(set) var lookups: [String] = []
    private(set) var detailReads = 0
    /// Whether the last change that was handed over may still leave the phone.
    private(set) var mayLeave: (@Sendable () -> Bool)?

    init(provides: Bool = true, listsChange: Bool? = true, details: Data = Data(#"{"work":[],"timeline":{"events":[]}}"#.utf8),
         states: [Answer] = [], changes: [Answer] = [], record: Answer? = nil) {
        self.provides = provides
        self.listsChange = listsChange
        self.details = details
        self.states = states
        self.changes = changes
        self.record = record
    }

    nonisolated func presenceSessionSerial() -> UInt64? { session.withLock { $0 } }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        let (stream, observer) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        observers.append(observer)
        observer.yield()
        return stream
    }

    func connect(_ serial: UInt64?) {
        session.withLock { $0 = serial }
        for observer in observers { observer.yield() }
    }

    func moduleProvides(_ capability: String, module: String) async -> Bool {
        provides && capability == "worker-control/v1" && module == FedManagementClient.moduleID
    }

    func listsOperation(_ method: String) async -> Bool? { method == FedOperation.workerControl.rawValue ? listsChange : nil }

    func setDetails(_ details: Data) { self.details = details }
    func addStates(_ more: Answer...) { states += more }
    func addChanges(_ more: Answer...) { changes += more }

    /// How many calls wait for `release`.
    var holding: Int { held.count }
    /// Answers the call that has waited longest, or the next one if it isn't here yet: a button can say what it does before its call leaves.
    func release(_ answer: Answer) async {
        let end = ContinuousClock.now + .seconds(60)
        while held.isEmpty, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        guard !held.isEmpty else { Issue.record("no call came to be answered"); return }
        held.removeFirst().resume(returning: answer)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentDetails:
            detailReads += 1
            return details
        case .workerControlState:
            #expect(Set(params.keys) == ["worker"])
            asked.append(params["worker"] as? String ?? "")
            return try await take(states.isEmpty ? .lost() : states.removeFirst())
        default:
            throw ManagementCallError(message: "Unexpected \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.workerControl.rawValue)
        sent.append(params.compactMapValues { $0 as? String })
        mayLeave = dispatchAllowed
        let answer = changes.isEmpty ? .lost() : changes.removeFirst()
        do {
            return ManagementTrackedReply(body: try await take(answer), effect: "effect")
        } catch let lost as LostReply {
            throw ManagementTrackedCallError(effect: lost.effect, underlying: FedFailure.disconnected)
        } catch {
            throw ManagementTrackedCallError(effect: "effect", underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(effect)
        guard let record else { throw FedSettledOutcomeError.unknownEffect }
        return try await take(record)
    }

    private struct LostReply: Error { let effect: String? }

    private func take(_ answer: Answer) async throws -> Data {
        switch answer {
        case .body(let body): return body
        case let .refused(code, retryAfter):
            throw ManagementCallError(message: "Never shown", code: code,
                                      detail: ManagementCallError.decodeDetail(retryAfter.map { ["retry_after_ms": $0] }))
        case .lost(let effect): throw LostReply(effect: effect)
        case .held: return try await take(await withCheckedContinuation { held.append($0) })
        }
    }
}

extension WorkerComputer.Answer {
    /// The answer to `worker.control_state`, or with only a state that to `worker.control`.
    static func state(_ state: String, of worker: String = "bg_one", _ actions: [String]? = nil, by owner: String? = nil,
                      loses: (commits: Int, uncommitted: Bool)? = nil, refusal: String? = nil) -> Self {
        var body: [String: Any] = ["worker": worker, "state": state]
        body["actions"] = actions
        body["paused_by"] = owner
        body["cancel_loses"] = loses.map { ["commits": $0.commits, "uncommitted": $0.uncommitted] }
        body["refusal"] = refusal.map { ["code": $0, "message": "Never shown"] }
        // Only made of the values above, so it can always be written.
        return .body((try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }
}

enum WorkerWork {
    /// The answer to `agent.details` with one mason in it.
    static func details(status: String = "running", executions: [String?] = ["bg_one"], extra: [String: Any] = [:]) throws -> Data {
        var entry: [String: Any] = [
            "id": "wi_one", "kind": "mason", "status": status, "title": "Measure the lower loop again",
            "prompt": "Walk the lower loop on the map again and measure it. Take the way behind the boathouse, which is open since Monday.",
            "model": "anthropic/claude-opus-5.6", "variant": "high", "startedAtMs": 1_731_326_400_000,
            "executions": executions.map { id in
                var execution: [String: Any] = ["runner": "broca", "rawSession": "s", "runIds": [String]()]
                execution["executionId"] = id
                return execution
            },
        ]
        if status == "delivered" { entry["endedAtMs"] = 1_731_330_600_000 }
        entry.merge(extra) { $1 }
        return try JSONSerialization.data(withJSONObject: ["work": [entry], "timeline": ["events": [Any]()]])
    }

    static func entry(status: String = "running", executions: [String?] = ["bg_one"], extra: [String: Any] = [:]) throws -> AgentWorkEntry {
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: details(status: status, executions: executions, extra: extra))
        return try #require(page.work.first)
    }
}
