import Foundation

/// Creature genomes kept on disk under their fingerprint, so a cold launch
/// draws the fleet's creatures without asking the computer again for genomes
/// the phone already holds.
///
/// A fingerprint names one genome forever: a re-roll gives the agent a new
/// fingerprint rather than changing what an old one names. So a file here is
/// written once and never rewritten, and one that can't be read is fetched
/// again. Files live in the caches directory, which iOS may clear when storage
/// runs low; past `maximumEntries` the oldest are removed. A failed write is
/// not an error either: the genome is fetched again on a later launch.
struct AvatarGenomeDiskStore: Sendable {
    let directory: URL
    var maximumEntries = 256
    private static let diskLock = NSLock()

    /// The app's store, in its caches directory.
    static var standard: AvatarGenomeDiskStore { AppStores.current.avatarGenomes }

    struct Entry: Codable, Equatable, Sendable {
        let genome: String
        let type: String
        let version: Int?
    }

    func load(fingerprint: String) -> Entry? {
        Self.diskLock.lock()
        defer { Self.diskLock.unlock() }
        guard let url = fileURL(for: fingerprint),
              let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              Self.isHex(entry.genome)
        else { return nil }
        return entry
    }

    func save(_ entry: Entry, fingerprint: String) {
        Self.diskLock.lock()
        defer { Self.diskLock.unlock() }
        guard let url = fileURL(for: fingerprint), Self.isHex(entry.genome),
              let data = try? JSONEncoder().encode(entry)
        else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        pruneToLimit()
    }

    func storedBytes() -> Int64 {
        Self.diskLock.withLock { StorageFileUsage.bytes(in: directory) }
    }

    /// Discards the saved genomes, not the creatures already drawn on screen.
    func clear() {
        Self.diskLock.withLock { _ = try? FileManager.default.removeItem(at: directory) }
    }

    /// The file for a fingerprint, or nil when the fingerprint is not plain
    /// hex. Fingerprints come from the computer, and anything else is refused
    /// before it can name a path.
    private func fileURL(for fingerprint: String) -> URL? {
        guard (16...128).contains(fingerprint.utf8.count), Self.isHex(fingerprint) else { return nil }
        return directory.appendingPathComponent(fingerprint + ".json", isDirectory: false)
    }

    private static func isHex(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
                || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
        }
    }

    private func pruneToLimit() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > maximumEntries
        else { return }
        let oldestFirst = files.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast)
        }.sorted { $0.1 < $1.1 }
        for (url, _) in oldestFirst.prefix(files.count - maximumEntries) {
            try? manager.removeItem(at: url)
        }
    }
}
