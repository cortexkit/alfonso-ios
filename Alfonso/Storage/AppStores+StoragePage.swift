import Foundation

extension AppStores {
    /// Ask for it on a counting task, not when the page is built: it makes the
    /// sent-photo store.
    var storage: StorageStores {
        store {
            StorageStores(
                chats: chatCopies, toolDesigns: toolDesigns, sentPhotos: sentPhotos, previews: thumbnails, rooms: rooms,
                boards: boards, creatures: avatarGenomes, logs: connectionLog,
                waitingLocations: StorageStores.waitingLocations(in: places))
        }
    }
}
