import Foundation
import Synchronization

/// Deletes the staged files an earlier run of the app left in a `.drafts`
/// folder. A staged file is deleted with its last reference, and an app that
/// iOS closes never gets to do that, so whatever lies there when the app
/// starts belongs to no one.
enum DraftFileSweep {
    /// The folders this run has already looked through.
    private static let swept = Synchronization.Mutex<Set<String>>([])

    static func folder(in root: URL) -> URL {
        root.appendingPathComponent(".drafts", isDirectory: true)
    }

    /// Only the first call for a folder does anything. Whoever adds a file
    /// calls this first, so a sweep can't start once a file of this run is
    /// there. It deletes only the names it found, and every new file has a
    /// name of its own, so the deleting can go on in the background.
    @discardableResult
    static func emptyOnce(in root: URL) -> Task<Void, Never>? {
        let folder = folder(in: root)
        // A path resolves the same way every time only once it exists.
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let abandoned = swept.withLock { swept -> [URL] in
            guard swept.insert(folder.resolvingSymlinksInPath().path).inserted else { return [] }
            return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        guard !abandoned.isEmpty else { return nil }
        return Task.detached(priority: .utility) {
            for file in abandoned { try? FileManager.default.removeItem(at: file) }
        }
    }
}
