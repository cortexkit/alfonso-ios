import Foundation

extension AppStores {
    /// The checklist can be deleted from its own page, not by clearing Storage.
    var removedComputerKeyListBytes: Int64 {
        guard reachesOutside else { return 0 }
        let file = places.removedComputerKeyLists
        let aside = (try? FileManager.default.contentsOfDirectory(at: places.own, includingPropertiesForKeys: nil)) ?? []
        return StorageFileUsage.bytes(at: [file] + aside.filter {
            $0.lastPathComponent.hasPrefix(file.lastPathComponent + ".unreadable-")
        })
    }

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
