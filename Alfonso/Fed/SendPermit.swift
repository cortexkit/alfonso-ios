import Synchronization

/// Whether a change may still leave the phone. The connection asks just before it writes, on its own thread.
final class SendPermit: Sendable {
    private let valid = Mutex(true)
    var isValid: Bool { valid.withLock { $0 } }
    func revoke() { valid.withLock { $0 = false } }
}
