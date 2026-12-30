import Foundation

enum StorageRow: String, CaseIterable, Sendable {
    case chats, sentPhotos, previews, roomsAndBoards, creatures, waiting, logs

    var canClear: Bool { self != .waiting }

    /// Copies of what the person's computers hold. They load again from there,
    /// so they go when a computer or this phone is removed.
    static let copies: [StorageRow] = [.chats, .sentPhotos, .previews, .roomsAndBoards]
}

struct StorageUsage: Sendable {
    private let read: @Sendable (StorageRow) async -> Int64
    private let erase: @Sendable (StorageRow) async -> Void
    let bytesWithoutRow: @Sendable () -> Int64

    init(bytes: @escaping @Sendable (StorageRow) async -> Int64,
         clear: @escaping @Sendable (StorageRow) async -> Void,
         bytesWithoutRow: @escaping @Sendable () -> Int64 = { 0 }) {
        read = bytes
        erase = clear
        self.bytesWithoutRow = bytesWithoutRow
    }

    func bytes(for row: StorageRow) async -> Int64 { await read(row) }

    func clear(_ rows: [StorageRow]) async {
        await withTaskGroup(of: Void.self) { group in
            for row in rows where row.canClear {
                group.addTask { await erase(row) }
            }
        }
    }

    /// The Settings menu uses the same accounting and formatting as the detail page.
    static func totalSize() async -> String {
        let usage = live
        let total = await withTaskGroup(of: Int64.self) { group in
            for row in StorageRow.allCases {
                group.addTask { await usage.bytes(for: row) }
            }
            return await group.reduce(usage.bytesWithoutRow(), +)
        }
        return format(total)
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    static var live: StorageUsage {
        let stores = AppStores.current
        return StorageUsage(bytes: { await stores.storage.bytes(for: $0) }, clear: { await stores.storage.clear($0) },
                            bytesWithoutRow: { stores.removedComputerKeyListBytes })
    }
}

struct StorageStores: Sendable {
    let chats: ChatListCopies
    let toolDesigns: ToolDesignCopies
    let sentPhotos: SentPhotoStore
    let previews: OccipitalThumbnailStore
    let rooms: RoomCacheStore
    let boards: BoardSnapshotStore
    let creatures: AvatarGenomeDiskStore
    let logs: ConnectionLog
    // The send stores are deliberately represented by read-only accounting roots.
    let waitingLocations: [URL]

    static func waitingLocations(in places: AppPlaces) -> [URL] {
        var directories = [places.outbox, places.unsentDrafts, places.written, places.chatUploads, places.voiceRecordings]
        directories += (try? WrittenStore.recoveredDirectories(for: places.written)) ?? []
        if let share = ShareFolder.folder(in: places.group()) {
            // ShareFile keeps documents apart from photos; FedShareLedger keeps upload records and payloads.
            directories += [ShareInboxItem.folder(in: share), SharePending.folder(in: share), SharePhoto.folder(share),
                            share.appendingPathComponent("Files", isDirectory: true),
                            share.appendingPathComponent("fed-share-payloads", isDirectory: true),
                            share.appendingPathComponent("fed-share-ledger.json")]
        }
        return directories
    }

    func bytes(for row: StorageRow) async -> Int64 {
        switch row {
        case .chats: await chats.storedBytes() + toolDesigns.storedBytes()
        case .sentPhotos: await sentPhotos.storedBytes()
        case .previews: await previews.storedBytes()
        case .roomsAndBoards:
            await rooms.storedBytes() + boards.storedBytes()
        case .creatures: creatures.storedBytes()
        case .waiting: StorageFileUsage.bytes(at: waitingLocations)
        case .logs: await logs.storedBytes()
        }
    }

    func clear(_ row: StorageRow) async {
        switch row {
        case .chats:
            await chats.clear()
            toolDesigns.clear()
        case .sentPhotos: await sentPhotos.clear()
        case .previews: await previews.clear()
        case .roomsAndBoards:
            await rooms.clear()
            await boards.clear()
        case .creatures: creatures.clear()
        case .waiting: break
        case .logs: await logs.clear()
        }
    }
}
