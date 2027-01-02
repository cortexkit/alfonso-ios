import LocalAuthentication
import SignedKit
import UIKit

extension UpdateRound.Hands {
    /// This phone's key for confirmations on its computers, which also signs changed settings, and where that key counts.
    static func live(_ environment: AppEnvironment, stores: AppStores, standings: ApprovalStandings) -> Self {
        let token = UUID()
        let keys = ConfigConsentKeyStore.using(ConfigConsentKeychain(calls: stores.keychain.calls))
        let signer: @Sendable () -> (any ContextualApprovalSigner)? = { (try? keys.load()) as? any ContextualApprovalSigner }
        // A computer may still hold an earlier key of this phone.
        let pairing: @MainActor (String) -> String? = { computer in
            guard let key = signer().flatMap({ try? $0.publicKeyX963() }),
                  let known = ConfirmationKeyPairings.load(stores.settings)[computer],
                  known.keyFingerprint == ConfigConsentKeyStore.fingerprint(publicKey: key) else { return nil }
            return known.pairingID
        }
        return Self(
            me: { await QRPairingModel.phoneFingerprint() },
            pairing: pairing,
            countsThere: { [weak standings] computer in
                switch standings?.owners[computer]?.standing {
                case .counts: pairing(computer) == nil ? .notKnown : .yes
                case .waits: pairing(computer) == nil ? .notKnown : .asksFirst
                case .notListed, .noKey: .no
                case .notKnown, nil: .notKnown
                }
            },
            wantStandings: { [weak standings] in standings?.wantAll(token, $0) },
            sign: { [weak environment] statement, reason in
                guard let environment else { return .impossible }
                let signing = AddComputerSigning.live(environment.deviceApprovals, computersKey: signer)
                let end = await signing.sign(approval: nil, statement: statement, reason: reason) {
                    await MainActor.run { UIApplication.shared.applicationState == .active }
                }
                return switch end {
                case .signed(_, let signature?): .signature(signature)
                case .cancelled, .notAsked: .cancelled
                default: .impossible
                }
            })
    }
}
