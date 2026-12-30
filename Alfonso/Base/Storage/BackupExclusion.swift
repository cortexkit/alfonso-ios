import Foundation

/// Keeps what the app stores out of iPhone and iCloud backups.
///
/// The files are copies of chats, boards and connection records that come from
/// the person's own computers. In a backup they would lie with Apple, and they
/// would be of no use on another phone: its keys are new, so it pairs again and
/// reads everything again.
package enum BackupExclusion {
    package static func applyAtLaunch(places: AppPlaces = AppStores.current.places, fileManager: FileManager = .default) {
        exclude(places.support, fileManager: fileManager)
        excludeChildren(of: places.support, fileManager: fileManager)
        if let group = places.group() {
            excludeChildren(of: group, fileManager: fileManager)
        }
    }

    /// iOS drops the mark when a file is replaced, but keeps it on a folder and
    /// applies it to everything inside. The shared container has no folder of
    /// ours around its files, so each of its entries gets the mark. `Library`
    /// is left out: iOS keeps the app's settings there.
    package static func excludeChildren(of folder: URL, fileManager: FileManager = .default) {
        let children = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isExcludedFromBackupKey])) ?? []
        for child in children where child.lastPathComponent != "Library" {
            exclude(child, fileManager: fileManager)
        }
    }

    package static func exclude(_ url: URL, fileManager: FileManager = .default) {
        var url = url
        guard fileManager.fileExists(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
