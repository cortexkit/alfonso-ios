import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Routine polls share a read already in flight, but not one the computer has
/// left unanswered. On 24 October an asks read sent as prefrontal restarted got no
/// answer for the transport's full five minutes, and every routine poll of the
/// asks waited on it, so the badges and the bell stayed empty.
@MainActor
struct ComputerReadBatchTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000)
    }

    @MainActor final class Reads {
        var calls = 0
        var answers: [Int] = []
        var failures = 0
    }

    private func start(_ batch: ComputerReadBatch<Int>, _ reads: Reads) {
        batch.start(read: { _ in
            reads.calls += 1
            if reads.calls == 1 {
                // The call the computer never answers; it ends only when given up.
                try await Task.sleep(for: .seconds(3_600))
                return -1
            }
            return reads.calls
        }, receive: { _, result in
            switch result {
            case let .success(value): reads.answers.append(value)
            case .failure: reads.failures += 1
            }
        })
    }

    @Test func aRoutinePollReplacesAReadLeftUnansweredButSharesAYoungerOne() async throws {
        let clock = Clock()
        let batch = ComputerReadBatch<Int>(count: 1, now: { clock.now })
        let reads = Reads()

        start(batch, reads)
        // Each read runs in a task of its own, so give it the chance to start.
        for _ in 0..<100 where reads.calls == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reads.calls == 1)

        clock.now += ComputerReadPolicy.stuckReadAfter - 1
        start(batch, reads)
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.calls == 1, "a routine poll replaced a read that was still young")

        clock.now += 1
        start(batch, reads)
        for _ in 0..<100 where reads.answers.isEmpty || batch.isInFlight(0) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reads.calls == 2)
        #expect(reads.answers == [2])
        #expect(batch.states[0] == .answered)
        #expect(!batch.isInFlight(0), "the read given up was not cancelled")
        // The read given up ends cancelled, and being older than its
        // replacement, its failure is not passed on.
        #expect(reads.failures == 0)
    }

    @MainActor final class Script {
        var fail: Set<Int> = []
        var hold = false
        var finished = 0
    }

    private func run(_ batch: ComputerReadBatch<Int>, _ script: Script) {
        batch.start(fresh: true, read: { computer in
            if script.hold { try await Task.sleep(for: .seconds(3_600)) }
            if script.fail.contains(computer) { throw URLError(.cannotConnectToHost) }
            return computer
        }, receive: { _, _ in script.finished += 1 })
    }

    /// A computer whose last read failed stays unreachable while its next read
    /// waits, and only an answer clears it. Each poll's new read used to take a
    /// computer that kept failing out of `unreachable` until that read failed
    /// in turn, and in that moment the bell showed the computer's asks and
    /// approvals problems in place of its "isn't answering" row. A computer
    /// that answered isn't unreachable while its next read is young.
    @Test func aFailingComputerStaysUnreachableWhileItsNextReadWaits() async throws {
        let clock = Clock()
        let batch = ComputerReadBatch<Int>(count: 2, now: { clock.now })
        let script = Script()

        script.fail = [0]
        run(batch, script)
        for _ in 0..<200 where script.finished < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(batch.unreachable == [0])

        script.hold = true
        run(batch, script)
        #expect(batch.states[0] == .pending(started: clock.now))
        #expect(batch.unreachable == [0], "a new read took a failing computer out of unreachable")

        script.hold = false
        script.fail = []
        run(batch, script)
        for _ in 0..<200 where script.finished < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(batch.unreachable.isEmpty, "an answer didn't clear the failing computer")

        // Having answered, the computer is no longer failing, so its next
        // read is a young one like any other.
        script.hold = true
        run(batch, script)
        #expect(batch.unreachable.isEmpty, "a computer that answered stayed unreachable on its next read")
    }

    /// An answer speaks for the moment it was asked for, not for when it came,
    /// and a failed read afterwards doesn't make it younger.
    @Test func anAnswerCountsFromWhenItWasAskedFor() async throws {
        let clock = Clock()
        let batch = ComputerReadBatch<Int>(count: 2, now: { clock.now })
        func read(_ computers: [Int], failing: Bool = false) async {
            batch.start(fresh: true, computers: computers, read: { index in
                clock.now += 5
                if failing { throw CancellationError() }
                return index
            }, receive: { _, _ in })
            await batch.wait()
            for _ in 0..<100 where computers.contains(where: { batch.isInFlight($0) }) { try? await Task.sleep(for: .milliseconds(10)) }
        }
        let start = clock.now
        await read([0])
        #expect(batch.answeredTimes(computerIDs: ["a", "b"]) == nil, "the second computer hasn't answered yet")
        await read([1])
        await read([0], failing: true)
        #expect(batch.answeredTimes(computerIDs: ["a", nil]) == .init(oldest: start, byComputer: ["a": start]))
        await read([0])
        #expect(batch.answeredTimes(computerIDs: ["a", "b"])
            == .init(oldest: start + 5, byComputer: ["a": start + 15, "b": start + 5]))
    }
}
