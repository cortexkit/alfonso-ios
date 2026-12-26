import CryptoKit
import Foundation

/// The chats kept on the phone, so that one opens with its messages before
/// the computer has answered.
///
/// A file holds the bytes that the shared rules wrote (`ChatListFeed.copy`)
/// and read again; the phone never looks inside. All chats together stay
/// within a budget: the ones opened longest ago go first.
actor ChatListCopies {
    /// Which chat it is. Two computers can have a session of the same name.
    struct Key: Hashable, Sendable {
        let computer: String?
        let harness: String
        let session: String

        fileprivate var file: String {
            let name = [computer ?? "", harness, session].map { "\($0.utf8.count):\($0)" }.joined()
            return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined() + ".list"
        }
    }

    static let entries = 200
    static let bytesOfOne = 512 * 1_024
    static let bytesOfAll: Int64 = 32 * 1_024 * 1_024

    private let directory: URL
    private let budget: Int64
    /// What each file holds, so that a chat with nothing new isn't written.
    private var written: [String: SHA256.Digest] = [:]
    private var hasSwept = false
    /// How many chats were opened, and the first opening that may still write
    /// each file, or any. A screen that closes late, or one that was open while
    /// its chat was deleted, would otherwise bring old messages back.
    private var openings = 0
    private var firstWriter: [String: Int] = [:]
    private var firstWriterOfAll = 0

    private let mayKeep: @Sendable () -> Bool

    init(directory: URL, budget: Int64 = bytesOfAll, mayKeep: @escaping @Sendable () -> Bool = { true }) {
        self.directory = directory
        self.budget = budget
        self.mayKeep = mayKeep
    }

    /// The kept copy, or no bytes. Its file counts as opened now.
    func read(_ key: Key) -> Data {
        sweepOnce()
        let url = directory.appendingPathComponent(key.file)
        guard let data = try? Data(contentsOf: url) else { return Data() }
        written[key.file] = SHA256.hash(data: data)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    /// The kept copy for a screen that will write newer ones (`write`), and the
    /// number of this opening.
    func open(_ key: Key) -> (kept: Data, opening: Int) {
        openings += 1
        return (read(key), openings)
    }

    func has(_ key: Key) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(key.file).path)
    }

    /// Keeps a newer copy, unless the chat was deleted since `opening`, or a
    /// later opening has written one.
    func write(_ data: Data, for key: Key, by opening: Int) {
        guard opening >= max(firstWriterOfAll, firstWriter[key.file] ?? 0) else { return }
        firstWriter[key.file] = opening
        write(data, for: key)
    }

    func write(_ data: Data, for key: Key) {
        sweepOnce()
        let url = directory.appendingPathComponent(key.file)
        guard !data.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            written[key.file] = nil
            return
        }
        let digest = SHA256.hash(data: data)
        guard written[key.file] != digest || !FileManager.default.fileExists(atPath: url.path), mayKeep() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The date says when the chat was last opened, not last written.
        let opened = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            written[key.file] = digest
            try? FileManager.default.setAttributes([.modificationDate: opened ?? Date()], ofItemAtPath: url.path)
        } catch {
            written[key.file] = nil
        }
        keepWithinBudget()
    }

    func remove(_ key: Key) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(key.file))
        written[key.file] = nil
        firstWriter[key.file] = openings + 1
    }

    func clear() {
        firstWriterOfAll = openings + 1
        firstWriter.removeAll()
        try? FileManager.default.removeItem(at: directory)
        written.removeAll()
    }

    func storedBytes() -> Int64 { StorageFileUsage.bytes(in: directory) }

    /// Copies that an earlier version wrote in another form.
    private func sweepOnce() {
        guard !hasSwept else { return }
        hasSwept = true
        for url in files() where url.pathExtension != "list" { try? FileManager.default.removeItem(at: url) }
        keepWithinBudget()
    }

    private func keepWithinBudget() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        var held = files().compactMap { url -> (url: URL, bytes: Int64, opened: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }.sorted { $0.opened > $1.opened }
        var bytes = held.reduce(0) { $0 + $1.bytes }
        while bytes > budget, let last = held.popLast() {
            try? FileManager.default.removeItem(at: last.url)
            written[last.url.lastPathComponent] = nil
            bytes -= last.bytes
        }
    }

    private func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
    }
}
