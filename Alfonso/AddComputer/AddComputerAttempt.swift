import Foundation
import SignedKit
import SubcFed

/// Everything that belongs to one code. One page can take up several, one after the other, and an answer for an earlier one can still come
/// while the next one is under way. So whoever waits for an answer keeps the attempt that it belongs to.
@MainActor final class AddComputerAttempt {
    struct Prepared {
        let far: Bool
        let challenge: DeviceAddChallenge
        let at: ContinuousClock.Instant
        /// The service takes a signature for five minutes. The person can stand before the check for a while.
        var isFresh: Bool { ContinuousClock.now - at < .seconds(200) }
    }

    var lookUp: Task<AddComputerAnswer<DeviceAddTaken>, Never>?
    var taken: DeviceAddTaken?
    var exchange: (any AddComputerExchanging)?
    var about: AddExchange.About?
    var proof: Task<AddExchange.Decision.Proof?, any Error>?
    var prover: PhoneAppAttestProvider?
    var prepared: Prepared?
    /// Ends the check that stands over the page, or the one that is about to.
    var stopCheck: () -> Void = {}
    var approval: DeviceAddCall<DeviceAddView>?
    var signature: Data?
    var replaces: String?
    /// The sealed yes, which stays the same when it's sent again.
    var decision: Data?
    var isStoredThere = false
    var record: AddComputerRecord?

    /// The signed statements for the other computers, on their way to the service.
    var handing: Task<AddComputerAnswer<Void>, any Error>?

    /// What each connected computer said before the question, by its key.
    var readiness: [String: Bool] = [:]
    /// The computers to which the person has said yes.
    var others: [String] = []
    var told: [String: AddComputerTold] = [:]
    var telling: [Task<Void, Never>] = []
    var isConnected = false

    var isTakingBack = false
    /// A signed withdrawal of which nobody knows whether it arrived.
    var withdrawal: DeviceAddCall<DeviceAddView>?

    /// The rules have seen its request.
    var isKnown = false
    /// The rules have given it up before that.
    var isGivenUp = false
    var isDeclined = false
    /// The service has heard that this phone declines it, or there is nothing to decline.
    var hasEnded = false

    init(record: AddComputerRecord? = nil) {
        self.record = record
        isKnown = record != nil
    }

    var request: String? { record?.request ?? taken?.requestID.rawValue }

    func takesYes(_ peer: AddComputerPeer) -> Bool { peer.statement != nil && readiness[peer.id] != false }

    func stop() {
        stopCheck()
        telling.forEach { $0.cancel() }
    }
}

extension AddExchange.About {
    var keys: AddComputerMember { .init(deviceKey: deviceKey, ed25519: ed25519) }
}
