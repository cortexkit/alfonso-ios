import Foundation

extension AppStores {
    @MainActor var configConsentKeys: ConfigConsentKeyRegistry {
        mainStore {
            ConfigConsentKeyRegistry(
                keys: .using(ConfigConsentKeychain(calls: keychain.calls)), enabled: ConfigConsentBuild.canSign,
                phoneFingerprint: { [keychain] in await SecretVaultSession.thisPhoneFingerprint(in: keychain) },
                computerName: { [weak self] id in
                    (self.map { PairedComputerList.load(preferences: $0.sharedPreferences) } ?? [])
                        .first { $0.id == id }?.name ?? "unknown"
                }, tapKeys: TapKeyRegistry(keys: .using(ConfigConsentKeychain(calls: keychain.calls), owed: .kept(in: settings))))
        }
    }
}
