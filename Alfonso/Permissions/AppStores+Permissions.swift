import Foundation

extension AppStores {
    var permissions: PermissionsMemory { store { PermissionsMemory(folder: places.permissions) } }
}
