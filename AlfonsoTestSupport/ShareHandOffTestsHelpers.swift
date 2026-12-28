import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ShareHandOffTestsHelpers {
    static let own = Data(repeating: 2, count: 32)

    static let computerA = Data(repeating: 0xA1, count: 32)

    static let computerB = Data(repeating: 0xB2, count: 32)

    static func mark(_ shareID: String) -> FedShareMark {
        FedShareMark(destinationKey: computerA, ownKey: own, requestBytes: Data(shareID.utf8), epoch: "epoch")
    }

    /// Records an attempt the way SubcFed's share client does: a claim, the
    /// mark written before any byte, then the answer under that claim.
    @discardableResult
    static func attempt(_ shareID: String, ledger: FedShareLedger, answer: FedShareOutcome) throws -> UInt64 {
        let claim = try ledger.claim(shareID)
        try ledger.markIfAbsent(shareID, mark: mark(shareID))
        try ledger.record(answer, shareID: shareID, claim: claim)
        return claim
    }

    static let neverRan = FedShareOutcome(.refused, kind: "error", code: "fed_busy", neverRan: true)
}
