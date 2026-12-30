import Foundation
import SubcFed
import UIKit

// MARK: - Background execution

/// The app's permission to keep running briefly after the person leaves it.
/// Production uses UIApplication's background tasks and foreground
/// notification; tests drive both by hand.
@MainActor
protocol GeminiBackgroundExecution: AnyObject {
    /// Starts one background task. `onExpiration` runs if iOS takes the time
    /// back first. Nil when the app may not run in the background now.
    func beginTask(onExpiration: @escaping @MainActor @Sendable () -> Void) -> Int?
    func endTask(_ task: Int)
    /// Calls `handler` each time the app returns to the foreground until the
    /// returned token is passed to `stopObserving`.
    func observeForeground(_ handler: @escaping @MainActor @Sendable () -> Void) -> AnyObject
    func stopObserving(_ token: AnyObject)
}

@MainActor
final class ApplicationBackgroundExecution: GeminiBackgroundExecution {
    static let shared = ApplicationBackgroundExecution()

    func beginTask(onExpiration: @escaping @MainActor @Sendable () -> Void) -> Int? {
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish call") {
            MainActor.assumeIsolated { onExpiration() }
        }
        return identifier == .invalid ? nil : identifier.rawValue
    }

    func endTask(_ task: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: task))
    }

    func observeForeground(_ handler: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { handler() } }
    }

    func stopObserving(_ token: AnyObject) {
        NotificationCenter.default.removeObserver(token)
    }
}

// MARK: - Send authority for reports

/// Routes a Gemini call's report and final writes through whichever gate
/// currently authorizes them: the live call's gate while the call runs, then
/// the end owner's own cleanup gate. Without an authority every write is
/// refused before anything is sent.
@MainActor
final class GeminiReportSender {
    private let capability: any GeminiCallCapability
    private var gate: GeminiGateState?
    private var proof: GeminiCatalogProof?

    init(capability: any GeminiCallCapability) {
        self.capability = capability
    }

    /// Writes from now on need `gate` and `proof`; nil revokes the authority.
    func authorize(_ gate: GeminiGateState?, proof: GeminiCatalogProof?) {
        self.gate = gate
        self.proof = proof
    }

    var transport: CallReportTransport {
        CallReportTransport(
            send: { [weak self] request in await self?.send(request) ?? .notSent },
            settle: { [weak self] request, effect, timeout in
                await self?.settle(request, effect: effect, timeout: timeout) ?? .unknown
            })
    }

    private func send(_ request: CallReportRequest) async -> CallReportOutcome {
        guard let gate, let proof else { return .notSent }
        let params = request.params
        do {
            let reply = try await capability.callTracked(
                method: request.method, installedSerial: proof.serial, requireCatalog: proof.stamp,
                dispatchAllowed: gate.dispatchCheck(for: proof, on: capability), makeParams: { params })
            return .reply(reply.body)
        } catch {
            return Self.outcome(of: error)
        }
    }

    private func settle(_ request: CallReportRequest, effect: String, timeout: Duration) async -> CallReportOutcome {
        guard let proof else { return .unknown }
        switch await capability.installedSettledMutation(effect: effect, method: request.method, timeout: timeout,
                                                         installedSerial: proof.serial) {
        case let .reply(body): return .reply(body)
        case let .refused(error): return .refused(GeminiCallWire.refusal(error)?.refusalClass)
        case .notSent: return .notSent
        case .indeterminate: return .indeterminate
        case .unknown: return .unknown
        }
    }

    /// Sorts a tracked call's failure for the report queue. A refusal keeps
    /// the class the computer sent; anything that may have been sent and has
    /// no answer is a lost reply.
    nonisolated static func outcome(of error: any Error) -> CallReportOutcome {
        let tracked = error as? ManagementTrackedCallError
        let underlying = tracked?.underlying ?? error
        if underlying.provedNotSent { return .notSent }
        if let refusal = GeminiCallWire.refusal(underlying) { return .refused(refusal.refusalClass) }
        if (underlying.unwrappingUndispatched as? ManagementCallError)?.malformedReply == true { return .malformedReply }
        if underlying.managementCode != nil { return .refused(nil) }
        return .lost(effect: tracked?.lostReplyEffect)
    }
}

// MARK: - End owner

/// The one owner of a Gemini call's writes after the call itself has ended,
/// scoped to its call id.
///
/// Before the computer confirmed the call, it makes at most one tracked
/// call_ended carrying only the call id, as cleanup for a token that may have
/// been minted, within five seconds of the end. After confirmation it drives
/// the report queue to its one immutable final, under the reporting cutoff
/// fixed when the call ended.
///
/// Its authority is separate from the live call's: it builds its own gate on
/// a fresh proof of the same computer and pairing, and never sends a tool
/// call, token query, speech or attach. One background task covers its work
/// for at most 25 seconds; when that time runs out, its gate closes and the
/// queue pauses until the app returns to the foreground before the cutoff.
@MainActor
final class GeminiFinalOwner {
    nonisolated static let bareEndWindow: Duration = .seconds(5)
    nonisolated static let backgroundLimit: Duration = .seconds(25)
    nonisolated static let connectionCheck: Duration = .seconds(2)

    let callID: String
    private(set) var isDone = false

    private let capability: any GeminiCallCapability
    private let pairingGeneration: UUID
    private let clock: any CallReportClock
    private let now: @Sendable () -> ContinuousClock.Instant
    private let background: any GeminiBackgroundExecution
    private var gate: GeminiGateState?
    private var task: Int?
    private var taskTimer: CallReportTimer?
    private var connectionTimer: CallReportTimer?
    private var isProving = false
    private var provenSerial: UInt64?
    private var foreground: AnyObject?
    private var invalidation: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var queue: CallReportQueue?
    private var sender: GeminiReportSender?
    private var deadline: ContinuousClock.Instant?
    private var finished: [CheckedContinuation<Void, Never>] = []

    init(callID: String, capability: any GeminiCallCapability, pairingGeneration: UUID,
         clock: any CallReportClock, now: @escaping @Sendable () -> ContinuousClock.Instant,
         background: any GeminiBackgroundExecution) {
        self.callID = callID
        self.capability = capability
        self.pairingGeneration = pairingGeneration
        self.clock = clock
        self.now = now
        self.background = background
    }

    /// Waits until this owner has nothing left to do.
    func waitUntilDone() async {
        guard !isDone else { return }
        await withCheckedContinuation { finished.append($0) }
    }

    // MARK: Before confirmation

    /// Makes the one cleanup call_ended for a call that may hold a minted
    /// token. It goes out only through a fresh gate on a positive proof of the
    /// same pairing, before `endedAt` plus five seconds.
    func sendBareEnd(endedAt: ContinuousClock.Instant, onCause: ((VoiceServiceCause) -> Void)? = nil) {
        guard !isDone, work == nil else { return }
        let deadline = endedAt + Self.bareEndWindow
        beginBackground(until: deadline)
        watchPairing()
        work = Task { [weak self] in
            guard let self else { return }
            guard let proof = await self.freshProof(), self.now() < deadline, !self.isDone else {
                self.finish()
                return
            }
            let gate = GeminiGateState(pairingLifetime: self.capability.pairingLifetime, deadline: deadline, now: self.now)
            gate.updateProof(proof, installedSerial: self.capability.presenceSessionSerial())
            self.gate = gate
            let callID = self.callID
            if let reply = try? await self.capability.callTracked(
                 method: FedOperation.realtimeCallEnded.rawValue, installedSerial: proof.serial,
                 requireCatalog: proof.stamp, dispatchAllowed: gate.dispatchCheck(for: proof, on: self.capability),
                 makeParams: { try GeminiCallWire.callEndedParams(callID: callID) }),
               let failure = try? GeminiCallWire.callEnded(reply.body, callID: callID), let cause = failure.serviceCause {
                onCause?(cause)
            }
            self.finish()
        }
    }

    // MARK: After confirmation

    /// Drives `queue` to its final. Nothing is sent at or after `deadline`,
    /// the pass cutoff in force when the call ended.
    func sendFinal(queue: CallReportQueue, sender: GeminiReportSender, deadline: ContinuousClock.Instant) {
        guard !isDone, self.queue == nil else { return }
        self.queue = queue
        self.sender = sender
        self.deadline = deadline
        let previous = queue.onEnd
        queue.onEnd = { [weak self] end in
            previous?(end)
            self?.finish()
        }
        guard queue.end == nil else {
            finish()
            return
        }
        queue.pause()
        queue.setCutoff(deadline)
        guard queue.end == nil else { return }
        queue.beginFinal()
        guard queue.end == nil else { return }
        beginBackground(until: deadline)
        watchPairing()
        foreground = background.observeForeground { [weak self] in self?.returnedToForeground() }
        authorize()
        watchConnection()
    }

    /// The computer already ended the call: nothing more is written.
    func computerEnded() {
        queue?.computerEnded()
        finish()
    }

    /// Stops every write for good, for example when the pairing is removed.
    func revoke() {
        gate?.close()
        sender?.authorize(nil, proof: nil)
        queue?.close()
        finish()
    }

    private func authorize() {
        guard !isDone, let queue, let sender, let deadline, queue.end == nil else { return }
        work?.cancel()
        isProving = true
        work = Task { [weak self] in
            guard let self else { return }
            let proof = await self.freshProof()
            guard !Task.isCancelled else { return }
            self.isProving = false
            guard let proof, !self.isDone, self.now() < deadline else { return }
            self.provenSerial = proof.serial
            let gate = GeminiGateState(pairingLifetime: self.capability.pairingLifetime, deadline: deadline, now: self.now)
            gate.updateProof(proof, installedSerial: self.capability.presenceSessionSerial())
            self.gate?.close()
            self.gate = gate
            sender.authorize(gate, proof: proof)
            queue.resume()
        }
    }

    /// The connection can come back only after the app has, or be replaced
    /// while the final waits, and nothing else tells this owner. So as long
    /// as it has its time, it looks for itself and asks for a new proof.
    private func watchConnection() {
        connectionTimer?.cancel()
        connectionTimer = clock.schedule(at: now() + Self.connectionCheck) { [weak self] in
            guard let self, !self.isDone, self.task != nil else { return }
            if !self.isProving, self.provenSerial == nil || self.provenSerial != self.capability.presenceSessionSerial() { self.authorize() }
            self.watchConnection()
        }
    }

    private func returnedToForeground() {
        guard !isDone, task == nil, let deadline, now() < deadline else { return }
        beginBackground(until: deadline)
        authorize()
        watchConnection()
    }

    /// The background time ran out: close the gate and pause the queue. The
    /// queue keeps its unsent reports in memory for a return before the cutoff.
    private func backgroundExpired() {
        taskTimer?.cancel()
        taskTimer = nil
        endBackground()
        guard !isDone else { return }
        work?.cancel()
        work = nil
        isProving = false
        provenSerial = nil
        connectionTimer?.cancel()
        gate?.close()
        sender?.authorize(nil, proof: nil)
        queue?.pause()
        if queue == nil { finish() }
    }

    private func beginBackground(until deadline: ContinuousClock.Instant) {
        guard task == nil else { return }
        task = background.beginTask { [weak self] in self?.backgroundExpired() }
        let end = min(now() + Self.backgroundLimit, deadline)
        taskTimer = clock.schedule(at: end) { [weak self] in self?.backgroundExpired() }
    }

    private func endBackground() {
        guard let task else { return }
        self.task = nil
        background.endTask(task)
    }

    private func watchPairing() {
        guard invalidation == nil else { return }
        let lifetime = capability.pairingLifetime
        invalidation = Task { [weak self] in
            for await _ in lifetime.invalidations() {
                self?.revoke()
                return
            }
        }
    }

    /// A positive proof of the pinned computer under the same pairing, or nil.
    private func freshProof() async -> GeminiCatalogProof? {
        guard capability.isCurrentPairingGeneration(pairingGeneration),
              let proof = await capability.proveGeminiCatalog(),
              proof.pairingGeneration == pairingGeneration,
              capability.isCurrentPairingGeneration(pairingGeneration) else { return nil }
        return proof
    }

    private func finish() {
        guard !isDone else { return }
        isDone = true
        taskTimer?.cancel()
        taskTimer = nil
        connectionTimer?.cancel()
        endBackground()
        gate?.close()
        sender?.authorize(nil, proof: nil)
        invalidation?.cancel()
        invalidation = nil
        if let foreground { background.stopObserving(foreground) }
        foreground = nil
        let waiting = finished
        finished = []
        waiting.forEach { $0.resume() }
    }
}
