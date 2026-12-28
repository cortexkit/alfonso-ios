import Foundation

extension AppStores {
    var permissions: PermissionsCache { store { PermissionsCache(directory: places.permissions) } }
}
