import CryptoKit
import Foundation

/// A document copied out of the provider's temporary URL. Its name is metadata,
/// not part of the App Group path.
package struct ShareFile: Codable, Equatable, Sendable {
    private let file: String
    package let name: String
    package let mime: String
    package let byteCount: Int
    package let sha256: String

    package struct TooLarge: Error { package let byteCount: Int
        package init(byteCount: Int) {
            self.byteCount = byteCount
        }
    }

    private static func folder(_ root: URL) -> URL { root.appendingPathComponent("Files", isDirectory: true) }

    private static func url(file: String, in root: URL) throws -> URL {
        guard !file.isEmpty, file.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0)
            || (97...102).contains($0) || $0 == 45 }) else { throw CocoaError(.fileReadInvalidFileName) }
        return folder(root).appendingPathComponent(file)
    }

    package func url(in root: URL) throws -> URL { try Self.url(file: file, in: root) }

    package func checkedURL(in root: URL) throws -> URL {
        let url = try url(in: root)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, byteCount >= 0, byteCount <= ChatAttachmentFileLimit.maximumBytes,
              values.fileSize == byteCount else { throw CocoaError(.fileReadCorruptFile) }
        return url
    }

    package static func stage(from source: URL, name: String, mime: String, in root: URL) throws -> Self {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
        let limit = ChatAttachmentFileLimit.maximumBytes
        if let size = values.fileSize, size > limit { throw TooLarge(byteCount: size) }

        let file = UUID().uuidString
        let destination = try url(file: file, in: root)
        let manager = FileManager.default
        try manager.createDirectory(at: folder(root), withIntermediateDirectories: true)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard manager.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var hash = SHA256()
            var count = 0
            while true {
                // Release any Foundation buffers before reading the next piece.
                let copied = try autoreleasepool {
                    guard let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty else { return false }
                    count += bytes.count
                    guard count <= limit else { throw TooLarge(byteCount: count) }
                    hash.update(data: bytes)
                    try output.write(contentsOf: bytes)
                    return true
                }
                if !copied { break }
            }
            try output.synchronize()
            return Self(file: file, name: name, mime: mime, byteCount: count,
                        sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    package func copy(for share: String, index: Int, in root: URL) throws -> Self {
        // Each target owns its link, without duplicating a potentially large file.
        let file = "\(share)-\(index)"
        let destination = try Self.url(file: file, in: root)
        try FileManager.default.linkItem(at: checkedURL(in: root), to: destination)
        let directory = open(Self.folder(root).path, O_RDONLY)
        if directory >= 0 {
            _ = fsync(directory)
            close(directory)
        }
        return Self(file: file, name: name, mime: mime, byteCount: byteCount, sha256: sha256)
    }

    package func remove(in root: URL) {
        if let url = try? url(in: root) { try? FileManager.default.removeItem(at: url) }
    }

    package static func remove(share: String, root: URL) {
        for index in 0..<SharePhoto.maximumCount {
            if let url = try? url(file: "\(share)-\(index)", in: root) { try? FileManager.default.removeItem(at: url) }
        }
    }

    package static func prune(root: URL, now: Date = Date(), preserving: Set<String> = []) {
        let kept = preserving.union(ShareInboxItem.refusedAfterDeletion(in: root).flatMap {
            ($0.files ?? []).compactMap { try? $0.url(in: root).lastPathComponent }
        })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(root),
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               now.timeIntervalSince(date) > 30 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
