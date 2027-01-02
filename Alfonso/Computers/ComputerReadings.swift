import CryptoKit
import Foundation

/// Keeps the original reply bytes without names or an index on disk.
final class ComputerReadings: Sendable {
    static let maximum = 1_048_576
    private let folder: URL
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.computer-readings", qos: .utility)
    // Accessed only on the queue. Failed removal must not make old files readable again.
    private let blocked = LockedValue(false)

    init(folder: URL) { self.folder = folder }

    func kept(for key: String, account: String) async -> Data? {
        await withCheckedContinuation { waiter in
            queue.async { [self] in
                guard eraseIfNeeded(), let handle = try? FileHandle(forReadingFrom: file(key, account)) else {
                    waiter.resume(returning: nil)
                    return
                }
                defer { try? handle.close() }
                let bytes = try? handle.read(upToCount: Self.maximum + 1)
                waiter.resume(returning: bytes.flatMap { $0.count <= Self.maximum ? $0 : nil })
            }
        }
    }

    func keep(_ bytes: Data, for key: String, account: String, whileCurrent: @escaping @Sendable () -> Bool) {
        guard bytes.count <= Self.maximum else { return }
        queue.async { [self] in
            guard whileCurrent(), eraseIfNeeded() else { return }
            let place = file(key, account)
            // An older answer that stayed there would be taken for the last one.
            if (try? store(bytes, at: place)) == nil { try? FileManager.default.removeItem(at: place) }
        }
    }

    private func store(_ bytes: Data, at place: URL) throws {
        var location = folder
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        try bytes.write(to: place, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func retain(only keys: Set<String>, account: String) {
        queue.async { [self] in
            guard eraseIfNeeded() else { return }
            let names = Set(keys.map { file($0, account).lastPathComponent })
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where !names.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
        }
    }

    func remove(_ key: String, account: String) {
        queue.async { [self] in try? FileManager.default.removeItem(at: file(key, account)) }
    }

    func clear() {
        queue.sync {
            blocked.withLock { $0 = true }
            _ = eraseIfNeeded()
        }
    }

    private func eraseIfNeeded() -> Bool {
        blocked.withLock { blocked in
            guard blocked else { return true }
            try? FileManager.default.removeItem(at: folder)
            blocked = FileManager.default.fileExists(atPath: folder.path)
            return !blocked
        }
    }

    private func file(_ key: String, _ account: String) -> URL {
        // Account separation still holds after a restart if erasing the former account's files failed.
        let name = SHA256.hash(data: Data("\(account.utf8.count):\(account)\(key)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).reading", directoryHint: .notDirectory)
    }
}

extension AppStores {
    var computerReadings: ComputerReadings { store { ComputerReadings(folder: places.computerReadings) } }
}
