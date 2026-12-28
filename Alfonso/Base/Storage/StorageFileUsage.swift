import Foundation

package enum StorageFileUsage {
    /// Counts regular-file bytes without reading the files or following symlinks.
    package static func bytes(in directory: URL) -> Int64 {
        bytes(at: [directory])
    }

    package static func bytes(at locations: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .fileResourceIdentifierKey]
        var seen: Set<AnyHashable> = []
        var total: Int64 = 0
        func count(_ file: URL) {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return }
            // A share and its outbox entry can be two hard links to the same bytes.
            if let identity = values.fileResourceIdentifier as? AnyHashable,
               !seen.insert(identity).inserted { return }
            total += Int64(size)
        }
        for location in locations {
            let values = try? location.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { count(location); continue }
            guard let files = FileManager.default.enumerator(
                at: location, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let file as URL in files { count(file) }
        }
        return total
    }
}
