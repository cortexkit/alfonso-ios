import Foundation
import Observation

enum ComputerReadState: Equatable, Sendable {
    case answered
    case failed
    case pending(started: Date)
}

enum ComputerReadPolicy {
    /// A relay call can take seconds. After one answer, give peers one second
    /// to join this poll; later answers still apply and join the next poll.
    static let replyGrace: Duration = .seconds(1)
    /// A pending dial is not evidence of failure until it has had time to connect.
    static let pendingUnreachableAfter: TimeInterval = 10
    /// A routine poll replaces a read still unanswered after this long. The
    /// transport waits up to five minutes for an answer, and a call the
    /// computer never answered (one sent as a module restarted) held every
    /// later poll of that list back for all of it, so the asks, the badges
    /// and the bell stayed empty.
    static let stuckReadAfter: TimeInterval = 20
}

/// Owns transport reads independently of the screen tasks waiting for them.
/// Routine polls reuse pending calls unless one has gone unanswered for
/// `ComputerReadPolicy.stuckReadAfter`; deliberate refreshes issue a new
/// sequence.
@MainActor @Observable
final class ComputerReadBatch<Value> {

    private struct ReadID: Hashable { let computer: Int; let sequence: UInt64 }
    private struct Wait {
        var remaining: Set<ReadID>
        let continuation: CheckedContinuation<Void, Never>
        var deadline: Task<Void, Never>?
        var silenceDeadline: Task<Void, Never>?
    }

    private(set) var states: [Int: ComputerReadState] = [:]
    private(set) var failures: [Int: Error] = [:]
    /// Computers whose latest finished read failed. A new read of one of them
    /// starts as pending, but the computer is still failing until that read
    /// answers: without this, every poll's fresh read took a computer that
    /// keeps failing out of `unreachable` until the read failed again, and the
    /// bell flashed its other problems for that moment.
    @ObservationIgnored private var failing: Set<Int> = []
    @ObservationIgnored private var sequences: [Int: UInt64] = [:]
    @ObservationIgnored private var lastReadStarted: [Int: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var lastFailureStarted: [Int: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var answeredReadStarted: [Int: Date] = [:]
    @ObservationIgnored private var flights: [ReadID: Task<Void, Never>] = [:]
    @ObservationIgnored private var flightStarted: [ReadID: Date] = [:]
    @ObservationIgnored private var waits: [UUID: Wait] = [:]
    private let count: Int
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let sleepUntilStuck: @Sendable (Duration) async throws -> Void

    nonisolated init(
        count: Int,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        sleepUntilStuck: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.count = count
        self.now = now
        self.sleep = sleep
        self.sleepUntilStuck = sleepUntilStuck
    }

    var unreachable: Set<Int> {
        Set(states.keys.filter { isUnreachable($0) })
    }

    func isUnreachable(_ computer: Int, after lastAnswer: ContinuousClock.Instant? = nil) -> Bool {
        func beganAfterAnswer(_ start: ContinuousClock.Instant?) -> Bool {
            guard let lastAnswer else { return true }
            return start.map { $0 > lastAnswer } == true
        }
        switch states[computer] {
        case nil, .answered: return false
        case .failed: return beganAfterAnswer(lastReadStarted[computer])
        case let .pending(started):
            if failing.contains(computer), beganAfterAnswer(lastFailureStarted[computer]) { return true }
            return beganAfterAnswer(lastReadStarted[computer])
                && now().timeIntervalSince(started) > ComputerReadPolicy.pendingUnreachableAfter
        }
    }

    /// When the read began that a computer has answered last.
    func lastAnswer(of computer: Int) -> Date? { answeredReadStarted[computer] }

    var notAnswered: Set<Int> {
        Set((0..<count).filter { states[$0] != .answered })
    }

    /// When the read behind each computer's newest answer was started, by the
    /// computers' keys in the order they are read. Nil until all have answered.
    func answeredTimes(computerIDs: [String?]) -> AnsweredListTimes? {
        guard answeredReadStarted.count == count, let oldest = answeredReadStarted.values.min() else { return nil }
        var byComputer: [String: Date] = [:]
        for (index, id) in computerIDs.enumerated() {
            if let id { byComputer[id] = answeredReadStarted[index] }
        }
        return AnsweredListTimes(oldest: oldest, byComputer: byComputer)
    }

    func isInFlight(_ computer: Int) -> Bool { flights.keys.contains { $0.computer == computer } }

    /// Starting is synchronous so a fresh generation can be issued even if an
    /// earlier refresh's waiter has not returned. Its older calls are left alone.
    @discardableResult
    func start(
        fresh: Bool = false,
        computers: [Int]? = nil,
        read: @escaping @MainActor (Int) async throws -> Value,
        receive: @escaping @MainActor (Int, Result<Value, Error>) -> Void
    ) -> Set<Int> {
        var started = Set<Int>()
        for computer in computers ?? Array(0..<count) {
            let pending = flights.keys.filter { $0.computer == computer }
            if !fresh, !pending.isEmpty {
                guard pending.allSatisfy(isStuck) else { continue }
                // The stuck call is given up: its answer, if one ever comes,
                // is older than the read replacing it and is not applied.
                for id in pending { flights[id]?.cancel() }
            }
            let sequence = (sequences[computer] ?? 0) + 1
            started.insert(computer)
            sequences[computer] = sequence
            let id = ReadID(computer: computer, sequence: sequence)
            let startedAt = now()
            states[computer] = .pending(started: startedAt)
            lastReadStarted[computer] = .now
            flightStarted[id] = startedAt
            for waiter in Array(waits.keys) { waits[waiter]?.remaining.insert(id) }
            flights[id] = Task { [weak self] in
                let result: Result<Value, Error>
                do { result = .success(try await read(computer)) }
                catch { result = .failure(error) }
                guard let self else { return }
                self.flights[id] = nil
                self.flightStarted[id] = nil
                // Issuance order wins, even when the newer call fails: an old
                // answer must not resurrect data predating a deliberate refresh.
                if self.sequences[computer] == sequence {
                    switch result {
                    case .success:
                        self.states[computer] = .answered
                        self.answeredReadStarted[computer] = startedAt
                        self.failures[computer] = nil
                        self.failing.remove(computer)
                        self.lastFailureStarted[computer] = nil
                    case let .failure(error):
                        self.states[computer] = .failed
                        self.failures[computer] = error
                        self.failing.insert(computer)
                        self.lastFailureStarted[computer] = self.lastReadStarted[computer]
                    }
                    receive(computer, result)
                }
                self.finished(id)
            }
        }
        return started
    }

    private func isStuck(_ id: ReadID) -> Bool {
        guard let started = flightStarted[id] else { return false }
        return now().timeIntervalSince(started) >= ComputerReadPolicy.stuckReadAfter
    }

    /// Release the wait at the stuck-read deadline when `untilStuck` is true,
    /// even if no computer replies. A deliberate fresh read still waits for
    /// its first reply or the transport's error.
    func wait(untilStuck: Bool = false) async {
        let targets = Set(flights.keys.filter { sequences[$0.computer] == $0.sequence })
        guard !targets.isEmpty, !Task.isCancelled else { return }
        let oldest = targets.compactMap { flightStarted[$0] }.min()
        let silenceDelay = oldest.map { max(0, ComputerReadPolicy.stuckReadAfter - now().timeIntervalSince($0)) }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waits[id] = Wait(remaining: targets, continuation: continuation)
                if Task.isCancelled { finishWait(id); return }
                if untilStuck, let silenceDelay {
                    let sleepUntilStuck = sleepUntilStuck
                    waits[id]?.silenceDeadline = Task { [weak self] in
                        do { try await sleepUntilStuck(.seconds(silenceDelay)) } catch { return }
                        self?.finishWait(id)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishWait(id) }
        }
    }

    private func finished(_ read: ReadID) {
        for id in Array(waits.keys) {
            guard waits[id]?.remaining.remove(read) != nil else { continue }
            if waits[id]?.remaining.isEmpty == true {
                finishWait(id)
            } else if waits[id]?.deadline == nil {
                let sleep = sleep
                waits[id]?.deadline = Task { [weak self] in
                    do { try await sleep(ComputerReadPolicy.replyGrace) } catch { return }
                    self?.finishWait(id)
                }
            }
        }
    }

    private func finishWait(_ id: UUID) {
        guard let wait = waits.removeValue(forKey: id) else { return }
        wait.deadline?.cancel()
        wait.silenceDeadline?.cancel()
        wait.continuation.resume()
    }

    deinit {
        for task in flights.values { task.cancel() }
        for wait in waits.values {
            wait.deadline?.cancel()
            wait.silenceDeadline?.cancel()
            wait.continuation.resume()
        }
    }
}
