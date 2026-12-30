import Foundation

/// A sleep the test ends by hand. Like `Task.sleep`, it also ends when the
/// task waiting on it is cancelled, which is how a retry cuts a wait short.
actor HeldSleep {
    private var waiters: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var endedEarly: Set<UUID> = []
    private(set) var requested: [Duration] = []

    func sleep(_ duration: Duration) async {
        requested.append(duration)
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if endedEarly.remove(id) != nil {
                    continuation.resume()
                } else {
                    waiters[id] = (duration, continuation)
                }
            }
        } onCancel: {
            Task { await self.end(id) }
        }
    }

    private func end(_ id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.continuation.resume()
        } else {
            endedEarly.insert(id)
        }
    }

    /// How many sleeps of `duration` are under way.
    func waiting(for duration: Duration) -> Int {
        waiters.values.filter { $0.duration == duration }.count
    }

    /// Ends every sleep of `duration`.
    func end(_ duration: Duration) {
        for (id, waiter) in waiters where waiter.duration == duration {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }
}
