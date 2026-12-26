import CryptoKit
import Foundation

/// The last board each agent served, kept on disk so the home screen shows
/// every board the moment the app opens, before the computer is asked.
///
/// A file holds one board.state reply, minus any ask the board embeds: asks
/// never reach the phone's disk, and the page's list of what needs the reader
/// comes from the live asks anyway. The files live in Caches, because every
/// one of them can be read again from the computer.
final class BoardSnapshotStore: Sendable {
    static var shared: BoardSnapshotStore { AppStores.current.boards }

    /// Keep only boards the phone has used recently.
    static let retention: TimeInterval = 14 * 24 * 60 * 60

    let directory: URL
    private let queue = DispatchQueue(
        label: "io.cortexkit.alfonso.board-snapshots", qos: .utility)

    private let mayKeep: @Sendable () -> Bool

    init(directory: URL, mayKeep: @escaping @Sendable () -> Bool = { true }) {
        self.directory = directory
        self.mayKeep = mayKeep
    }

    /// The stored reply for a board. Read on the caller's thread: a board is a
    /// few kilobytes, and reading it costs far less than a frame.
    func load(agentID: String) -> Data? {
        try? Data(contentsOf: fileURL(agentID: agentID))
    }

    /// Stores a board.state reply in the background, without its asks.
    func save(_ reply: Data, agentID: String) {
        let url = fileURL(agentID: agentID)
        let directory = directory, mayKeep = mayKeep
        queue.async {
            guard mayKeep(), let stored = Self.withoutAsks(reply) else { return }
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            try? stored.write(to: url, options: .atomic)
        }
    }

    /// Discards a snapshot once the computer confirms the agent has no board.
    func remove(agentID: String) {
        let url = fileURL(agentID: agentID)
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    func storedBytes() async -> Int64 {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: StorageFileUsage.bytes(in: self.directory)) }
        }
    }

    /// Discards the saved snapshots, not the boards already on screen.
    func clear() async {
        await withCheckedContinuation { continuation in
            queue.async {
                try? FileManager.default.removeItem(at: self.directory)
                continuation.resume()
            }
        }
    }

    /// Marks a stored board as in use by moving its file's date to now, so
    /// pruning keeps it. For a board the computer reports unchanged, which
    /// leaves nothing new to store.
    func markInUse(agentID: String, now: Date = Date()) {
        let url = fileURL(agentID: agentID)
        queue.async {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
    }

    /// The revision each stored board was served at, by agent. Read on the
    /// store's queue, so the first check after launch reads no files on the
    /// main thread. A board with no stored copy, or a copy without a version,
    /// is left out.
    func storedRevisions(agentIDs: [String]) async -> [String: BoardRevision] {
        let files = agentIDs.map { (agentID: $0, url: fileURL(agentID: $0)) }
        return await withCheckedContinuation { continuation in
            queue.async {
                var revisions: [String: BoardRevision] = [:]
                for file in files {
                    guard let data = try? Data(contentsOf: file.url),
                          let revision = BoardStateDecoding.revision(from: data)
                    else { continue }
                    revisions[file.agentID] = revision
                }
                continuation.resume(returning: revisions)
            }
        }
    }

    /// Removes the boards nobody has saved for `retention`.
    func pruneStale(now: Date = Date()) {
        let directory = directory
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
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

    /// A board.state reply with every ask block taken out, or nil when the
    /// reply isn't a JSON object, which the decoder couldn't read either.
    static func withoutAsks(_ reply: Data) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        else { return nil }
        if let blocks = root["blocks"] as? [Any] {
            root["blocks"] = blocks.filter { block in
                ((block as? [String: Any])?["kind"] as? String) != "ask"
            }
        }
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// Hash the opaque ID so it can safely be part of a file name. The prefix
    /// keeps these files distinct from older snapshots named by session.
    private func fileURL(agentID: String) -> URL {
        let digest = SHA256.hash(data: Data(agentID.utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("agent-\(digest).json")
    }
}
