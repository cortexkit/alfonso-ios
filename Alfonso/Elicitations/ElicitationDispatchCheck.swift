import Foundation

/// Shared with the transport's synchronous last-write check. Card changes
/// invalidate it on the main actor; the deadline also runs while dialing.
final class ElicitationDispatchCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    private let deadline: ContinuousClock.Instant?
    private let authorization: (@Sendable () -> Bool)?
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant

    init(expiresAtMs: Int64?, nowMs: UInt64, authorization: (@Sendable () -> Bool)? = nil,
         monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.authorization = authorization
        self.monotonicNow = monotonicNow
        if let expiresAtMs {
            let now = Int64(clamping: nowMs)
            let remaining = expiresAtMs > now ? expiresAtMs - now : 0
            deadline = monotonicNow().advanced(by: .milliseconds(remaining))
        } else {
            deadline = nil
        }
    }

    func invalidate() { lock.withLock { valid = false } }

    func allowsWrite() -> Bool {
        lock.withLock { valid && (deadline.map { monotonicNow() < $0 } ?? true) && (authorization?() ?? true) }
    }
}

@MainActor
final class WeakSealedTextEntry {
    weak var value: SealedTextEntry?
    init(_ value: SealedTextEntry) { self.value = value }
}

