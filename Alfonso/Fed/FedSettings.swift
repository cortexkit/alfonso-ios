import Foundation

/// This phone's account pins and connection preferences.
///
/// The computers it pairs with are kept in `PairedComputerList`. Key custody
/// isn't here either: the device private key lives in the Keychain through
/// SubcFed's `FedKeychainPrivateKeyStore`.
struct FedSettings: Codable, Equatable, Sendable {
    /// Account signing-key pin (public material): key_id + Ed25519 pubkey hex.
    /// Persisted automatically by enrollment; editable in Settings for
    /// recovery on devices enrolled before the enroll path stored it.
    var accountKeyId: String = ""
    var accountSigningPubkeyHex: String = ""
    /// The account this device enrolled into, recorded at the first enrollment.
    ///
    /// Registry storage is partitioned by account, so a device that later enrolls
    /// into a DIFFERENT one silently stops sharing a world with its peers: both
    /// accounts hold a valid record of it, neither can see the other, and no error
    /// is possible anywhere. Pinning the value is what makes the second enrollment
    /// refusable.
    var accountULID: String = ""
    /// The folder, under `SubcFed/` in Application Support, where SubcFed keeps
    /// this phone's connection state: its send log and what each computer has
    /// confirmed. There is one per phone, shared by every computer.
    ///
    /// Builds before the computer list named this folder after the paired
    /// computer's label, which was `legacyPeerLabel` unless someone changed it,
    /// so a phone keeps the name it already uses. A new name would leave the
    /// stored state behind, and SubcFed then refuses to connect until the
    /// phone enrolls again.
    var stateStoreNamespace: String = FedSettings.legacyPeerLabel

    /// The label older builds gave the paired computer by default.
    static let legacyPeerLabel = "home-mac"

    /// WAN readiness: the signing-key pin is present (the device token's
    /// presence is checked separately — it lives in the Keychain).
    var hasSigningKeyPin: Bool {
        !accountKeyId.trimmingCharacters(in: .whitespaces).isEmpty
            && HexEncoding.decode(accountSigningPubkeyHex)?.count == 32
    }

    static let defaultsKey = "fed.dev.peer.settings"

    init() {}

    /// Reads settings saved by any build, including one older than a field.
    ///
    /// Written out because the synthesized decoder ignores property defaults: a
    /// blob saved before a field existed has no key for it, and synthesis throws
    /// rather than using the default. That would drop the account pins, which
    /// cannot be recovered from anywhere on the device, every time a field is
    /// added.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FedSettings()
        accountKeyId = try container.decodeIfPresent(String.self, forKey: .accountKeyId)
            ?? defaults.accountKeyId
        accountSigningPubkeyHex = try container.decodeIfPresent(
            String.self, forKey: .accountSigningPubkeyHex) ?? defaults.accountSigningPubkeyHex
        accountULID = try container.decodeIfPresent(String.self, forKey: .accountULID)
            ?? defaults.accountULID
        // A blob from before this field names the folder by the computer's
        // label, which those builds stored as `peerIdentity`.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let legacyLabel = (try? legacy.decodeIfPresent(String.self, forKey: .peerIdentity))
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        stateStoreNamespace = try container.decodeIfPresent(String.self, forKey: .stateStoreNamespace)
            ?? legacyLabel ?? defaults.stateStoreNamespace
    }

    /// Whether the stored settings exist but could not be read.
    ///
    /// Tracked so `save` can refuse to overwrite them. Every pin update loads,
    /// changes one field and saves; after a failed load that save would replace
    /// the stored pins and folder name with defaults, turning a read problem
    /// into permanent loss. The settings screen saves anyway, because there the
    /// person is deliberately entering the values; the unreadable bytes are
    /// still kept aside.
    private var loadedFromUnreadableStore = false

    /// Compares the settings themselves, and nothing else.
    ///
    /// Written out so `loadedFromUnreadableStore` is left out. It records how a
    /// value was obtained, not what it configures, so two values holding the
    /// same pins are the same settings.
    static func == (lhs: FedSettings, rhs: FedSettings) -> Bool {
        lhs.accountKeyId == rhs.accountKeyId
            && lhs.accountSigningPubkeyHex == rhs.accountSigningPubkeyHex
            && lhs.accountULID == rhs.accountULID
            && lhs.stateStoreNamespace == rhs.stateStoreNamespace
    }

    private enum CodingKeys: String, CodingKey {
        case accountKeyId, accountSigningPubkeyHex, accountULID
        case stateStoreNamespace
    }

    /// Keys older builds wrote that are only read, never written.
    private enum LegacyKeys: String, CodingKey {
        case peerIdentity
    }

    static func load(preferences: SharedPreferences = .current) -> FedSettings {
        guard let data = preferences.store(forKey: defaultsKey).data(forKey: defaultsKey) else {
            return FedSettings()
        }
        guard let decoded = try? JSONDecoder().decode(FedSettings.self, from: data) else {
            var fallback = FedSettings()
            fallback.loadedFromUnreadableStore = true
            return fallback
        }
        return decoded
    }

    /// Enrollment must distinguish a phone with no pin from an unreadable store.
    static func loadForEnrollment(preferences: SharedPreferences) throws -> FedSettings {
        let store = preferences.store(forKey: defaultsKey)
        let settings = load(preferences: preferences)
        guard !settings.loadedFromUnreadableStore,
              store.object(forKey: defaultsKey) == nil || store.data(forKey: defaultsKey) != nil else {
            throw EnrollmentError.accountSettingsUnreadable
        }
        return settings
    }

    /// Saves the settings. After a load that couldn't read the stored ones,
    /// only a save from the settings screen goes ahead (`replacingUnreadable`).
    func save(replacingUnreadable: Bool = false, preferences: SharedPreferences = .current) {
        guard loadedFromUnreadableStore == false || replacingUnreadable else { return }
        let defaults = preferences.store(forKey: Self.defaultsKey)
        // Settings this build cannot read are copied aside rather than replaced,
        // so a later build, or a person, can still recover the pins from them.
        if let existing = defaults.data(forKey: Self.defaultsKey),
           (try? JSONDecoder().decode(FedSettings.self, from: existing)) == nil {
            defaults.set(existing, forKey: Self.unreadableBackupKey)
        }
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// Where settings that failed to decode are kept when a deliberate save
    /// replaces them.
    static let unreadableBackupKey = "fed.dev.peer.settings.unreadable"

    static func forgetDeletedAccountTrust(preferences: SharedPreferences = .current) {
        if let shared = preferences.shared {
            forgetDeletedAccountTrust(preferences: SharedPreferences(shared: nil, legacy: preferences.legacy))
            forgetDeletedAccountTrust(preferences: SharedPreferences(shared: nil, legacy: shared))
            return
        }
        let store = preferences.store(forKey: defaultsKey)
        var settings = load(preferences: preferences)
        if settings.loadedFromUnreadableStore || (store.object(forKey: defaultsKey) != nil && store.data(forKey: defaultsKey) == nil) {
            store.removeObject(forKey: defaultsKey)
        } else {
            settings.accountULID = ""
            settings.accountKeyId = ""
            settings.accountSigningPubkeyHex = ""
            settings.save(preferences: preferences)
        }
        preferences.store(forKey: unreadableBackupKey).removeObject(forKey: unreadableBackupKey)
    }
}
