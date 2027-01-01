import Foundation

extension AppStores {
    /// An isolated container has no access to the installed phone's keys.
    var canUsePhoneKeys: Bool { reachesOutside }

    @MainActor var configConsentKeys: ConfigConsentKeyRegistry {
        mainStore {
            ConfigConsentKeyRegistry(
                keys: .using(ConfigConsentKeychain(calls: keychain.calls)), enabled: canUsePhoneKeys && ConfigConsentBuild.canSign,
                phoneFingerprint: { [keychain] in await SecretVaultSession.thisPhoneFingerprint(in: keychain) },
                log: connectionLog,
                computerName: { [weak self] id in
                    (self.map { PairedComputerList.load(preferences: $0.sharedPreferences) } ?? [])
                        .first { $0.id == id }?.name ?? "unknown"
                }, tapKeys: canUsePhoneKeys ? TapKeyRegistry(keys: .using(ConfigConsentKeychain(calls: keychain.calls), owed: .kept(in: settings))) : nil,
                settings: settings)
        }
    }
}
