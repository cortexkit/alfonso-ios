import CryptoKit
import Foundation

/// The rooms list, and the newest posts of each room the reader has opened,
/// kept on disk so the Rooms page and a room show what they showed last the
/// moment they open, before the paired computer has answered a read. The
/// files live in Caches, because the computer can serve all of them again.
///
/// Each room is stored with the computer that served it, named by that
/// computer's public key, which stays the same across launches as long as
/// the computer is paired. A room's posts are numbered in that computer's
/// log, and the next read asks for the posts after the newest one stored,
/// so only that computer can answer it; a room that another computer
/// serves now is read afresh.
final class RoomCacheStore: Sendable {
    static var shared: RoomCacheStore { AppStores.current.rooms }

    /// A room nobody has opened for this long is dropped.
    static let retention: TimeInterval = 14 * 24 * 60 * 60

    /// The rooms list as the Rooms page last showed it.
    struct StoredList: Codable, Sendable {
        struct Row: Codable, Sendable {
            var row: RoomsListRow
            /// The public key of the computer that serves the room.
            var computer: String
        }

        var rows: [Row]
    }

    /// The newest posts of one room, as its screen last showed them.
    struct StoredRoom: Codable, Sendable {
        var roomId: String
        /// The public key of the computer that served these posts.
        var computer: String
        var snapshot: RoomSnapshot?
        var events: [RoomEvent]
        /// How far the room's reads had answered when these posts were
        /// stored, as a sequence number in the room's log. The next read asks
        /// for the events after it.
        var lastSeq: UInt64
        /// Whether `events` begins at the room's first event.
        var reachedStart: Bool
        /// What the computer last said about whether the reader may post in
        /// the room and mark its posts read, so a room that takes no posts
        /// opens without a message bar. Nil when it didn't say.
        var canPost: Bool?
        var canAck: Bool?
    }

    let directory: URL
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.room-cache", qos: .utility)

    private let mayKeep: @Sendable () -> Bool

    init(directory: URL, mayKeep: @escaping @Sendable () -> Bool = { true }) {
        self.directory = directory
        self.mayKeep = mayKeep
    }

    /// The stored rooms list. Read on the caller's thread: it is a few
    /// kilobytes, read once when the rooms model is made.
    func loadList() -> StoredList? {
        guard let data = try? Data(contentsOf: listURL) else { return nil }
        return try? JSONDecoder().decode(StoredList.self, from: data)
    }

    func saveList(_ list: StoredList) {
        write(to: listURL) { try Self.encoder.encode(list) }
    }

    /// A room's stored posts. Read on the caller's thread, so a room's screen
    /// can draw them in its first frame; a room keeps only one page of posts,
    /// to keep that read small.
    func loadRoom(_ roomId: String) -> StoredRoom? {
        guard let data = try? Data(contentsOf: roomURL(roomId)),
              let room = try? JSONDecoder().decode(StoredRoom.self, from: data),
              room.roomId == roomId
        else { return nil }
        return room
    }

    func saveRoom(_ room: StoredRoom) {
        write(to: roomURL(room.roomId)) { try Self.encoder.encode(room) }
    }

    func storedBytes() async -> Int64 {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: StorageFileUsage.bytes(in: self.directory)) }
        }
    }

    /// Discards the saved rooms list and posts, not the rooms already on screen.
    func clear() async {
        await withCheckedContinuation { continuation in
            queue.async {
                try? FileManager.default.removeItem(at: self.directory)
                continuation.resume()
            }
        }
    }

    /// Removes the stored rooms nobody has opened for `retention`. The
    /// stored rooms list is exempt: the Rooms page opens on it at every
    /// launch, so it never goes unused.
    func pruneStale(now: Date = Date()) {
        let directory = directory
        let list = listURL
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.lastPathComponent != list.lastPathComponent {
                let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate
                if let saved, now.timeIntervalSince(saved) > Self.retention {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    /// Waits until every save and prune issued so far has finished, for tests.
    func settle() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Sorted keys make the same contents encode to the same bytes, so a save
    /// that changes nothing is noticed and skipped.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    /// Encodes and writes in the background. A file that already holds the
    /// same bytes isn't written again; only its date moves to now, because
    /// pruning reads that date as the last time the room was in use.
    private func write(to url: URL, encode: @escaping @Sendable () throws -> Data) {
        let directory = directory, mayKeep = mayKeep
        queue.async {
            guard mayKeep(), let data = try? encode() else { return }
            if let held = try? Data(contentsOf: url), held == data {
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date()], ofItemAtPath: url.path)
                return
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private var listURL: URL { directory.appendingPathComponent("list.json") }

    /// Named by a digest of the room's id, which may hold characters a file
    /// name can't.
    private func roomURL(_ roomId: String) -> URL {
        let digest = SHA256.hash(data: Data(roomId.utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("room-\(digest).json")
    }
}
