import Foundation

extension AppStores {
    var catalogLists: KeptLists { store { KeptLists(folder: places.catalogLists) } }
    var catalogRequests: CatalogRequestStore { store { CatalogRequestStore(folder: places.catalogRequests) } }
    @MainActor var catalogLogos: CatalogLogoStore {
        mainStore { CatalogLogoStore.makeShared(directory: places.catalogLogos, online: reachesOutside) }
    }
    @MainActor var catalogPluginFaces: CatalogPluginFaces {
        mainStore { CatalogPluginFaces.makeShared(file: places.catalogPluginFaces, online: reachesOutside) }
    }
}
