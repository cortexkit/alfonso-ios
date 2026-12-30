import Foundation
import os

extension WrittenStore {
    enum Origin: Sendable {
        case message(String)
        case new([NewFile])
    }

    enum MessageChange: Sendable {
        /// `draft` is what stands in the field's draft once this message has left it. `brought` is the id under which something else has
        /// kept it so far, and stays known here (``hasTaken(_:)``).
        case begin(id: String, record: Data, about: Data?, files: [String], from: Origin, draft: DraftChange?, brought: String? = nil)
        case keep(id: String, record: Data)
        case bare(id: String, record: Data)
        /// `draft` has the words and the files of the message by now.
        case handBack(id: String, record: Data, draft: DraftChange)
        case forget(id: String)
    }

    typealias Message = (id: String, record: Data, about: Data?)
    private static let signposts = OSSignposter(subsystem: "com.cortexkit.alfonso", category: "WrittenStore")

    func write(_ changes: [MessageChange]) async -> Bool {
        let begins = changes.contains { if case .begin = $0 { true } else { false } }
        let interval = begins ? Self.signposts.beginInterval("Begin written message") : nil
        defer { if let interval { Self.signposts.endInterval("Begin written message", interval) } }
        return await onWriter {
            self.mutate { db, released in
                for change in changes {
                    switch change {
                    case let .begin(id, record, about, files, origin, draft, brought):
                        try self.begin(id, record: record, about: about, taking: files, from: origin, in: db)
                        if let brought {
                            try db.run("INSERT OR IGNORE INTO migration (name, cleanup) VALUES (?, ?)", [.text(Self.taken(brought)), .blob(Data())])
                        }
                        if let draft { try self.write(draft, in: db, released: &released) }
                    case let .keep(id, record):
                        try self.keep(id, record: record, in: db)
                    case let .bare(id, record):
                        try self.keep(id, record: record, in: db)
                        try self.beforeDiskChange(.beforeRows)
                        try db.run("UPDATE message SET about = NULL WHERE id = ?", [.text(id)])
                        try self.removeFiles(of: .message(id), in: db, released: &released)
                    case let .handBack(id, record, draft):
                        try self.keep(id, record: record, in: db)
                        try self.write(draft, in: db, released: &released)
                        try self.removeFiles(of: .message(id), in: db, released: &released)
                    case let .forget(id):
                        released.formUnion(try self.files(of: .message(id), in: db).map(\.storedAs))
                        try self.beforeDiskChange(.beforeRows)
                        try db.run("DELETE FROM message WHERE id = ?", [.text(id)])
                    }
                }
            }
        }
    }

    /// Whether a message from somewhere else has been taken over, however long ago. The rules forget the id of one that has arrived after two
    /// days. If its other copy couldn't be deleted, it would come in as a new one after that, and arrive twice.
    func hasTaken(_ brought: String) async -> Bool {
        let known = await onWriter {
            self.result { try !self.open().rows("SELECT 1 FROM migration WHERE name = ?", [.text(Self.taken(brought))]) { _ in true }.isEmpty }
        }
        if case .value(true) = known { return true } else { return false }
    }

    private static func taken(_ brought: String) -> String { "taken:" + brought }

    func messages() async -> Stored<[Message]> {
        await onWriter {
            self.result {
                try self.open().rows("SELECT id, record, about FROM message ORDER BY rowid") { row in
                    guard let id = row.text(0), let record = row.blob(1) else { throw Failure.damaged }
                    return (id, record, row.blob(2))
                }
            }
        }
    }

    private func begin(_ id: String, record: Data, about: Data?, taking ids: [String], from origin: Origin, in db: SQLiteFile) throws {
        guard Set(ids).count == ids.count else { throw Failure.missingFile }
        try beforeDiskChange(.beforeRows)
        try db.run("INSERT INTO message (id, record, about) VALUES (?, ?, ?)",
                   [.text(id), .blob(record), about.map(SQLiteFile.Value.blob) ?? .null])
        switch origin {
        case .message(let other):
            try transfer(ids, from: .message(other), to: .message(id), in: db)
        case .new(let newFiles):
            guard newFiles.count == ids.count, Set(newFiles.map(\.id)) == Set(ids) else { throw Failure.missingFile }
            let byID = Dictionary(uniqueKeysWithValues: newFiles.map { ($0.id, $0) })
            for (position, fileID) in ids.enumerated() {
                guard let file = byID[fileID] else { throw Failure.missingFile }
                try insert(file, storedAs: saveBytes(file), ownedBy: .message(id), at: position, in: db)
            }
        }
    }

    private func keep(_ id: String, record: Data, in db: SQLiteFile) throws {
        try beforeDiskChange(.beforeRows)
        try db.run("UPDATE message SET record = ? WHERE id = ?", [.blob(record), .text(id)])
        guard db.changedRows == 1 else { throw Failure.missingFile }
    }

    private func transfer(_ ids: [String], from source: Owner, to destination: Owner, in db: SQLiteFile) throws {
        guard !ids.isEmpty else { return }
        let available = Dictionary(uniqueKeysWithValues: try files(of: source, in: db).map { ($0.id, $0) })
        for (position, id) in ids.enumerated() {
            guard let file = available[id], Self.size(of: url(for: file.storedAs)) == file.size else { throw Failure.missingFile }
            try beforeDiskChange(.beforeRows)
            try db.run("UPDATE file SET draft = ?, message = ?, position = ? WHERE id = ?",
                       destination.bindings + [.integer(Int64(position)), .text(id)])
        }
    }

    func removeFiles(of owner: Owner, in db: SQLiteFile, released: inout Set<String>) throws {
        released.formUnion(try files(of: owner, in: db).map(\.storedAs))
        try beforeDiskChange(.beforeRows)
        try db.run("DELETE FROM file WHERE \(owner.clause)", [owner.key])
    }
}
