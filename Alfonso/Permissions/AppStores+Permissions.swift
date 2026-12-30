import Foundation

extension AppStores {
    var permissions: KeptLists { store { KeptLists(folder: places.permissions) } }
}
