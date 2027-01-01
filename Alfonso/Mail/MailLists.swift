import CryptoKit
import Foundation

/// A lookup touches only that Fonso's list. Only a complete fleet snapshot can prune the rest.
final class MailLists: Sendable {
    private let folder: URL
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.mail-lists", qos: .utility)
    private let present = LockedValue<Set<String>?>(nil)
    /// The lists of an earlier account are still there, because deleting them failed. Nothing is read or written until that has worked.
    private let isLeftOver = LockedValue(false)

    init(folder: URL) { self.folder = folder }

    func text(for fonso: String) async -> String? {
        await withCheckedContinuation { waiter in
            queue.async { [self] in waiter.resume(returning: isCleared() ? try? String(contentsOf: file(for: fonso), encoding: .utf8) : nil) }
        }
    }

    func keep(_ text: String?, for fonso: String) {
        queue.async { [self] in
            let file = file(for: fonso)
            guard let text else { try? FileManager.default.removeItem(at: file); return }
            guard isCleared(), present.withLock({ $0?.contains(fonso) != false }) else { return }
            do {
                var location = folder
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
                var attributes = URLResourceValues()
                attributes.isExcludedFromBackup = true
                try location.setResourceValues(attributes)
                try Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch { /* Without protected storage the list is not kept. */ }
        }
    }

    func retain(only fonsos: Set<String>) {
        present.withLock { $0 = fonsos }
        queue.async { [self] in
            let keep = Set(fonsos.map { file(for: $0).lastPathComponent })
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where !keep.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
        }
    }

    func clear() {
        queue.sync {
            isLeftOver.withLock { $0 = true }
            _ = isCleared()
        }
        present.withLock { $0 = nil }
    }

    /// Only on the queue.
    private func isCleared() -> Bool {
        isLeftOver.withLock { left in
            guard left else { return true }
            try? FileManager.default.removeItem(at: folder)
            left = FileManager.default.fileExists(atPath: folder.path)
            return !left
        }
    }

    private func file(for fonso: String) -> URL {
        let name = SHA256.hash(data: Data(fonso.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).list", directoryHint: .notDirectory)
    }
}

extension AppStores {
    var mailLists: MailLists { store { MailLists(folder: places.mailLists) } }
}
