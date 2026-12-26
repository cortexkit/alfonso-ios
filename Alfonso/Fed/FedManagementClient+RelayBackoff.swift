extension FedManagementClient {
    /// The relay-construction backoff state: whether the next construction may
    /// attempt the relay rung, and the recorded reason when it may not.
    ///
    /// The rendezvous construction mints a fresh single-use grant per attempt, so
    /// a FAILED dial is retried at most once per window rather than on every
    /// surface's poll — a retry storm exhausts rendezvous slots and abandons the
    /// meeting point a pending grant was about to meet. The backoff keys off the
    /// recorded failure reason: a nil reason means the last construction did not
    /// fail, so there is nothing to back off and the rung is attempted.
    ///
    /// A SUCCESS clears the recorded reason. This is the load-bearing rule. The
    /// window exists to throttle FAILURES; a relay session that connected and then
    /// dropped must reconnect immediately, not wait out a window meant for a dial
    /// that never finished. Leaving the stale reason in place made the guard read
    /// a recent success as a recent failure and skip the relay rung — off WiFi the
    /// only rung — so every call failed until the window aged out.
    struct RelayBackoff: Equatable {
        /// Monotonic nanoseconds of the last attempt that passed the guard, or 0
        /// when none has. Stamps the window.
        private(set) var lastAttemptNanos: UInt64 = 0
        /// Why the relay half last failed, or nil when it did not. Serves two
        /// roles: the text surfaced when nothing connects, and (by its presence)
        /// the signal the retry window reads to decide whether to back off.
        private(set) var recordedFailure: String?
        private var sdkRelayCandidateID: String?
        private var sdkRelayStarted = false

        /// Whether a construction starting at `nowNanos` may attempt the relay
        /// rung. A recent failure or a grant handed to the SDK without a later
        /// ready session suppresses another mint inside the window.
        func shouldAttempt(nowNanos: UInt64, windowNanos: UInt64) -> Bool {
            guard recordedFailure != nil || sdkRelayCandidateID != nil else { return true }
            guard lastAttemptNanos != 0 else { return true }
            return nowNanos &- lastAttemptNanos >= windowNanos
        }

        func remainingSeconds(at nowNanos: UInt64, windowNanos: UInt64) -> Double {
            let elapsed = nowNanos &- lastAttemptNanos
            return Double(windowNanos - min(windowNanos, elapsed)) / 1_000_000_000
        }

        func retryDeadline(nowNanos: UInt64, windowNanos: UInt64) -> UInt64? {
            shouldAttempt(nowNanos: nowNanos, windowNanos: windowNanos) ? nil : lastAttemptNanos &+ windowNanos
        }

        /// Stamps an attempt that passed the guard (success or failure alike).
        mutating func recordAttempt(at nowNanos: UInt64) {
            lastAttemptNanos = nowNanos
        }

        /// Records why a construction failed. Does not stamp the attempt: a
        /// construction can fail before any attempt is stamped (no WAN material),
        /// and that absence must not start the window — only a real attempt does.
        mutating func recordFailure(_ reason: String) {
            recordedFailure = reason
        }

        /// Records a successful construction: the recorded reason is obsolete, so
        /// a dropped session may reconnect immediately.
        mutating func recordSuccess() {
            recordedFailure = nil
        }

        mutating func recordSDKHandoff(candidateID: String, at nowNanos: UInt64) {
            // The SDK may fail to reach the peer after a successful mint. Start
            // the window at handoff rather than waiting for a failure we don't see.
            recordAttempt(at: nowNanos)
            sdkRelayCandidateID = candidateID
            sdkRelayStarted = false
        }

        mutating func observeSDKRelayStart(candidateID: String) {
            if candidateID == sdkRelayCandidateID { sdkRelayStarted = true }
        }

        @discardableResult
        mutating func clearSDKHandoff() -> Bool {
            guard sdkRelayCandidateID != nil else { return false }
            sdkRelayCandidateID = nil
            sdkRelayStarted = false
            return true
        }

        mutating func observeSDKReady() -> Bool {
            // A buffered ready event from before the handoff cannot clear it.
            sdkRelayStarted && clearSDKHandoff()
        }

        /// A deliberate teardown (settings change, network hop) is a new context:
        /// the next construction may attempt rendezvous immediately.
        mutating func reset() {
            lastAttemptNanos = 0
            recordedFailure = nil
            clearSDKHandoff()
        }
    }
}
