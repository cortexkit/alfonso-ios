import Foundation
import SubcFed

/// Read-side access to the app's fed device identity. The private key is
/// generated into the Keychain by SubcFed's FedKeychainPrivateKeyStore on first
/// access and never leaves it; this type only ever surfaces the PUBLIC key,
/// which the computer-side profile pins as this phone's identity.
package enum DeviceIdentity {
    /// Loads (creating on first call) the device's X25519 static public key.
    package static func staticPublicKeyHex(in keychain: AppKeychain = AppStores.current.keychain) async throws -> String {
        let store = keychain.phoneKeys()
        let publicKey = try await store.staticPublicKey()
        return HexEncoding.encode(publicKey)
    }
}
