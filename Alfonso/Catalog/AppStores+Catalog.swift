import Foundation

extension AppStores {
    @MainActor var catalogLogos: CatalogLogoStore { mainStore { CatalogLogoStore.makeShared(directory: places.catalogLogos) } }
    @MainActor var catalogPluginFaces: CatalogPluginFaces {
        mainStore { CatalogPluginFaces.makeShared(file: places.catalogPluginFaces) }
    }
}
