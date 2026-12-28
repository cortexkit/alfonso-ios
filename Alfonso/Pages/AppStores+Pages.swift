import Foundation

extension AppStores {
    @MainActor var pagesRunFully: PageRunFullyStore { mainStore { PageRunFullyStore(defaults: settings) } }
}
