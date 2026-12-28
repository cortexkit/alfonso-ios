import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CallPayloadBudgetTests {
    @Test func theCallLimitIsSixteenMebibytesAThousandBatchesAndSixteenThousandLedgerEntries() {
        #expect(CallPayloadBudget.callLimit == CallPayloadAmount(bytes: 16_777_216, batches: 1024, ledgerEntries: 16_384))
        #expect(CallPayloadBudget().limit == CallPayloadBudget.callLimit)
    }

    @Test func reservationsFillEachDimensionExactlyToItsLimit() throws {
        let budget = CallPayloadBudget()
        _ = try budget.reserve(.bytes(16_777_216), for: .rawMessages)
        _ = try budget.reserve(CallPayloadAmount(batches: 1024), for: .reports)
        _ = try budget.reserve(CallPayloadAmount(ledgerEntries: 16_384), for: .toolLedger)
        #expect(budget.used == CallPayloadBudget.callLimit)
        #expect(!budget.hasOverflowed)
    }

    @Test(arguments: [
        CallPayloadAmount(bytes: 1), CallPayloadAmount(batches: 1), CallPayloadAmount(ledgerEntries: 1),
    ])
    func oneUnitPastAnyDimensionIsTheSingleOverflowTransition(_ extra: CallPayloadAmount) throws {
        let budget = CallPayloadBudget(limit: CallPayloadAmount(bytes: 10, batches: 2, ledgerEntries: 3))
        let full = try budget.reserve(CallPayloadAmount(bytes: 10, batches: 2, ledgerEntries: 3), for: .reports)

        #expect(throws: CallPayloadOverflow(isFirst: true)) { try budget.reserve(extra, for: .detachedSpeech) }
        #expect(budget.hasOverflowed)
        // Nothing accepted earlier is evicted to make room.
        #expect(budget.amount(of: full) == CallPayloadAmount(bytes: 10, batches: 2, ledgerEntries: 3))
        #expect(budget.used == CallPayloadAmount(bytes: 10, batches: 2, ledgerEntries: 3))

        // Later growth fails without a second transition, even once room returns.
        budget.release(full)
        #expect(throws: CallPayloadOverflow(isFirst: false)) { try budget.reserve(.bytes(1), for: .reports) }
        #expect(budget.used == .zero)
    }

    @Test func releaseIsIdempotentAndForeignHandlesAreIgnored() throws {
        let budget = CallPayloadBudget(limit: .bytes(100))
        let other = CallPayloadBudget(limit: .bytes(100))
        let first = try budget.reserve(.bytes(40), for: .rawMessages)
        let second = try budget.reserve(.bytes(30), for: .rawMessages)
        let foreign = try other.reserve(.bytes(50), for: .rawMessages)

        budget.release(first)
        budget.release(first)
        budget.release(foreign)
        #expect(budget.used == .bytes(30))
        #expect(other.used == .bytes(50))
        #expect(budget.amount(of: first) == nil)
        #expect(budget.amount(of: second) == .bytes(30))
    }

    @Test func transferMovesAUnitBetweenHoldersWithoutFreeingItsRoom() throws {
        let budget = CallPayloadBudget(limit: .bytes(100))
        let unit = try budget.reserve(.bytes(60), for: .rawMessages)
        budget.transfer(unit, to: .preConfirmation)

        #expect(budget.holder(of: unit) == .preConfirmation)
        #expect(budget.used(by: .rawMessages) == .zero)
        #expect(budget.used(by: .preConfirmation) == .bytes(60))
        #expect(budget.used == .bytes(60))
        #expect(throws: CallPayloadOverflow(isFirst: true)) { try budget.reserve(.bytes(41), for: .reports) }
    }

    @Test func resizeShrinksFreelyAndGrowsOnlyWithinTheLimit() throws {
        let budget = CallPayloadBudget(limit: .bytes(100))
        let unit = try budget.reserve(.bytes(80), for: .rawMessages)
        try budget.resize(unit, to: .bytes(20))
        #expect(budget.used == .bytes(20))
        try budget.resize(unit, to: .bytes(100))
        #expect(budget.used == .bytes(100))

        #expect(throws: CallPayloadOverflow(isFirst: true)) { try budget.resize(unit, to: .bytes(101)) }
        #expect(budget.amount(of: unit) == .bytes(100))
        // Shrinking still works after the overflow so accepted work can drain.
        try budget.resize(unit, to: .bytes(10))
        #expect(budget.used == .bytes(10))
    }

    @Test func mergeCombinesTwoReservationsWithoutAnIntermediateRelease() throws {
        let budget = CallPayloadBudget(limit: .bytes(100))
        let line = try budget.reserve(.bytes(30), for: .transcriptAssembly)
        let delta = try budget.reserve(.bytes(70), for: .decodedEvents)
        budget.merge(delta, into: line)

        #expect(budget.amount(of: line) == .bytes(100))
        #expect(budget.amount(of: delta) == nil)
        #expect(budget.used == .bytes(100))
        budget.release(delta)
        #expect(budget.used == .bytes(100))
    }

    @Test func aRawMessageLargerThanTheRemainingBudgetIsOversized() throws {
        let budget = CallPayloadBudget(limit: .bytes(10))
        let start = ContinuousClock.now
        let fits = try GeminiRawMessage.capture(Data(repeating: 0x20, count: 10), budget: budget, now: { start })
        #expect(fits.receivedAt == start)
        #expect(budget.used(by: .rawMessages) == .bytes(10))

        budget.release(fits.reservation)
        #expect(throws: GeminiRawMessage.CaptureFailure.oversized(CallPayloadOverflow(isFirst: true))) {
            try GeminiRawMessage.capture(Data(repeating: 0x20, count: 11), budget: budget)
        }
        #expect(budget.used == .zero)
    }
}
