import Darwin
import Foundation
import os
import Synchronization

enum Stored<Value> {
    case value(Value)
    case locked
    case unavailable
}

extension Stored: Sendable where Value: Sendable {}

/// Words which have not reached a computer. Only the writer queue opens a
/// connection that can modify them. Read transactions may overlap a write.
final class WrittenStore: @unchecked Sendable {
    typealias Place = UnsentDraftStore.Key

    enum Failure: Error {
        case locked, newerVersion, damaged, missingFile, stopped
    }

    enum Step: Sendable {
        case beforeFile, afterFile, beforeRows, beforeCommit, afterCommit, beforeRemove, afterRemove
    }

    private enum Readiness { case unopened, ready, locked, stopped }

    private static let version = 1
    static let log = Logger(subsystem: "com.cortexkit.alfonso", category: "WrittenStore")
    static var protection: [FileAttributeKey: Any] { [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication] }

    let directory: URL
    let legacy: URL?
    let beforeDiskChange: @Sendable (Step) throws -> Void
    var fileDirectory: URL { directory.appending(path: "files", directoryHint: .isDirectory) }
    var database: URL { directory.appending(path: "written.sqlite") }

    private let protectedDataAvailable: Mutex<Bool>
    private let writer = DispatchQueue(label: "Alfonso.Written.writer", qos: .userInitiated)
    private let checkpointer = DispatchQueue(label: "Alfonso.Written.checkpoint", qos: .utility)
    // Protects both readiness and the interval in which a reader links bytes
    // it has just seen in SQLite. The writer only takes it to unlink bytes.
    private let reading = Mutex<Readiness>(.unopened)
    private var connection: SQLiteFile?
    private var checkpointPending = false
    /// What could be read of a damaged store is here, and perhaps not all of it could.
    private let wasDamaged = Mutex(false)
    private var pageSize = 4096
    private var walPages: Int32 = 0

    init(directory: URL, legacy: URL? = nil, protectedDataAvailable: Bool = true,
         beforeDiskChange: @escaping @Sendable (Step) throws -> Void = { _ in }) {
        self.directory = directory
        self.legacy = legacy
        self.protectedDataAvailable = Mutex(protectedDataAvailable)
        self.beforeDiskChange = beforeDiskChange
    }

    func prepare() async -> Stored<Bool> {
        await onWriter { self.result { _ = try self.open(); return true } }
    }

    /// True once after a damaged store was found: words and files in it can be missing now.
    func hasJustBeenDamaged() -> Bool {
        wasDamaged.withLock { was in
            defer { was = false }
            return was
        }
    }

    func protectedDataChanged(available: Bool) {
        protectedDataAvailable.withLock { $0 = available }
        if available { reading.withLock { if $0 == .locked { $0 = .unopened } } }
    }

    func checkpoint() async {
        await onWriter { self.scheduleCheckpoint() }
    }

    /// Also used when leaving the account. Close SQLite before removing the
    /// directory so an open connection cannot recreate a journal there.
    func erase() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
            writer.async {
                do {
                    try self.reading.withLock { state in
                        state = .stopped
                        self.checkpointer.sync {}
                        self.connection = nil
                        if let legacy = self.legacy { try Self.removeIfPresent(legacy) }
                        for location in [self.directory] + (try Self.recoveredDirectories(for: self.directory)) {
                            try Self.removeIfPresent(location)
                        }
                        state = .unopened
                    }
                    reply.resume()
                } catch { reply.resume(throwing: error) }
            }
        }
    }

    static func recoveredDirectories(for directory: URL) throws -> [URL] {
        let parent = directory.deletingLastPathComponent()
        return try contents(of: parent).filter { isRecovered($0, for: directory) }
    }

    static func isRecovered(_ location: URL, for directory: URL) -> Bool {
        location.lastPathComponent.hasPrefix(directory.lastPathComponent + ".unreadable-")
    }

    func onWriter<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { reply in writer.async { reply.resume(returning: body()) } }
    }

    func read<T: Sendable>(_ body: @Sendable (SQLiteFile) throws -> T) -> Stored<T> {
        // Only the first reader may wait for initial recovery or migration.
        // Once ready, even an active write transaction does not hold up reads.
        if reading.withLock({ $0 }) == .unopened {
            let prepared = writer.sync { result { _ = try open() } }
            switch prepared {
            case .value: break
            case .locked: return .locked
            case .unavailable: return .unavailable
            }
        }
        return reading.withLock { state in
            switch state {
            case .ready: result {
                let db = try SQLiteFile(database, flags: SQLiteFile.readOnly)
                return try db.snapshot { try body(db) }
            }
            case .locked: .locked
            case .unopened, .stopped: .unavailable
            }
        }
    }

    func result<T>(_ work: () throws -> T) -> Stored<T> {
        do { return .value(try work()) } catch {
            if Self.isLocked(error) { return .locked }
            Self.log.error("Couldn't access stored writing: \(Self.reason(error), privacy: .public)")
            return .unavailable
        }
    }

    func open() throws -> SQLiteFile {
        dispatchPrecondition(condition: .onQueue(writer))
        if let connection { return connection }
        guard reading.withLock({ $0 }) != .stopped else { throw Failure.stopped }
        do {
            var damaged: URL?
            do {
                try inspectExistingDatabase()
            } catch let error where Self.isDamaged(error) {
                // Keep the database, sidecars and every file they may name in
                // one rename, before creating anything at that path again.
                let beside = directory.deletingLastPathComponent()
                let recovered = beside.appending(path: directory.lastPathComponent + ".unreadable-" + UUID().uuidString)
                try FileManager.default.moveItem(at: directory, to: recovered)
                try Self.syncDirectory(beside)
                damaged = recovered
            }
            try Self.makeProtectedDirectory(directory)
            try Self.makeProtectedDirectory(fileDirectory)
            let database = try SQLiteFile(database, flags: SQLiteFile.readWrite | SQLiteFile.create)
            try configure(database)
            if let damaged {
                salvage(damaged, into: database)
                wasDamaged.withLock { $0 = true }
            }
            try migrateDrafts(into: database)
            connection = database
            reading.withLock { $0 = .ready }
            walDidWrite(pages: walPages)
            removeAbandonedFiles(in: database)
            return database
        } catch {
            if Self.isLocked(error) { reading.withLock { $0 = .locked } }
            throw error
        }
    }

    /// Takes over everything that can still be read. Often only one page of a database is damaged, or an index.
    private func salvage(_ damaged: URL, into db: SQLiteFile) {
        guard let old = try? SQLiteFile(damaged.appending(path: database.lastPathComponent), flags: SQLiteFile.readOnly) else {
            return Self.log.fault("Nothing can be read of a damaged store")
        }
        let oldFiles = damaged.appending(path: fileDirectory.lastPathComponent)
        var counts: [Int] = []
        // A message or a draft comes before the files that name it.
        for (table, columns) in [("message", 3), ("draft", 4), ("last_chat", 3), ("migration", 2), ("file", 12)] {
            var found: [Int64: [SQLiteFile.Value]] = [:]
            // SQLite stops at the damaged page, so the rows behind it are read from the other end.
            for order in ["ASC", "DESC"] {
                try? old.run("SELECT rowid, * FROM \(table) ORDER BY rowid \(order)") { row in
                    if let id = row.integer(0) { found[id] = (1...columns).map { row.value(Int32($0)) } }
                }
            }
            let places = Array(repeating: "?", count: columns).joined(separator: ", ")
            for (_, values) in found.sorted(by: { $0.key < $1.key }) {
                if table == "file", case let .text(name) = values[4], UUID(uuidString: name) != nil {
                    for name in [name, name + ".thumb"] { try? FileManager.default.linkItem(at: oldFiles.appending(path: name), to: url(for: name)) }
                }
                try? db.run("INSERT OR IGNORE INTO \(table) VALUES (\(places))", values)
            }
            counts.append(found.count)
        }
        Self.log.fault("Read from a damaged store: \(counts, privacy: .public)")
    }

    private func inspectExistingDatabase() throws {
        // File metadata remains visible when protected bytes cannot be read.
        // Never open with CREATE if an existing file cannot even be opened.
        do {
            let handle = try FileHandle(forReadingFrom: database)
            try handle.close()
        } catch let error where Self.isMissing(error) {
            guard protectedDataAvailable.withLock({ $0 }) else { throw Failure.locked }
            return
        }
        let existing = try SQLiteFile(database, flags: SQLiteFile.readOnly)
        let version = try existing.rows("PRAGMA user_version") { $0.integer(0) }.first ?? nil
        if let version, version > Self.version { throw Failure.newerVersion }
        guard try existing.rows("PRAGMA quick_check(1)", [], { $0.text(0) }) == ["ok"] else {
            throw Failure.damaged
        }
    }

    private func configure(_ db: SQLiteFile) throws {
        guard try writesAhead(db) else { throw Failure.damaged }
        try db.run("PRAGMA synchronous=FULL")
        try db.run("PRAGMA foreign_keys=ON")
        try db.run("PRAGMA wal_autocheckpoint=0")
        pageSize = try db.rows("PRAGMA page_size") { Int($0.integer(0) ?? 4096) }.first ?? 4096
        db.observeWAL({ context, _, _, pages in
            if let context { Unmanaged<WrittenStore>.fromOpaque(context).takeUnretainedValue().walDidWrite(pages: pages) }
            return 0
        }, context: Unmanaged.passUnretained(self).toOpaque())
        func isNew() throws -> Bool { try db.rows("PRAGMA user_version", [], { $0.integer(0) }) == [0] }
        if try isNew() {
            try db.transaction {
                // Another connection can have made the tables while this one waited for its turn.
                guard try isNew() else { return }
                try db.run("CREATE TABLE draft (place TEXT PRIMARY KEY, words TEXT NOT NULL, about TEXT, changed INTEGER NOT NULL)")
                try db.run("CREATE TABLE message (id TEXT PRIMARY KEY, record BLOB NOT NULL, about TEXT)")
                try db.run("""
                    CREATE TABLE file (id TEXT PRIMARY KEY, draft TEXT REFERENCES draft ON DELETE CASCADE,
                        message TEXT REFERENCES message ON DELETE CASCADE, position INTEGER NOT NULL, stored_as TEXT NOT NULL,
                        name TEXT NOT NULL, mime TEXT NOT NULL, size INTEGER NOT NULL, sha256 TEXT NOT NULL,
                        long_side INTEGER, about TEXT, upload BLOB, CHECK ((draft IS NULL) != (message IS NULL)))
                    """)
                try db.run("CREATE INDEX file_draft ON file(draft, position)")
                try db.run("CREATE INDEX file_message ON file(message, position)")
                try db.run("CREATE INDEX file_bytes ON file(stored_as)")
                try db.run("CREATE TABLE last_chat (computer TEXT, agent TEXT, chat TEXT NOT NULL, PRIMARY KEY (computer, agent))")
                try db.run("CREATE TABLE migration (name TEXT PRIMARY KEY, cleanup BLOB NOT NULL)")
                try db.run("PRAGMA user_version=\(Self.version)")
            }
        }
    }

    /// SQLite doesn't wait by itself while another connection is just making the same change to a new file.
    private func writesAhead(_ db: SQLiteFile) throws -> Bool {
        var tries = 1
        while true {
            do {
                return try db.rows("PRAGMA journal_mode=WAL", [], { $0.text(0) }) == ["wal"]
            } catch let failure as SQLiteFile.Failure where failure.isBusy && tries < 50 {
                tries += 1
                usleep(10_000)
            }
        }
    }

    private func walDidWrite(pages: Int32) {
        walPages = pages
        if Int(pages) * (pageSize + 24) > 1_048_576 { scheduleCheckpoint() }
    }

    private func scheduleCheckpoint() {
        guard connection != nil, !checkpointPending else { return }
        checkpointPending = true
        checkpointer.async { [self] in
            if let checkpoint = try? SQLiteFile(database, flags: SQLiteFile.readWrite) {
                try? checkpoint.passiveCheckpoint()
            }
            writer.async { self.checkpointPending = false }
        }
    }

    func withoutReaders(_ action: () -> Void) {
        reading.withLock { _ in action() }
    }

    /// For the log: which error it is, without a word of the person's.
    static func reason(_ error: any Error) -> String {
        if let failure = error as? SQLiteFile.Failure { return "SQLite \(failure.code)" }
        if let failure = error as? Failure { return "\(failure)" }
        let failure = error as NSError
        return "\(failure.domain) \(failure.code)"
    }

    static func isLocked(_ error: any Error) -> Bool {
        if case Failure.locked = error { return true }
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(failure.code) { return true }
        if failure.domain == NSCocoaErrorDomain, failure.code == CocoaError.fileReadNoPermission.rawValue { return true }
        return (failure.userInfo[NSUnderlyingErrorKey] as? any Error).map(isLocked) ?? false
    }

    private static func isMissing(_ error: any Error) -> Bool {
        let failure = error as NSError
        return (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOENT)) ||
            (failure.domain == NSCocoaErrorDomain && [CocoaError.fileReadNoSuchFile.rawValue, CocoaError.fileNoSuchFile.rawValue].contains(failure.code))
    }

    private static func isDamaged(_ error: any Error) -> Bool {
        switch error {
        // One from a newer build is whole, and that build can go on with it. This one has to leave it alone.
        case Failure.damaged: true
        case let failure as SQLiteFile.Failure: failure.isDamaged
        default: false
        }
    }

    static func makeProtectedDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
        var excluded = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
    }

    static func syncDirectory(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func contents(of folder: URL) throws -> [URL] {
        do { return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        catch CocoaError.fileNoSuchFile { return [] }
    }

    static func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}
