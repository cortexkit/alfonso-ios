import Foundation
import UIKit

extension PrivateKeychainMigration {
    /// Every item the app moves, with the Secure Enclave records checked
    /// against the enclave itself.
    static var app: PrivateKeychainMigration {
        let derive = ConfigConsentKeyStore.enclavePublicKey
        return PrivateKeychainMigration(
            keychain: .device,
            items: [
                KeychainDeviceApprovalActionKeyStore.item(derivePublicKey: derive),
                SecretDepositKey.keychainItem,
                SecretPhoneKeyStore.approvalItem(derivePublicKey: derive),
                SecurityFrameworkTokenBacking.item,
                EnrollmentTokenStore.live.item,
            ],
            families: [KeychainPhoneAppAttestKeys().family])
    }

    /// Starts the move when the phone is unlocked, off the main thread. Safe to
    /// call on every return to the foreground: once the marker exists, the run
    /// reads only the marker.
    @MainActor
    static func startIfUnlocked() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        let migration = app
        Task.detached(priority: .utility) { _ = migration.run() }
    }
}
