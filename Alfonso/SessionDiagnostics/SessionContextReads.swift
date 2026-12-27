import Foundation
import Observation

/// What Magic Context says about one session, kept current while the session
/// details page is on screen: what fills the context, and why the prompt was
/// rebuilt at the steps that lost their cache.
///
/// The cache-steps store decides when anything changed. The page hands this
/// store the session's steps whenever they change (`noteSteps`), and `run()`,
/// called from the page's task, answers:
///
/// - The breakdown is read once when the page opens, and again only when a
///   newer step arrives, at most once every `minimumInterval`. A reply that
///   says nothing changed keeps what is shown.
/// - Rewritten steps attributed to a changed view are sent to `context.cache_why`,
///   at most `MagicContextReads.maxViewsPerCall` distinct versions per call.
///   A version the computer answered for, including a missing one, is never
///   asked about again. A lasting refusal stops further reason reads.
///
/// Everything stops when the page's task is cancelled.
@MainActor @Observable
final class SessionContextReads {
    /// What the context card shows.
    enum Breakdown: Equatable {
        /// Not read yet.
        case loading
        /// Magic Context manages the session and measured it.
        case managed(TokenBreakdown)
        /// Magic Context doesn't manage the session.
        case unmanaged
        /// Magic Context won't break this session down: the read is refused,
        /// not offered, or behind an index the computer hasn't built. The code
        /// is the computer's refusal when it sent one.
        case unavailable(code: String?)
        /// Nobody has written in the chat since it was imported or moved to this
        /// computer. Magic Context takes it over with its next message.
        case waitsForNextMessage
        /// The read failed in a way a later one may not.
        case failed
    }

    private(set) var breakdown: Breakdown = .loading
    /// Magic Context's own reason for a ``breakdown`` that isn't there. It only says why; the reads go by the refusal's code.
    private(set) var reason: RefusalReason?
    /// Magic Context's decision for each history view it explained.
    private(set) var reasons: [UInt64: CacheWhyDecision] = [:]
    /// Whether a lasting refusal stopped further reason reads.
    private(set) var reasonsUnavailable = false

    let harness: String
    private var runner: String?
    private let runnerProvider: @MainActor () -> String?
    let session: String
    private let client: any ManagementClient
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant

    /// The shortest time between two breakdown reads.
    static let minimumInterval: Duration = .seconds(5)

    /// The steps last handed over, oldest first as the cache-steps store keeps
    /// them.
    private var steps: [CacheStepRow] = []
    /// The newest step the last breakdown read answered for; nil before the
    /// first read and while the session has no steps.
    private var readForStep: CacheStepIdentity?
    private var hasRead = false
    private var lastReadAt: ContinuousClock.Instant?
    /// The breakdown's version, from the last reply that named one.
    private var version: String?
    /// View versions the computer already answered for.
    private var asked: Set<UInt64> = []
    /// Wakes the running `run()` when the steps change. Each run makes its
    /// own stream, because a stream whose reader was cancelled stays finished.
    private var signal: AsyncStream<Void>.Continuation?

    convenience init(
        client: any ManagementClient, runner: String, harness: String, session: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.init(client: client, runnerProvider: { runner }, harness: harness, session: session, sleep: sleep, now: now)
    }

    init(
        client: any ManagementClient, runnerProvider: @escaping @MainActor () -> String?, harness: String, session: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.client = client
        self.harness = harness
        self.runnerProvider = runnerProvider
        self.runner = runnerProvider()
        self.session = session
        self.sleep = sleep
        self.now = now
    }

    /// The session's steps changed. Cheap: it only wakes `run()`.
    func noteSteps(_ steps: [CacheStepRow]) {
        self.steps = steps
        signal?.yield()
    }

    /// Reads, then follows step changes until the calling task is cancelled.
    func run() async {
        // Cache steps can arrive before runnerProvider supplies the session's
        // confirmed runner. Keep the context loading while waiting for that identity.
        if runner == nil {
            for await confirmed in Observations({ @MainActor in self.runnerProvider() }) {
                guard !Task.isCancelled else { return }
                if let confirmed { runner = confirmed; break }
            }
        }
        guard runner != nil, !Task.isCancelled else { return }
        let (changes, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.signal = signal
        defer {
            signal.finish()
            self.signal = nil
        }
        await refresh()
        for await _ in changes {
            if Task.isCancelled { return }
            await refresh()
        }
    }

    /// Refusals the computer will repeat however often it is asked: the read
    /// isn't offered or allowed, the session can't be named this way, or the
    /// index the read needs isn't built.
    nonisolated static let lastingRefusals: Set<String> = [
        "app_op_unavailable", "invalid_params", "session_runner_mismatch",
        "session_not_found", "session_ambiguous", "not_permitted",
    ]

    nonisolated static func isLasting(_ error: any Error) -> Bool {
        if ManagementCallError.isPermanentRefusal(error) { return true }
        if let code = error.managementCode { return lastingRefusals.contains(code) }
        return false
    }

    /// The newest step the page holds, by when it happened.
    private var newestStep: CacheStepRow? {
        steps.max { $0.occurredAtMs < $1.occurredAtMs }
    }

    private func refresh() async {
        await readBreakdownIfNewer()
        if Task.isCancelled { return }
        await explainBusts()
    }

    // MARK: Breakdown

    private func readBreakdownIfNewer() async {
        guard let runner else { return }
        guard !hasRead || newestStep?.identity != readForStep else { return }
        if let lastReadAt {
            let wait = Self.minimumInterval - (now() - lastReadAt)
            if wait > .zero {
                do { try await sleep(wait) } catch { return }
                if Task.isCancelled { return }
            }
        }
        // Steps that arrived during the wait are covered by this read.
        let step = newestStep?.identity
        lastReadAt = now()
        do {
            let reply = try await client.magicContextTokenBreakdown(
                runner: runner, harness: harness, session: session, ifVersion: version)
            hasRead = true
            readForStep = step
            if reply.isUnchanged { return }
            version = reply.version
            guard let row = reply.row else { return }
            breakdown = row.isManaged ? .managed(row) : .unmanaged
            reason = nil
        } catch {
            if Task.isCancelled || error.isCancellation { return }
            hasRead = true
            readForStep = step
            if MagicContextReads.waitsForNextMessage(error) {
                breakdown = .waitsForNextMessage
            } else if Self.isLasting(error) {
                breakdown = .unavailable(code: error.managementCode)
            } else if case .managed = breakdown {
                // A transient failure keeps the breakdown already shown.
            } else {
                breakdown = .failed
            }
            if case .managed = breakdown { reason = nil } else { reason = RefusalReason(error, from: MagicContextReads.moduleID) }
        }
    }

    // MARK: Reasons

    /// Distinct rewritten history views the computer hasn't answered for yet.
    var unexplainedViews: [UInt64] {
        var seen = asked
        return steps.compactMap { step in
            guard step.cause == "view_changed",
                  SessionDiagnosticsPresentation.Verdict(step.verdict).isRewritten,
                  let version = step.viewVersion, version <= MagicContextReads.maxWireViewVersion,
                  seen.insert(version).inserted else { return nil }
            return version
        }
    }

    private func explainBusts() async {
        guard let runner else { return }
        guard !reasonsUnavailable else { return }
        var pending = unexplainedViews
        while !pending.isEmpty, !Task.isCancelled {
            let batch = Array(pending.prefix(MagicContextReads.maxViewsPerCall))
            pending.removeFirst(batch.count)
            let reply: CacheWhyReply
            do {
                reply = try await client.magicContextCacheWhy(
                    runner: runner, harness: harness, session: session,
                    views: batch)
            } catch {
                // The steps stay unexplained and are asked about again when
                // the next step arrives. A refusal the computer will repeat
                // stops the asking, and the steps keep their own verdicts.
                if Self.isLasting(error) {
                    reasonsUnavailable = true
                }
                return
            }
            guard reply.state == "ready" else { return }
            for decision in reply.decisions {
                guard batch.contains(decision.viewVersion) else { continue }
                reasons[decision.viewVersion] = decision
            }
            // Also mark missing or omitted versions answered, so an incomplete
            // reply cannot make the page ask about the same view forever.
            asked.formUnion(batch)
        }
    }
}
