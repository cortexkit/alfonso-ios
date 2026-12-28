import Foundation

/// Paces the reads that one watch's notices start. A store reads each
/// computer on a regular poll while that computer's watch is closed, and
/// leaves it to the watch's notices while the watch is open. The pacer keeps
/// one computer's notice reads at least `gap` apart, with `gap` set to the
/// regular poll's interval, so a watch never reads a computer more often than
/// the poll would.
///
/// Pacing matters for lists that change more often than the regular poll.
/// A notice starts its read at once when that computer's
/// last paced read is at least `gap` old. A notice sooner than that waits
/// until the gap has passed, and one read then covers every notice that
/// arrived meanwhile, so the last change a notice reported is always read, at
/// most `gap` after it.
@MainActor package final class NoticeReadPacer {
    private let gap: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private var lastRead: [Int: ContinuousClock.Instant] = [:]
    /// Per computer, the read that waits for `gap` to pass since that
    /// computer's last read. A later notice replaces its closure, so the read
    /// made is the newest one asked for.
    private var waiting: [Int: (task: Task<Void, Never>, read: @MainActor () -> Void)] = [:]

    /// `gap` is the regular poll's interval. A zero gap reads on every notice.
    package nonisolated init(gap: Duration, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.gap = gap
        self.now = now
    }

    /// A notice from `computer`: makes `read` now, or once `gap` has passed
    /// since the computer's last paced read. A notice that arrives while a
    /// read is waiting replaces the read that waits, which covers both.
    package func noticed(_ computer: Int, read: @escaping @MainActor () -> Void) {
        if waiting[computer] != nil {
            waiting[computer]?.read = read
            return
        }
        let current = now()
        guard let last = lastRead[computer], current < last + gap else {
            lastRead[computer] = current
            read()
            return
        }
        let delay = last + gap - current
        let task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.readWaiting(computer)
        }
        waiting[computer] = (task, read)
    }

    /// Whether a read for `computer` waits for its gap to pass: a notice came
    /// in that no read has answered yet.
    package func isWaiting(_ computer: Int) -> Bool {
        waiting[computer] != nil
    }

    private func readWaiting(_ computer: Int) {
        guard let entry = waiting.removeValue(forKey: computer) else { return }
        lastRead[computer] = now()
        entry.read()
    }

    /// Drops every read still waiting. Called when the watches stop: the
    /// regular poll then reads every computer, so a dropped read loses nothing.
    package func cancel() {
        for entry in waiting.values { entry.task.cancel() }
        waiting.removeAll()
    }
}
