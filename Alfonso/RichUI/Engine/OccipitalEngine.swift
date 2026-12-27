import Foundation

/// The process-wide scheduler owns exactly two serial workers. A deadline ends
/// the wait, not the work: only the worker's completion frees its slot.
actor OccipitalEngine {
    static let shared = OccipitalEngine()
    static let phoneTextMetrics = OccipitalMetricsFactory(make: { RichTextMetricsProvider() })
    static let toolTextMetrics = OccipitalMetricsFactory(make: { RichTextMetricsProvider(typography: .tool) })
    #if DEBUG
    /// Replay tests need their own metrics without changing the shared engine
    /// that app startup configures for drawing.
    static func isolatedForTesting() -> OccipitalEngine { OccipitalEngine() }

    @discardableResult
    func swapMetricsForTesting(_ factory: OccipitalMetricsFactory) -> OccipitalMetricsFactory {
        let previous = metricsFactory
        metricsFactory = factory
        return previous
    }
    #endif
    static let preparationBudget: Duration = {
        #if DEBUG
        // The full check runs on machines much slower than an iPhone, where a page would fall back to plain text by chance.
        if let text = ProcessInfo.processInfo.environment["ALFONSO_PREPARATION_BUDGET_MS"], let value = Int(text) { return .milliseconds(value) }
        #endif
        return .milliseconds(250)
    }()
    /// A live revision's measurements share the chunk's deadline rather than
    /// starting a fresh budget for each inline component or block.
    @TaskLocal static var preparationDeadline: ContinuousClock.Instant?
    #if DEBUG
    /// Turns preparation deadlines off for one task and the tasks it starts.
    /// In the app only RichReplyStream sets it, around its own preparations,
    /// when a test has set that stream's `preparesWithoutDeadlineForTesting`;
    /// a test can also set it around preparations of its own. Every other
    /// preparation, on this engine or any other, keeps its budget.
    @TaskLocal static var deadlinesOffForTesting = false
    #endif

    /// Whether `deadline` has passed for the calling task's preparation.
    static func hasPassed(_ deadline: ContinuousClock.Instant) -> Bool {
        #if DEBUG
        if deadlinesOffForTesting { return false }
        #endif
        return ContinuousClock.now >= deadline
    }

    /// The deadline the calling task's preparation is held to: `deadline`,
    /// or none when a test turned deadlines off for it.
    static func enforced(_ deadline: ContinuousClock.Instant?) -> ContinuousClock.Instant? {
        #if DEBUG
        if deadlinesOffForTesting { return nil }
        #endif
        return deadline
    }

    private struct Job {
        let id: UUID
        let deadline: ContinuousClock.Instant?
        let slot: Int?
        let work: @Sendable (OccipitalWorker) -> OccipitalExecution
    }

    private let workers = (0..<2).map {
        OccipitalWorker(index: $0)
    }
    private var metricsFactory = OccipitalMetricsFactory(make: { OccipitalFixedMetrics() })
    private var busy: Set<Int> = []
    private var pending: [Job] = []
    private var waiters: [UUID: CheckedContinuation<OccipitalExecution, Never>] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]
    private var scopes: Set<OccipitalChatScope> = []
    private var streams: [UUID: Int] = [:]
    private var nextStreamSlot = 0

    private init() {}

    func openChat(deadline: ContinuousClock.Instant? = nil) async -> OccipitalPreparation<OccipitalChatScope> {
        let deadline = Self.enforced(deadline)
        let scope = OccipitalChatScope()
        let result = await schedule(deadline: deadline) { worker in
            let result = worker.open(scope)
            // A timed-out open may still finish after its caller has left.
            // Free it on the same worker, after creation, never before it.
            if let deadline, ContinuousClock.now >= deadline { _ = worker.close(scope) }
            return result
        }
        if let reason = result.legacyReason {
            Task { await self.closeChat(scope) }
            return .legacy(reason)
        }
        scopes.insert(scope)
        return .ready(scope)
    }

    func closeChat(_ scope: OccipitalChatScope) async {
        scopes.remove(scope)
        // Queued preparations must not resurrect a closed account. Active calls
        // keep their own strong account references until their worker returns.
        _ = await schedule(deadline: nil) { $0.close(scope) }
    }

    /// The factory runs once on each worker, never on the caller's executor.
    /// Replacing it affects subsequent preparations without sharing text stacks.
    func setMetricsProvider(_ factory: @escaping @Sendable () -> any OccipitalMetricsProvider) {
        metricsFactory = OccipitalMetricsFactory(make: factory)
    }

    /// Switches every worker to the phone's real text metrics: each worker
    /// builds its own TextKit measurer the next time it measures. The fixed
    /// metrics stay the default because the language library's recorded call
    /// samples use them, and EngineVectorTests replays those samples.
    func useRichTextMetrics(typography: RichTextTypography = .reply) {
        metricsFactory = typography == .tool ? Self.toolTextMetrics : Self.phoneTextMetrics
    }

    /// A reply request is one preparation, including all chunk, finish, event
    /// and measurement steps. No Rust session escapes that worker invocation.
    func prepare(_ request: OccipitalRequest, in scope: OccipitalChatScope? = nil,
                 textMetrics: OccipitalMetricsFactory? = nil) async -> OccipitalExecution {
        if let scope, !scopes.contains(scope) { return OccipitalExecution(legacy: .closedChat) }
        if case .reply = request, scope == nil { return OccipitalExecution(legacy: .closedChat) }
        let deadline = Self.enforced(min(Self.preparationDeadline ?? .now + Self.preparationBudget,
                                         ContinuousClock.now + Self.preparationBudget))
        let factory = textMetrics ?? metricsFactory
        return await schedule(deadline: deadline) { $0.perform(request, scope: scope, factory: factory, deadline: deadline) }
    }

    /// A live reply keeps its library handle on one serial worker. Only its
    /// identifier crosses executors; each chunk has the same deadline as a row
    /// preparation, including time spent waiting for that worker.
    func openReplyStream(
        stamp: String, layout: String, in scope: OccipitalChatScope,
        deadline: ContinuousClock.Instant? = nil
    ) async -> OccipitalPreparation<UUID> {
        guard scopes.contains(scope) else { return .legacy(.closedChat) }
        let id = UUID()
        let slot = nextStreamSlot
        nextStreamSlot = (nextStreamSlot + 1) % workers.count
        streams[id] = slot
        let result = await schedule(deadline: deadline ?? .now + Self.preparationBudget, slot: slot) {
            $0.openStream(id, stamp: stamp, layout: layout, scope: scope)
        }
        if let reason = result.legacyReason {
            Task { await self.closeReplyStream(id) }
            return .legacy(reason)
        }
        return .ready(id)
    }

    func appendReplyStream(_ id: UUID, bytes: Data, deadline: ContinuousClock.Instant? = nil) async -> OccipitalExecution {
        guard let slot = streams[id] else { return OccipitalExecution(legacy: .closedChat) }
        return await schedule(deadline: deadline ?? .now + Self.preparationBudget, slot: slot) {
            $0.appendStream(id, bytes: bytes)
        }
    }

    func closeReplyStream(_ id: UUID) async {
        guard let slot = streams.removeValue(forKey: id) else { return }
        _ = await schedule(deadline: nil, slot: slot) { $0.closeStream(id) }
    }

    /// `tail` is the text no chunk has sent yet, up to the whole reply.
    func finishReplyStream(_ id: UUID, tail: Data = Data(), deadline: ContinuousClock.Instant? = nil) async -> OccipitalExecution {
        guard let slot = streams[id] else { return OccipitalExecution(legacy: .closedChat) }
        let result = await schedule(deadline: deadline ?? .now + Self.preparationBudget, slot: slot) {
            $0.finishStream(id, tail: tail)
        }
        Task { await self.closeReplyStream(id) }
        return result
    }

    private func schedule(
        deadline: ContinuousClock.Instant?,
        slot: Int? = nil,
        work: @escaping @Sendable (OccipitalWorker) -> OccipitalExecution
    ) async -> OccipitalExecution {
        let deadline = Self.enforced(deadline)
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
            pending.append(Job(id: id, deadline: deadline, slot: slot, work: work))
            if let deadline {
                timers[id] = Task {
                    do { try await Task.sleep(until: deadline, clock: .continuous) }
                    catch { return }
                    expire(id)
                }
            }
            drain()
        }
    }

    private func expire(_ id: UUID) {
        timers.removeValue(forKey: id)
        pending.removeAll { $0.id == id }
        waiters.removeValue(forKey: id)?.resume(returning: OccipitalExecution(legacy: .timeout))
    }

    private func drain() {
        for slot in workers.indices where !busy.contains(slot) {
            guard let index = pending.firstIndex(where: { $0.slot == nil || $0.slot == slot }) else { continue }
            let job = pending.remove(at: index)
            if let deadline = job.deadline, ContinuousClock.now >= deadline {
                expire(job.id)
                // Retry the same free slot rather than leave live work waiting
                // behind a preparation whose deadline already passed.
                drain()
                return
            }
            busy.insert(slot)
            workers[slot].submit(job.work) { result in
                Task { await self.finished(job, slot: slot, result: result) }
            }
        }
    }

    private func finished(_ job: Job, slot: Int, result: OccipitalExecution) {
        busy.remove(slot)
        timers.removeValue(forKey: job.id)?.cancel()
        if let continuation = waiters.removeValue(forKey: job.id) {
            let expired = job.deadline.map { ContinuousClock.now >= $0 } ?? false
            continuation.resume(returning: expired ? OccipitalExecution(legacy: .timeout) : result)
        }
        drain()
    }

    /// Exercises the real scheduler with deterministic slow work; library calls
    /// are too fast to test occupied timeout slots reliably.
    func exerciseWorker(_ work: @escaping @Sendable () -> Void) async -> OccipitalExecution {
        await schedule(deadline: ContinuousClock.now.advanced(by: Self.preparationBudget)) { _ in
            work()
            return OccipitalExecution(calls: [])
        }
    }
}
