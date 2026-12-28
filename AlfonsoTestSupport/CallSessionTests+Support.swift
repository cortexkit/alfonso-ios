import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A controllable sleep with cancellation, so deadlines need no wall-clock wait.
final class CallSleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: (Duration, CheckedContinuation<Void, any Error>)] = [:]
    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else { waiting[id] = (duration, continuation) }
                }
            }
        } onCancel: {
            self.lock.withLock { self.waiting.removeValue(forKey: id) }?.1.resume(throwing: CancellationError())
        }
    }
    func contains(_ duration: Duration) -> Bool { lock.withLock { waiting.values.contains { $0.0 == duration } } }
    func wake(_ duration: Duration) {
        let ready = lock.withLock {
            let ready = waiting.filter { $0.value.0 == duration }
            for id in ready.keys { waiting.removeValue(forKey: id) }
            return ready.values.map { $0.1 }
        }
        ready.forEach { $0.resume() }
    }
}
