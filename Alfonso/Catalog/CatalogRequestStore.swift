import CryptoKit
import Foundation
import os
import SignedKit

/// The installations that have left this phone and whose end nobody knows yet, in the form that the shared rules have made. After a new start
/// of the app the computer is asked what became of them. Each account has its own.
///
/// What was signed for a request stands in the same file. That's as good as the permissions themselves, so the files are encrypted until the
/// first unlock after a start and are in no backup.
///
/// The files are small, and everything happens at once on the main actor: a request is on the disk before the turn ends that has made it, and
/// nothing is written any more after its account has been left.
@MainActor
struct CatalogRequestStore {
    private let folder: URL
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "catalog")

    nonisolated init(folder: URL) { self.folder = folder }

    /// Those of one account. The others' go: an account that this phone has left can't be asked about any more.
    /// Without an account's id nothing goes: it can be missing for a moment while the app signs in again.
    func of(account: String) -> CatalogRequestStore {
        let own = Self.name(account)
        for other in files(in: folder) where !account.isEmpty && other.lastPathComponent != own { try? FileManager.default.removeItem(at: other) }
        return .init(folder: folder.appending(path: own, directoryHint: .isDirectory))
    }

    var holdsAny: Bool { !files(in: folder).isEmpty }

    /// One that can't be read hides none of the others.
    func found() -> [CatalogRules.StoredRecord] {
        files(in: folder).compactMap { file in
            guard let kept = kept(in: file) else {
                Self.log.error("a request for an installation can't be read")
                return nil
            }
            return .init(key: kept.key, record: kept.record)
        }.sorted { $0.key < $1.key }
    }

    /// Whether it's on the disk, whole.
    func write(_ record: CatalogRules.Record) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var file = file(record.key)
            try JSONEncoder().encode(Kept(key: record.key, record: record.record, signed: record.sealed))
                .write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
            return true
        } catch { return false }
    }

    /// What was signed for this request. Nil when it can't be read.
    func signed(_ key: String) -> Data? { kept(in: file(key))?.signed.map { Data($0.utf8) } }

    func delete(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    /// For leaving the account.
    nonisolated func forgetAll() { try? FileManager.default.removeItem(at: folder) }

    private struct Kept: Codable { let key: String, record: String, signed: String? }

    private func kept(in file: URL) -> Kept? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }

    private func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// Named by a hash, because a key can be any text.
    private static func name(_ key: String) -> String { SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func file(_ key: String) -> URL { folder.appending(path: "\(Self.name(key)).request", directoryHint: .notDirectory) }
}
