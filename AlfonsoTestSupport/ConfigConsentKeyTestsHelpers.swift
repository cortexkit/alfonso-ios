import CryptoKit
import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso
import Security

@MainActor
enum ConfigConsentKeyTestsHelpers {
    static let computer = ConfigConsentClient.sampleComputer

    /// The sample phone's fingerprint.
    static let phone = "75877bb41d393b5fb8455ce60ecd8dda"

    /// A store whose software keys are checked the way the enclave's are:
    /// the public key is worked out again from the stored key bytes.
    static func keyStore(_ maker: SoftwareApprovalKeyMaker,
                         keychain: InMemorySecretKeychain = InMemorySecretKeychain()) -> ConfigConsentKeyStore {
        ConfigConsentKeyStore(
            keychain: keychain, maker: maker,
            derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() },
            deleteStored: { keychain.remove(service: ConfigConsentKeyStore.service, account: ConfigConsentKeyStore.account) },
            deleteTapKey: {})
    }

    static func registry(enabled: Bool = true, phone: String? = ConfigConsentKeyTestsHelpers.phone,
                         keychain: InMemorySecretKeychain = InMemorySecretKeychain(), settings: UserDefaults? = nil)
        throws -> (ConfigConsentKeyRegistry, SoftwareApprovalKeyMaker) {
        let settings = try settings ?? #require(UserDefaults(suiteName: "consent-key-\(UUID().uuidString)"))
        let maker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
        return (ConfigConsentKeyRegistry(keys: keyStore(maker, keychain: keychain), enabled: enabled,
                                         phoneFingerprint: { phone }, settings: settings), maker)
    }

    static func reply(_ name: String) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.bare(try #require(ConfigConsentSamples.keyCases()[name]?["reply"])))
    }

    static func facts(_ name: String) throws -> ConfigConsentComputerFacts {
        let reply = try #require(ConfigConsentSamples.keyCases()[name]?["reply"] as? [String: String])
        return ConfigConsentComputerFacts(computer: reply["computer"]!, deviceFingerprint: reply["device_fingerprint"]!,
                                          pairingID: reply["pairing_id"]!)
    }

    nonisolated static let samplePhone = "75877bb41d393b5fb8455ce60ecd8dda"
}
