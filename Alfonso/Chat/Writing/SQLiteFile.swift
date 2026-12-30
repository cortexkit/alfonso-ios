import Foundation
import SQLite3

/// A connection confined to the queue (or synchronous read) that opened it.
final class SQLiteFile {
    static let readOnly = SQLITE_OPEN_READONLY
    static let readWrite = SQLITE_OPEN_READWRITE
    static let create = SQLITE_OPEN_CREATE

    enum Value {
        case null, text(String), integer(Int64), blob(Data)
    }

    struct Failure: Error {
        let code: Int32
        let detail: String

        var isBusy: Bool { code & 0xff == SQLITE_BUSY }
        var isDamaged: Bool {
            let primary = code & 0xff
            return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ column: Int32) -> String? {
            guard let bytes = sqlite3_column_text(statement, column) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: length(column)), as: UTF8.self)
        }

        func integer(_ column: Int32) -> Int64? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
            return sqlite3_column_int64(statement, column)
        }

        func blob(_ column: Int32) -> Data? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
            guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: bytes, count: length(column))
        }

        /// As it's stored, for a copy.
        func value(_ column: Int32) -> Value {
            switch sqlite3_column_type(statement, column) {
            case SQLITE_INTEGER: integer(column).map(Value.integer) ?? .null
            case SQLITE_TEXT: text(column).map(Value.text) ?? .null
            case SQLITE_BLOB: blob(column).map(Value.blob) ?? .null
            default: .null
            }
        }

        private func length(_ column: Int32) -> Int {
            Int(sqlite3_column_bytes(statement, column))
        }
    }

    private let connection: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL, flags: Int32) throws {
        var opened: OpaquePointer?
        let protection = SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        let code = sqlite3_open_v2(url.path, &opened, flags | SQLITE_OPEN_NOMUTEX | protection, nil)
        guard code == SQLITE_OK, let opened else {
            let error = Self.failure(code, opened)
            sqlite3_close(opened)
            throw error
        }
        connection = opened
        // Another connection of this app can hold a lock for a moment, for example while it opens. Without this, SQLite refuses at once.
        sqlite3_busy_timeout(opened, 500)
    }

    deinit { sqlite3_close(connection) }

    var changedRows: Int { Int(sqlite3_changes(connection)) }

    func passiveCheckpoint() throws {
        try check(sqlite3_wal_checkpoint_v2(connection, "main", SQLITE_CHECKPOINT_PASSIVE, nil, nil))
    }

    func observeWAL(_ callback: @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?, UnsafePointer<CChar>?, Int32) -> Int32,
                    context: UnsafeMutableRawPointer) {
        sqlite3_wal_hook(connection, callback, context)
    }

    /// `each` keeps what it has got from the rows before one that can't be read.
    func run(_ sql: String, _ arguments: [Value] = [], each: (Row) throws -> Void = { _ in }) throws {
        try eachRow(sql, arguments, each)
    }

    func rows<T>(_ sql: String, _ arguments: [Value] = [], _ read: (Row) throws -> T) throws -> [T] {
        var result: [T] = []
        try eachRow(sql, arguments) { try result.append(read($0)) }
        return result
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try transaction(startingWith: "BEGIN IMMEDIATE", body)
    }

    func snapshot<T>(_ body: () throws -> T) throws -> T {
        try transaction(startingWith: "BEGIN", body)
    }

    private func transaction<T>(startingWith begin: String, _ body: () throws -> T) throws -> T {
        try run(begin)
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func eachRow(_ sql: String, _ arguments: [Value], _ read: (Row) throws -> Void) throws {
        var prepared: OpaquePointer?
        try check(sqlite3_prepare_v2(connection, sql, -1, &prepared, nil))
        guard let prepared else { throw Self.failure(SQLITE_MISUSE, connection) }
        defer { sqlite3_finalize(prepared) }
        guard arguments.count == sqlite3_bind_parameter_count(prepared) else {
            throw Self.failure(SQLITE_RANGE, connection)
        }
        for (index, value) in arguments.enumerated() {
            try bind(value, to: prepared, at: Int32(index + 1))
        }
        while true {
            let code = sqlite3_step(prepared)
            switch code {
            case SQLITE_DONE: return
            case SQLITE_ROW: try read(Row(statement: prepared))
            default: throw Self.failure(code, connection)
            }
        }
    }

    private func bind(_ value: Value, to statement: OpaquePointer, at index: Int32) throws {
        let code: Int32
        switch value {
        case .null:
            code = sqlite3_bind_null(statement, index)
        case .integer(let number):
            code = sqlite3_bind_int64(statement, index, number)
        case .text(let string):
            code = string.withCString {
                sqlite3_bind_text64(statement, index, $0, UInt64(string.utf8.count), Self.transient, UInt8(SQLITE_UTF8))
            }
        case .blob(let data):
            if data.isEmpty {
                code = sqlite3_bind_zeroblob(statement, index, 0)
            } else {
                code = data.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64($0.count), Self.transient)
                }
            }
        }
        try check(code)
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Self.failure(code, connection) }
    }

    private static func failure(_ code: Int32, _ connection: OpaquePointer?) -> Failure {
        let description = connection.flatMap { sqlite3_errmsg($0) } ?? sqlite3_errstr(code)
        return Failure(code: code, detail: description.map { String(cString: $0) } ?? "SQLite error")
    }
}
