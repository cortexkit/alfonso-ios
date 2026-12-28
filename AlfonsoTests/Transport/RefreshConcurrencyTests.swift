import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The fleet model reads the asks and the approval cards together rather than
/// one after another.
///
/// Each call is cheap at the computer but costs a full round trip, so
/// serialising them made a read cost one trip per call. That is invisible on a
/// LAN and is most of the wait over a relay, where the trip dominates the work.
@MainActor
struct RefreshConcurrencyTests {

    /// Records when each method starts and finishes, so overlap is observable.
    private actor CallLog {
        private(set) var started: [String] = []
        private(set) var maxConcurrent = 0
        private var inFlight = 0

        func begin(_ method: String) {
            started.append(method)
            inFlight += 1
            maxConcurrent = max(maxConcurrent, inFlight)
        }

        func end() { inFlight -= 1 }
    }

    private struct SlowClient: ManagementClient {
        let log: CallLog

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            await log.begin(method)
            // Long enough that sequential execution cannot overlap by accident,
            // short enough to keep the suite quick.
            try? await Task.sleep(nanoseconds: 120_000_000)
            await log.end()
            return try JSONSerialization.data(withJSONObject: [])
        }
    }

    /// The ask list and the card lists are in flight at once.
    ///
    /// Asserted by peak concurrency rather than by elapsed time: a duration
    /// threshold passes or fails with machine load, and would not say WHY.
    @Test func theAsksAndTheApprovalCardsAreReadTogether() async throws {
        let log = CallLog()
        let model = ProjectsViewModel(client: SlowClient(log: log))

        await model.refresh()

        let started = await log.started
        #expect(started.contains(FedOperation.askListPendingForUser.rawValue), "the asks were never read: \(started)")
        let peak = await log.maxConcurrent
        #expect(peak >= 2, """
            only \(peak) call(s) were ever in flight at once; the read awaits \
            the asks before asking for the cards, so it costs a round trip per \
            call instead of one for all of them
            """)
    }
}
