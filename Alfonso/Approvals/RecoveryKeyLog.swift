import CryptoKit
import Foundation
import SignedKit
import Synchronization

/// The requests for a computer's recovery key that the person has said yes to and whose end this phone doesn't know yet.
///
/// A signed yes gives the key away. When its answer is lost, the page must not offer a second yes, or a no that takes nothing back, and that
/// has to hold after the app was ended as well. So each yes is written down here before it leaves, and stays until the rules have read what
/// became of it. An entry says how to recognise that end and holds nothing of what was signed.
///
/// Whoever answers approvals needs all entries. If one can't be read, nothing may be answered, so this throws and never leaves one out.
struct RecoveryKeyLog: Sendable {
    typealias Entry = ApprovalMachine.TransferAttempt

    enum Failure: Error { case unreadable }

    let folder: URL
    /// A deletion compares first, and no entry may be written in between.
    private static let writing = Mutex(())

    func entries() throws -> [Entry] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        // What isn't renamed yet was never complete, and its answer never left.
        return try files.filter { $0.pathExtension == "json" }.map { file in
            let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: file))
            guard self.file(entry.computer, entry.id).lastPathComponent == file.lastPathComponent else { throw Failure.unreadable }
            return entry
        }
    }

    /// Returns when the entry stands on the disk, also after a power cut. It takes the place of an earlier one for the same request.
    func write(_ entry: Entry) throws {
        let data = try JSONEncoder().encode(entry)
        try Self.writing.withLock { _ in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var folder = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let file = file(entry.computer, entry.id), draft = file.appendingPathExtension("part")
            try data.write(to: draft, options: .completeFileProtectionUntilFirstUserAuthentication)
            try Self.flush(draft)
            guard rename(draft.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try Self.flush(folder)
        }
    }

    /// Deletes this very entry. Another one for the same request stays.
    func delete(_ entry: Entry) throws {
        let file = file(entry.computer, entry.id)
        try Self.writing.withLock { _ in
            let data: Data
            do { data = try Data(contentsOf: file) } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
            guard try JSONDecoder().decode(Entry.self, from: data) == entry else { return }
            try FileManager.default.removeItem(at: file)
        }
    }

    func forgetAll() { try? FileManager.default.removeItem(at: folder) }

    /// Named by a hash, because an id can be any text and of any length.
    private func file(_ computer: String, _ id: String) -> URL {
        let name = SHA256.hash(data: Data("\(computer)\n\(id)".utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension("json")
    }

    /// Without this the disk may keep what was written in its own memory for a while.
    private static func flush(_ url: URL) throws {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(file) }
        guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
