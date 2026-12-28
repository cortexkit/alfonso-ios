import CryptoKit
import Foundation

/// How long one page resource read may take.
struct PageReadLimits: Equatable, Sendable {
    /// The longest any single call of a read (its stat, or one range) may go
    /// without answering.
    var idle: Duration
    /// The longest one attempt at reading a file may take altogether.
    var whole: Duration

    static let standard = PageReadLimits(idle: .seconds(10), whole: .seconds(30))
}

/// Why one page resource read failed. The page never sees these: every one
/// becomes the same empty 404.
enum PageReadFailure: Error, Equatable, Sendable {
    case timedOut
    case overBudget
    /// The artifact's sealed size or checksum isn't the one the manifest
    /// recorded, so it isn't the file the manifest listed.
    case statMismatch
    case shortRange
    /// The bytes read don't hash to the manifest's checksum. The one failure
    /// worth a second attempt.
    case digestMismatch
}

/// The resource reads and bytes one open page may still spend.
///
/// Every attempt at reading a file counts as one read, whether it succeeds,
/// fails or is a retry, and every byte that actually arrives counts against the
/// byte budget, including bytes from an attempt that is then thrown away. A
/// read reserves its file's size when it is admitted, so reads in flight
/// together can't overspend between them.
final class PageReadBudget: Sendable {
    static let standardReads = 64
    static let standardBytes = 20 * 1_048_576

    struct Ticket: Hashable, Sendable {
        fileprivate let id: Int
    }

    private struct State {
        var readsUsed = 0
        var bytesUsed = 0
        var bytesReserved = 0
        var reservations: [Int: Int] = [:]
        var nextTicket = 0
    }

    let maximumReads: Int
    let maximumBytes: Int
    private let state = LockedValue(State())

    init(maximumReads: Int = standardReads, maximumBytes: Int = standardBytes) {
        self.maximumReads = maximumReads
        self.maximumBytes = maximumBytes
    }

    var readsUsed: Int { state.withLock { $0.readsUsed } }
    var bytesUsed: Int { state.withLock { $0.bytesUsed } }

    /// Admits one more read of a file of `size` bytes, or nil when the page
    /// has no reads left or the file wouldn't fit in the bytes left.
    func admit(reserving size: Int) -> Ticket? {
        state.withLock { state in
            guard state.readsUsed < maximumReads,
                  size >= 0,
                  state.bytesUsed + state.bytesReserved + size <= maximumBytes
            else { return nil }
            state.readsUsed += 1
            state.bytesReserved += size
            let id = state.nextTicket
            state.nextTicket += 1
            state.reservations[id] = size
            return Ticket(id: id)
        }
    }

    /// Records `count` bytes that arrived for `ticket`'s read. Answers false
    /// once the page has spent more than its byte budget.
    func charge(_ count: Int, for ticket: Ticket) -> Bool {
        state.withLock { state in
            let reserved = state.reservations[ticket.id] ?? 0
            let covered = min(reserved, count)
            state.reservations[ticket.id] = reserved - covered
            state.bytesReserved -= covered
            state.bytesUsed += count
            return state.bytesUsed + state.bytesReserved <= maximumBytes
        }
    }

    /// Returns whatever `ticket` reserved and didn't spend.
    func settle(_ ticket: Ticket) {
        state.withLock { state in
            let reserved = state.reservations.removeValue(forKey: ticket.id) ?? 0
            state.bytesReserved -= reserved
        }
    }
}

/// Runs an async operation against a deadline.
enum PageDeadline {
    /// The operation's result, or `PageReadFailure.timedOut` once `limit` has
    /// passed, or `CancellationError` as soon as the calling task is cancelled.
    ///
    /// The operation runs in its own task, which is cancelled the moment the
    /// race is decided, so a management call that is cancelled or times out is
    /// cancelled too. The caller never waits for an operation that ignores
    /// cancellation.
    static func run<T: Sendable>(
        within limit: Duration, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let race = Race<T>()
        let work = Task {
            do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
        }
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            race.finish(.failure(PageReadFailure.timedOut))
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.install($0) }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    /// The first of the operation, the timer and cancellation to finish
    /// decides the result; the others are ignored.
    private final class Race<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, any Error>?
            var early: Result<T, any Error>?
            var decided = false
        }

        private let state = LockedValue(State())

        func install(_ continuation: CheckedContinuation<T, any Error>) {
            let early: Result<T, any Error>? = state.withLock { state in
                if let early = state.early {
                    state.decided = true
                    state.early = nil
                    return early
                }
                state.continuation = continuation
                return nil
            }
            if let early { continuation.resume(with: early) }
        }

        func finish(_ result: Result<T, any Error>) {
            let continuation: CheckedContinuation<T, any Error>? = state.withLock { state in
                guard !state.decided, state.early == nil else { return nil }
                guard let continuation = state.continuation else {
                    state.early = result
                    return nil
                }
                state.decided = true
                state.continuation = nil
                return continuation
            }
            continuation?.resume(with: result)
        }
    }
}

/// Reads one file of a page from its sealed artifact, by artifact id.
enum PageFileRead {
    /// The file's bytes, checked against the manifest: the artifact must be
    /// sealed with the manifest's size and checksum, and the bytes read must
    /// hash to that checksum. Each call must answer within `limits.idle` and
    /// the whole read must finish within `limits.whole`. Every byte that
    /// arrives is charged to `budget` under `ticket`.
    static func read(
        _ file: PageManifest.File,
        client: any ManagementClient,
        budget: PageReadBudget,
        ticket: PageReadBudget.Ticket,
        limits: PageReadLimits
    ) async throws -> Data {
        try await PageDeadline.run(within: limits.whole) {
            let address = ArtifactAddress.artifact(file.artifact)
            let stat = try await PageDeadline.run(within: limits.idle) {
                try await client.artifactStat(address)
            }
            try stat.requireSealed()
            guard stat.size == file.size, stat.sha256 == file.sha256 else { throw PageReadFailure.statMismatch }

            var data = Data(capacity: file.size)
            while data.count < file.size {
                let offset = data.count
                let length = min(ArtifactRangeReader.maximumRangeLength, file.size - offset)
                let page = try await PageDeadline.run(within: limits.idle) {
                    try await client.artifactReadRange(address, offset: offset, length: length)
                }
                guard budget.charge(page.count, for: ticket) else { throw PageReadFailure.overBudget }
                guard page.count == length else { throw PageReadFailure.shortRange }
                data.append(page)
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == file.sha256 else { throw PageReadFailure.digestMismatch }
            return data
        }
    }
}
