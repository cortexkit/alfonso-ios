import Foundation
import os

extension WrittenStore {
    enum Bytes: Sendable {
        case file(ChatAttachmentFile)
        case data(Data)
        /// A name already held in `files/`. Another row may hold it too.
        case stored(String)
    }

    struct NewFile: Sendable {
        let id: String
        let bytes: Bytes
        let name: String
        let mime: String
        let size: Int
        let sha256: String
        var longSide: Int? = nil
        var about: Data? = nil
    }

    struct File: Equatable, Sendable {
        let id: String
        let storedAs: String
        let name: String
        let mime: String
        let size: Int
        let sha256: String
        let longSide: Int?
        let about: Data?
        let upload: Data?
    }

    enum FileChange: Sendable {
        case upload(file: String, record: Data)
        case replaced(file: NewFile, record: Data)
    }

    enum Owner {
        case draft(String), message(String)

        var clause: String {
            switch self { case .draft: "draft = ?"; case .message: "message = ?" }
        }

        var key: SQLiteFile.Value {
            switch self { case .draft(let id), .message(let id): .text(id) }
        }

        var bindings: [SQLiteFile.Value] {
            switch self { case .draft: [key, .null]; case .message: [.null, key] }
        }
    }

    func write(files changes: [FileChange]) async -> Bool {
        await onWriter {
            self.mutate { db, released in
                for change in changes {
                    switch change {
                    case let .upload(file, record):
                        try self.beforeDiskChange(.beforeRows)
                        try db.run("UPDATE file SET upload = ? WHERE id = ?", [.blob(record), .text(file)])
                    case let .replaced(file, record):
                        guard let old = try self.file(file.id, in: db) else { continue }
                        let name = try self.saveBytes(file)
                        released.insert(old.storedAs)
                        try self.beforeDiskChange(.beforeRows)
                        try db.run("""
                            UPDATE file SET stored_as = ?, name = ?, mime = ?, size = ?, sha256 = ?, long_side = ?,
                                about = ?, upload = ? WHERE id = ?
                            """, self.fields(file, storedAs: name) + [.blob(record), .text(file.id)])
                    }
                }
            }
        }
    }

    func files(ofDraft place: Place) async -> Stored<[File]> {
        await onWriter { self.result { try self.files(of: .draft(Self.key(place)), in: self.open()) } }
    }

    func files(ofMessages ids: [String]) async -> Stored<[String: [File]]> {
        await onWriter {
            self.result {
                let db = try self.open()
                var found: [String: [File]] = [:]
                for id in ids { found[id] = try self.files(of: .message(id), in: db) }
                return found
            }
        }
    }

    func files(of owner: Owner, in db: SQLiteFile) throws -> [File] {
        try db.rows("SELECT \(Self.fileColumns) FROM file WHERE \(owner.clause) ORDER BY position, id", [owner.key], Self.fileRow)
    }

    private func file(_ id: String, in db: SQLiteFile) throws -> File? {
        try db.rows("SELECT \(Self.fileColumns) FROM file WHERE id = ?", [.text(id)], Self.fileRow).first
    }

    private static let fileColumns = "id, stored_as, name, mime, size, sha256, long_side, about, upload"

    private static func fileRow(_ row: SQLiteFile.Row) throws -> File {
        guard let id = row.text(0), let storedAs = row.text(1), let name = row.text(2), let mime = row.text(3),
              let size = row.integer(4), let sha = row.text(5), UUID(uuidString: storedAs) != nil else { throw Failure.damaged }
        return File(id: id, storedAs: storedAs, name: name, mime: mime, size: Int(size), sha256: sha,
                    longSide: row.integer(6).map(Int.init), about: row.blob(7), upload: row.blob(8))
    }

    func insert(_ file: NewFile, storedAs name: String, ownedBy owner: Owner, at position: Int, in db: SQLiteFile) throws {
        try beforeDiskChange(.beforeRows)
        try db.run("""
            INSERT INTO file (id, draft, message, position, stored_as, name, mime, size, sha256, long_side, about)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(file.id)] + owner.bindings + [.integer(Int64(position))] + fields(file, storedAs: name))
    }

    private func fields(_ file: NewFile, storedAs name: String) -> [SQLiteFile.Value] {
        [.text(name), .text(file.name), .text(file.mime), .integer(Int64(file.size)), .text(file.sha256),
         file.longSide.map { .integer(Int64($0)) } ?? .null, file.about.map(SQLiteFile.Value.blob) ?? .null]
    }

    func url(for name: String) -> URL { fileDirectory.appending(path: name) }
    func thumbnail(for name: String) -> URL { url(for: name).appendingPathExtension("thumb") }

    func saveBytes(_ file: NewFile, onlyLink: Bool = false) throws -> String {
        if case .stored(let name) = file.bytes {
            guard UUID(uuidString: name) != nil, Self.size(of: url(for: name)) == file.size else { throw Failure.missingFile }
            return name
        }
        let name = UUID().uuidString
        let destination = url(for: name)
        try save(file.bytes, to: destination, onlyLink: onlyLink)
        guard Self.size(of: destination) == file.size else { throw Failure.missingFile }
        return name
    }

    @discardableResult
    func save(_ bytes: Bytes, to destination: URL, onlyLink: Bool = false, optional: Bool = false) throws -> Bool {
        try beforeDiskChange(.beforeFile)
        do {
            try writeBytes(bytes, to: destination, onlyLink: onlyLink)
        } catch {
            guard optional, !Self.isLocked(error) else { throw error }
            // A thumbnail can be generated again. Failure to save it must
            // not cost the person the original photo or their words.
            try? Self.removeIfPresent(destination)
            return false
        }
        try beforeDiskChange(.afterFile)
        return true
    }

    private func writeBytes(_ bytes: Bytes, to destination: URL, onlyLink: Bool) throws {
        switch bytes {
        case let .file(file):
            do { try FileManager.default.linkItem(at: file.url, to: destination) }
            catch {
                guard !onlyLink else { throw error }
                try ChatAttachmentFile.checkSpace(for: file.byteCount, in: fileDirectory)
                try FileManager.default.copyItem(at: file.url, to: destination)
            }
            try FileManager.default.setAttributes(Self.protection, ofItemAtPath: destination.path)
        case let .data(data):
            try ChatAttachmentFile.checkSpace(for: data.count, in: fileDirectory)
            try data.write(to: destination, options: .completeFileProtectionUntilFirstUserAuthentication)
        case .stored: throw Failure.missingFile
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        try handle.synchronize()
        try Self.syncDirectory(fileDirectory)
    }

    func mutate(_ body: (SQLiteFile, inout Set<String>) throws -> Void) -> Bool {
        let db: SQLiteFile
        var released: Set<String> = []
        do {
            db = try open()
            try db.transaction {
                try body(db, &released)
                try beforeDiskChange(.beforeCommit)
            }
        } catch {
            // A failed commit does not license deleting anything that may be
            // named by a row. The launch sweep deals with unclaimed files.
            Self.log.error("Couldn't save stored writing: \(Self.reason(error), privacy: .public)")
            return false
        }
        do {
            try beforeDiskChange(.afterCommit)
            try removeReleased(released, in: db)
        } catch { Self.log.error("Couldn't finish cleaning up stored writing: \(Self.reason(error), privacy: .public)") }
        return true
    }

    private func removeReleased(_ released: Set<String>, in db: SQLiteFile) throws {
        for name in released.sorted() where try db.rows("SELECT 1 FROM file WHERE stored_as = ? LIMIT 1", [.text(name)], { _ in true }).isEmpty {
            try beforeDiskChange(.beforeRemove)
            withoutReaders {
                try? Self.removeIfPresent(url(for: name))
                try? Self.removeIfPresent(thumbnail(for: name))
            }
            try beforeDiskChange(.afterRemove)
        }
    }

    func removeAbandonedFiles(in db: SQLiteFile) {
        guard let named = try? Set(db.rows("SELECT DISTINCT stored_as FROM file") { $0.text(0) ?? "" }),
              let candidates = try? Self.contents(of: fileDirectory) else { return }
        let yesterday = Date().addingTimeInterval(-86_400)
        for candidate in candidates {
            let name = candidate.pathExtension == "thumb" ? candidate.deletingPathExtension().lastPathComponent : candidate.lastPathComponent
            guard !named.contains(name), let values = try? candidate.resourceValues(forKeys: [.contentModificationDateKey]),
                  let changed = values.contentModificationDate, changed < yesterday else { continue }
            try? Self.removeIfPresent(candidate)
        }
    }

    static func size(of url: URL) -> Int? { try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
}
