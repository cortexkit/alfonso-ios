import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct SilentComputerBoundedTests {
  @Test
  func everyListPublishesBeforeSilentPeerAndWaitsOnlyGrace() async throws {
    for surface in ReadTestSurface.allCases {
      let fast = ReadTestComputer("fast")
      let silent = ReadTestComputer("silent", held: ["*"])
      let clock = ReadTestClock()
      let model = ReadTestModel(surface, clients: [fast, silent], clock: clock)
      var returned = false
      let poll = Task {
        await model.poll()
        returned = true
      }
      defer {
        poll.cancel()
        Task {
          await silent.cancelAll()
          await clock.sleeper.release()
        }
      }
      try await readTestProgress { model.ids == ["fast"] }
      #expect(!returned, "the bounded waiter returned before its grace expired")
      #expect(model.states[1] == .pending(started: clock.now()))
      #expect(model.unreachable.isEmpty)
      try await readTestProgress { await clock.sleeper.waiting }
      #expect(await clock.sleeper.durations == [.seconds(1)])
      await clock.sleeper.release()
      try await readTestProgress { returned }
      clock.advance(10)
      #expect(model.unreachable.isEmpty, "ten seconds is still pending, not failed")
      clock.advance(0.01)
      #expect(model.unreachable == [1])
      #expect(model.ids == ["fast"])
    }
  }
}

@MainActor struct SilentComputerLateTests {
  @Test
  func lateReplyPublishesAfterPollReturnedAndSurvivesNextPoll() async throws {
    for surface in ReadTestSurface.allCases {
      let fast = ReadTestComputer("fast")
      let slow = ReadTestComputer("late", held: ["*"])
      let clock = ReadTestClock()
      let model = ReadTestModel(surface, clients: [fast, slow], clock: clock)
      var returned = false
      let poll = Task {
        await model.poll()
        returned = true
      }
      defer {
        poll.cancel()
        Task {
          await slow.cancelAll()
          await clock.sleeper.release()
        }
      }
      try await readTestProgress { await clock.sleeper.waiting }
      await clock.sleeper.release()
      try await readTestProgress { returned }
      #expect(model.ids == ["fast"])
      for method in model.methods { await slow.release(method) }
      try await readTestProgress { model.ids == ["fast", "late"] }
      var nextReturned = false
      let next = Task {
        await model.poll()
        nextReturned = true
      }
      defer { next.cancel() }
      try await readTestProgress { await clock.sleeper.waiting }
      await clock.sleeper.release()
      try await readTestProgress { nextReturned }
      #expect(model.ids == ["fast", "late"])
    }
  }
}

@MainActor struct SilentComputerReuseTests {
  @Test
  func routinePollReusesSilentReadButFreshRefreshStartsAnother() async throws {
    for surface in ReadTestSurface.allCases {
      let fast = ReadTestComputer("fast")
      let slow = ReadTestComputer("silent", held: ["*"])
      let clock = ReadTestClock()
      let model = ReadTestModel(surface, clients: [fast, slow], clock: clock)
      for fresh in [false, false, true] {
        var returned = false
        let poll = Task {
          await model.poll(fresh: fresh)
          returned = true
        }
        defer { poll.cancel() }
        try await readTestProgress { await clock.sleeper.waiting }
        await clock.sleeper.release()
        try await readTestProgress { returned }
        for method in model.methods { #expect(await slow.count(method) == (fresh ? 2 : 1)) }
      }
      await slow.cancelAll()
    }
  }
}

@MainActor struct SilentComputerSequenceTests {
  @Test
  func olderReplyCannotOverwriteANewerRefresh() async throws {
    for surface in ReadTestSurface.allCases {
      let fast = ReadTestComputer("fast")
      let slow = ReadTestComputer("old", held: ["*"])
      let clock = ReadTestClock()
      let model = ReadTestModel(surface, clients: [fast, slow], clock: clock)
      let old = Task { await model.poll() }
      defer {
        old.cancel()
        Task {
          await slow.cancelAll()
          await clock.sleeper.release()
        }
      }
      try await readTestProgress { await clock.sleeper.waiting }
      await clock.sleeper.release()
      await old.value
      await slow.rename("new")
      let fresh = Task { await model.poll(fresh: true) }
      defer { fresh.cancel() }
      for method in model.methods {
        try await readTestProgress { await slow.count(method) == 2 }
        await slow.release(method, number: 2)
      }
      try await readTestProgress { model.ids == ["fast", "new"] }
      for method in model.methods { await slow.release(method, number: 1) }
      // A sentinel request to the same actor ensures release has run, then
      // yield through the main-actor callbacks before inspecting the merge.
      for _ in 0..<100 { await Task.yield() }
      #expect(model.ids == ["fast", "new"])
      await slow.cancelAll()
      await clock.sleeper.release()
    }
  }
}

@MainActor struct SilentComputerFreshAllTests {
  @Test
  func freshRefreshIssuesImmediatelyWhenEveryComputerIsSilent() async throws {
    for surface in ReadTestSurface.allCases {
      let first = ReadTestComputer("a", held: ["*"])
      let second = ReadTestComputer("b", held: ["*"])
      let clock = ReadTestClock()
      let model = ReadTestModel(surface, clients: [first, second], clock: clock)
      let poll = Task { await model.poll() }
      defer {
        poll.cancel()
        Task {
          await first.cancelAll()
          await second.cancelAll()
        }
      }
      for method in model.methods { try await readTestProgress { await first.count(method) == 1 } }
      let fresh = Task { await model.poll(fresh: true) }
      defer { fresh.cancel() }
      for method in model.methods {
        try await readTestProgress {
          let firstCount = await first.count(method)
          let secondCount = await second.count(method)
          return firstCount == 2 && secondCount == 2
        }
      }
      #expect(await clock.sleeper.durations.isEmpty, "no answer means no grace deadline yet")
      #expect(model.ids.isEmpty)
    }
  }
}

struct SilentComputerFakeCancellationTests {
  @Test func heldFakeCallsThrowWhenCancelled() async throws {
    let client = ReadTestComputer("cancel", held: ["*"])
    let task = Task {
      try await client.call(method: FedOperation.askListPendingForUser.rawValue, params: [:])
    }
    try await readTestProgress {
      await client.count(FedOperation.askListPendingForUser.rawValue) == 1
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await client.cancellations == 1)
  }
}
