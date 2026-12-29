import Foundation

extension AppStores {
    @MainActor var catalogLogos: CatalogLogoStore {
        mainStore { CatalogLogoStore.makeShared(directory: places.catalogLogos, online: reachesOutside) }
    }
    @MainActor var catalogPluginFaces: CatalogPluginFaces {
        mainStore { CatalogPluginFaces.makeShared(file: places.catalogPluginFaces, online: reachesOutside) }
    }
}
