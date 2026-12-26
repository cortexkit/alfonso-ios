import Synchronization

/// The synchronous veto shared by queued writes for one attempt. A separate
/// instance can authorize cleanup without reopening a closed live gate.
final class GeminiGateState: Sendable {
    private struct State {
        var closed = false
        var deadline: ContinuousClock.Instant
        var proof: GeminiCatalogProof?
    }

    private let state: Mutex<State>
    private let lifetime: PushPairingLifetime
    private let now: @Sendable () -> ContinuousClock.Instant

    init(pairingLifetime: PushPairingLifetime, deadline: ContinuousClock.Instant,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        lifetime = pairingLifetime
        state = Mutex(State(deadline: deadline))
        self.now = now
    }

    /// Returns true only for a change; duplicate reachability signals need no
    /// new watch or report replay. The owner serializes proof refreshes.
    @discardableResult
    func updateProof(_ proof: GeminiCatalogProof?, installedSerial: UInt64?) -> Bool {
        if let proof {
            guard proof.serial == installedSerial, proof.pairingGeneration == lifetime.generation,
                  lifetime.isCurrent else { return false }
        }
        return state.withLock {
            guard !$0.closed, $0.proof != proof else { return false }
            $0.proof = proof
            return true
        }
    }

    func updateDeadline(_ deadline: ContinuousClock.Instant) {
        state.withLock { $0.deadline = deadline }
    }

    func close() {
        state.withLock { $0.closed = true; $0.proof = nil }
    }

    func dispatchCheck(for proof: GeminiCatalogProof, on capability: any GeminiCallCapability,
                       before operationDeadline: ContinuousClock.Instant? = nil) -> @Sendable () -> Bool {
        return { [self] in
            guard capability.pairingLifetime === lifetime, capability.presenceSessionSerial() == proof.serial,
                  proof.pairingGeneration == lifetime.generation, lifetime.isCurrent,
                  (try? capability.checkAccount()) != nil else { return false }
            let instant = now()
            if let operationDeadline, instant >= operationDeadline { return false }
            return state.withLock { !$0.closed && $0.proof == proof && instant < $0.deadline }
        }
    }
}
