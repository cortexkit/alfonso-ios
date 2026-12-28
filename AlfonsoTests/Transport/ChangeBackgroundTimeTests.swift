import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An answer that still waits for its computer keeps the app running after the
/// person has left it, and gives the time back when its end is known.
@MainActor
struct ChangeBackgroundTimeTests: AsyncPredicateTestWaits {
    private final class Times {
        var begun = 0
        var ended = 0
    }

    private static func counting(_ times: Times) -> ChangeBackgroundTime {
        ChangeBackgroundTime {
            times.begun += 1
            return { times.ended += 1 }
        }
    }

    private static let answer: [String: any Sendable] = ["requestID": "ask_1", "answer": "Ship it"]

    @Test func anAnswerHoldsTheAppUntilItsComputerHasReplied() async throws {
        let times = Times()
        let (dialled, reach) = AsyncStream.makeStream(of: Void.self)
        let computer = StoreBusyPeer(refusals: [])
        let client = try await computer.connect(reached: { for await _ in dialled { return } }, backgroundTime: Self.counting(times))
        let sending = Task { try await client.callTracked(method: FedOperation.askPersistAnswer.rawValue, params: Self.answer) }
        #expect(await eventually { times.begun == 1 })
        #expect(times.ended == 0)
        #expect(await computer.callBodies().isEmpty)

        reach.yield()
        _ = try await sending.value
        #expect(await computer.callBodies().count == 1)
        #expect(await eventually { times.ended == 1 })
        #expect(times.begun == 1)
        await client.disconnect()
    }

    @Test func aRefusedAnswerGivesTheTimeBack() async throws {
        let times = Times()
        let computer = StoreBusyPeer(refusals: [try StoreBusyPeer.sampleReply()])
        let client = try await computer.connect(backgroundTime: Self.counting(times))
        await #expect(throws: (any Error).self) {
            try await client.callTracked(method: FedOperation.askPersistAnswer.rawValue, params: Self.answer)
        }
        #expect(await eventually { times.ended == 1 })
        #expect(times.begun == 1)
        await client.disconnect()
    }
}
