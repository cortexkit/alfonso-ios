import Foundation

/// An optimistic row appears before preparation finishes. Its viewer waits for
/// registration instead of mistaking an in-flight write for a missing original.
@MainActor
final class SentPhotoReadiness {
    private var resolved = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if resolved || Task.isCancelled { continuation.resume() }
                else { waiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.resume() }
        }
    }

    func resolve() {
        resolved = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
