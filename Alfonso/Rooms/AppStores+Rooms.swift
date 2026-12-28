import Foundation

extension AppStores {
    var rooms: RoomCacheStore { store { RoomCacheStore(directory: places.rooms, mayKeep: mayKeepCopies) } }
}
