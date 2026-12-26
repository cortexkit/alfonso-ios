import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct SentPhotoKey: Equatable, Sendable {
    let message: String
    let index: Int
}

/// Full-size copies of the photos this phone sent, so the phone shows its own
/// photos without downloading them back from the computer.
///
/// Each photo is stored once, named by a digest of its bytes, and found by
/// either of two names: the sent message and the position it was attached at,
/// known from the moment the reader taps Send, and the attachment id the
/// computer gave its upload, which is how a conversation page names it.
///
/// Library photos keep only a versioned Photos reference. Other sources live
/// in Application Support, excluded from backup; iOS must not purge the only
/// full-size copy while the computer is unable to serve it.
actor SentPhotoStore {
    static var shared: SentPhotoStore { AppStores.current.sentPhotos }
    /// 300 MiB bounds durable storage to roughly a hundred prepared photos.
    /// Oldest copies go first; looking at a photo does not extend its lifetime.
    static let defaultByteLimit = 300 * 1_024 * 1_024

    private let contents: URL
    private let names: URL
    private let libraries: URL
    private let libraryLoader: SentPhotoLibraryLoader
    private let byteLimit: Int
    private let now: @Sendable () -> Date
    private let mayKeep: @Sendable () -> Bool
    private var clearGeneration: UInt64 = 0

    init(
        directory: URL? = nil,
        legacyDirectory: URL? = nil,
        byteLimit: Int = SentPhotoStore.defaultByteLimit,
        libraryLoader: SentPhotoLibraryLoader = SentPhotoLibraryLoader(),
        now: @escaping @Sendable () -> Date = { Date() },
        mayKeep: @escaping @Sendable () -> Bool = { true }
    ) {
        let places = AppStores.current.places
        let root = directory ?? places.sentPhotos
        if directory == nil { Self.migrate(from: places.formerSentPhotos, to: root) }
        if let legacyDirectory { Self.migrate(from: legacyDirectory, to: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var excludedRoot = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedRoot.setResourceValues(values)
        contents = root.appendingPathComponent("contents", isDirectory: true)
        names = root.appendingPathComponent("names", isDirectory: true)
        libraries = root.appendingPathComponent("libraries", isDirectory: true)
        self.libraryLoader = libraryLoader
        self.byteLimit = byteLimit
        self.now = now
        self.mayKeep = mayKeep
    }

    /// Keeps a photo the reader is sending, under its message and position.
    func keep(_ bytes: Data, message: String, index: Int, libraryReference: SentPhotoLibraryReference? = nil) {
        keep(bytes, name: Self.messageName(message, index), libraryReference: libraryReference)
    }

    /// Keeps a sent photo under the attachment id its upload received.
    func keep(_ bytes: Data, attachmentID: String, libraryReference: SentPhotoLibraryReference? = nil) {
        keep(bytes, name: Self.attachmentName(attachmentID), libraryReference: libraryReference)
    }

    /// A restored outbox retains the sent record's id even when its payload no
    /// longer has in-memory Photos provenance. Copy the original alias verbatim.
    func link(message: String, index: Int, attachmentID: String) -> Bool {
        guard let entry = entry(name: Self.messageName(message, index)),
              entry.libraryReference != nil || !libraryReferences(digest: entry.digest).isEmpty
                || FileManager.default.fileExists(atPath: contents.appendingPathComponent(entry.digest).path)
        else { return false }
        guard let data = try? Data(contentsOf: nameURL(Self.messageName(message, index))) else { return false }
        return (try? data.write(to: nameURL(Self.attachmentName(attachmentID)), options: .atomic)) != nil
    }

    func bytes(message: String, index: Int) async -> Data? {
        await bytes(name: Self.messageName(message, index))
    }

    func bytes(attachmentID: String) async -> Data? {
        await bytes(name: Self.attachmentName(attachmentID))
    }

    /// A small copy for a conversation row, at most `maxPixelSize` on its long
    /// edge and turned upright, or nil when no copy is kept.
    func thumbnail(attachmentID: String, maxPixelSize: Int) async -> TranscriptAttachmentThumbnail? {
        await thumbnail(name: Self.attachmentName(attachmentID), maxPixelSize: maxPixelSize)
    }

    func thumbnail(message: String, index: Int, maxPixelSize: Int) async -> TranscriptAttachmentThumbnail? {
        let name = Self.messageName(message, index)
        let generation = clearGeneration
        if let entry = entry(name: name) {
            let references = entry.libraryReference.map { [$0] } ?? libraryReferences(digest: entry.digest)
            for reference in references {
                if let bytes = await libraryLoader.bytes(for: reference, networkAccessAllowed: false) {
                    guard generation == clearGeneration else { return nil }
                    return Self.thumbnail(bytes: bytes, maxPixelSize: maxPixelSize)
                }
                guard generation == clearGeneration else { return nil }
            }
        }
        return await thumbnail(name: name, maxPixelSize: maxPixelSize)
    }

    private func thumbnail(name: String, maxPixelSize: Int) async -> TranscriptAttachmentThumbnail? {
        // Row rendering must not download an iCloud original. Its preview comes
        // from the sent record or the computer; Photos is read only on opening.
        if let entry = entry(name: name),
           entry.libraryReference != nil || !libraryReferences(digest: entry.digest).isEmpty { return nil }
        guard let bytes = await bytes(name: name) else { return nil }
        return Self.thumbnail(bytes: bytes, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(bytes: Data, maxPixelSize: Int) -> TranscriptAttachmentThumbnail? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return TranscriptAttachmentThumbnail(
            bytes: output as Data, mime: "image/jpeg", width: image.width, height: image.height)
    }

    // MARK: Storage

    func storedBytes() -> Int64 {
        [contents, names, libraries].reduce(0) { $0 + StorageFileUsage.bytes(in: $1) }
    }

    /// Removes copies and lookup records, not the originals in the photo library or outbox.
    func clear() {
        clearGeneration &+= 1
        for directory in [names, libraries, contents] {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func keep(_ bytes: Data, name: String, libraryReference: SentPhotoLibraryReference?) {
        guard mayKeep() else { return }
        let digest = Self.hex(SHA256.hash(data: bytes))
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: contents, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: names, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: libraries, withIntermediateDirectories: true)
        let content = contents.appendingPathComponent(digest)
        var references = libraryReferences(digest: digest)
        if let libraryReference, !references.contains(libraryReference) { references.append(libraryReference) }
        if !references.isEmpty {
            guard let encoded = try? JSONEncoder().encode(references),
                  (try? encoded.write(to: libraries.appendingPathComponent(digest), options: .atomic)) != nil
            else { return }
            try? fileManager.removeItem(at: content)
            if let entry = try? JSONEncoder().encode(Entry(digest: digest, libraryReference: libraryReference)) {
                try? entry.write(to: nameURL(name), options: .atomic)
            }
            trim()
            return
        }
        if !fileManager.fileExists(atPath: content.path) {
            guard (try? bytes.write(to: content, options: .atomic)) != nil else { return }
            markUsed(content)
        }
        try? Data(digest.utf8).write(to: nameURL(name), options: .atomic)
        trim()
    }

    private func bytes(name: String) async -> Data? {
        let nameFile = nameURL(name)
        guard let entry = entry(name: name) else { return nil }
        let digest = entry.digest
        let generation = clearGeneration
        if let reference = entry.libraryReference {
            let bytes = await libraryLoader.bytes(for: reference)
            return generation == clearGeneration ? bytes : nil
        }
        // An older byte-backed alias may share a blob removed as a duplicate
        // of a library photo. Keep every known version, not only the last one.
        let references = libraryReferences(digest: digest)
        if !references.isEmpty {
            for reference in references {
                let bytes = await libraryLoader.bytes(for: reference)
                guard generation == clearGeneration else { return nil }
                if let bytes { return bytes }
                if Task.isCancelled { return nil }
            }
            return nil
        }
        let content = contents.appendingPathComponent(digest)
        guard let bytes = try? Data(contentsOf: content) else {
            // An evicted copy must not leave a name that appears readable.
            try? FileManager.default.removeItem(at: nameFile)
            return nil
        }
        return bytes
    }

    /// Names are stored under a digest too: an attachment id is the computer's
    /// string, and need not be a safe file name.
    private func nameURL(_ name: String) -> URL {
        names.appendingPathComponent(String(Self.hex(SHA256.hash(data: Data(name.utf8))).prefix(32)))
    }

    private struct Entry: Codable {
        let digest: String
        let libraryReference: SentPhotoLibraryReference?
    }

    private func entry(name: String) -> Entry? {
        guard let data = try? Data(contentsOf: nameURL(name)) else { return nil }
        if let entry = try? JSONDecoder().decode(Entry.self, from: data) { return entry }
        guard let digest = String(data: data, encoding: .utf8), digest.count == 64,
              digest.allSatisfy({ $0.isHexDigit }) else { return nil }
        return Entry(digest: digest, libraryReference: nil)
    }

    private func libraryReferences(digest: String) -> [SentPhotoLibraryReference] {
        guard let data = try? Data(contentsOf: libraries.appendingPathComponent(digest)) else { return [] }
        return (try? JSONDecoder().decode([SentPhotoLibraryReference].self, from: data)) ?? []
    }

    /// Records insertion time; reads must not change oldest-first eviction.
    private func markUsed(_ url: URL) {
        try? FileManager.default.setAttributes([.creationDate: now()], ofItemAtPath: url.path)
    }

    /// Removes the oldest copies until the rest fit in `byteLimit`.
    /// A name left pointing at a removed copy is cleared when it is next read.
    private func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: contents, includingPropertiesForKeys: Array(keys))
        else { return }
        var entries = files.compactMap { url -> (url: URL, size: Int, used: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.creationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > byteLimit else { return }
        entries.sort { $0.used < $1.used }
        for entry in entries where total > byteLimit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private static func messageName(_ message: String, _ index: Int) -> String {
        "message:\(message):\(index)"
    }

    private static func migrate(from legacy: URL, to root: URL) {
        // Retry partial migrations on later launches, without overwriting newer
        // aliases already registered in Application Support.
        let manager = FileManager.default
        for name in ["contents", "names", "libraries"] {
            let old = legacy.appendingPathComponent(name, isDirectory: true)
            let destination = root.appendingPathComponent(name, isDirectory: true)
            guard let files = try? manager.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) else { continue }
            try? manager.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in files {
                let target = destination.appendingPathComponent(file.lastPathComponent)
                if manager.fileExists(atPath: target.path) { try? manager.removeItem(at: file) }
                else { try? manager.moveItem(at: file, to: target) }
            }
            if (try? manager.contentsOfDirectory(atPath: old.path).isEmpty) == true { try? manager.removeItem(at: old) }
        }
        if (try? manager.contentsOfDirectory(atPath: legacy.path).isEmpty) == true { try? manager.removeItem(at: legacy) }
    }

    private static func attachmentName(_ attachmentID: String) -> String {
        "attachment:\(attachmentID)"
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
