import Foundation
import SubcFed

/// Pairs through the SubcFed library. It dials the addresses in the code, and a
/// second later also asks the computer over the person's account, for one that
/// those addresses don't reach: a rented server, or a phone on mobile data. It
/// proves the code's secret in the handshake and reports the computer's
/// decision. It saves nothing: `QRPairingModel` saves the computer once the
/// person confirms the computer accepted.
struct FedQRPairingDialer: QRPairingDialer {
    /// The phone's connection to its account.
    let account: @Sendable () async throws -> FedRendezvousClient
    /// How long the code's addresses wait for that connection. The device list
    /// was read over it a moment ago, so it's normally still open.
    var accountLimit: Duration = .seconds(2)

    func dial(_ code: FedPairingQR) async throws -> any QRPairingAttempt {
        // A client made for the code's computer. Its profile names the
        // computer and lists no addresses: the pairing dial uses the code's
        // hints and the account, and the computer is dialed normally, from the
        // paired list, once it is saved.
        let profile = try FedPeerProfile(
            peerIdentity: code.computerName,
            responderStaticPublicKey: code.computerStaticPublicKey,
            enrollmentClass: .human,
            isVerified: false,
            candidates: [])
        // Kept with the attempt: the key it attests during the handshake is
        // stored only once the computer grants the pairing.
        let attest = PhoneAppAttestProvider(computerKey: code.computerStaticPublicKey)
        let fed = SubcFedClient(
            profile: profile,
            keyStore: AppStores.current.keychain.phoneKeys(),
            // Pairing does not use durable session state. Keep its temporary
            // client isolated from the normal clients' shared transport store.
            stateStore: FedMemoryStateStore(),
            observedNetwork: { ObservedNetwork.snapshot() },
            appAttestProvider: attest)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            // Without the account's connection only the addresses are tried.
            let connection = await ShareSender.within(accountLimit, Task { try await account() })
            try Task.checkCancellation()
            let pending = try await fed.pair(qr: code, rendezvous: connection)
            guard !Task.isCancelled else {
                await pending.cancel()
                throw CancellationError()
            }
            return FedQRPairingAttempt(pending: pending, attest: attest)
        } onCancel: {
            // Cancelling this task doesn't stop the SDK from trying the
            // code's addresses one after another; cancelPairing() does. The
            // client is this attempt's own, so no other connection is touched.
            Task { await fed.cancelPairing() }
        }
    }
}

/// A pairing session the computer answered, as the library holds it.
struct FedQRPairingAttempt: QRPairingAttempt {
    let pending: FedPendingPairing
    let attest: PhoneAppAttestProvider

    var words: [String] { pending.words }

    func commitAttestation() async throws {
        try await attest.commitPairingKey()
    }

    func discardAttestation() async {
        await attest.discardPairingKey()
    }

    func decision() async -> QRPairingDecision {
        do {
            _ = try await pending.result()
            return .granted
        } catch {
            return Self.decision(for: error)
        }
    }

    func close() async {
        await pending.cancel()
    }

    /// The decision a failed result stands for. A reason this build doesn't
    /// know reads as no answer, which asks the person only to try again.
    static func decision(for error: Error) -> QRPairingDecision {
        guard let failure = error as? FedFailure else { return .failed }
        switch failure {
        case .moduleError(code: FedPushServiceRefusal.accountDeletionPending.rawValue, message: _, hostRefusal: _, detail: _):
            return .accountDeletionPending
        case let .pairingNotAccepted(reason):
            switch reason {
            case .declined: return .declined
            case .expired: return .expired
            default: return .noAnswer
            }
        case .cancelled:
            return .noAnswer
        default:
            return .failed
        }
    }
}
