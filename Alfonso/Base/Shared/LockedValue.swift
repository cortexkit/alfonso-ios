import Foundation

/// A value behind a lock, for state that callbacks and actors share. Unlike `Synchronization.Mutex` it is a class, so a
/// closure can capture it and a copied struct keeps the same value.
package final class LockedValue<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    package init(_ value: Value) {
        self.value = value
    }

    package func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
