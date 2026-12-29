import Foundation

extension AppStores: AppearanceStores {
    @MainActor package var appearance: AppearancePreference {
        mainStore {
            self === Self.installed
                ? .installed : AppearancePreference(defaults: sharedPreferences.store(forKey: AppearancePreference.key))
        }
    }

    @MainActor package var siteIcons: SiteIconStore {
        mainStore {
            reachesOutside ? SiteIconStore.makeShared(directory: places.siteIcons) : SiteIconStore(network: nil, directory: nil)
        }
    }
}
