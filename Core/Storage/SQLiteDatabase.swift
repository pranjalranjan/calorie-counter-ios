import Foundation
import SQLite3

public enum SQLiteError: LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .executionFailed(let msg): return "SQLite execution failed: \(msg)"
        }
    }
}

public enum SQLiteValue: Sendable {
    case text(String)
    case integer(Int64)
    case double(Double)
    case blob(Data)
    case null

    public static func int(_ value: Int) -> SQLiteValue { .integer(Int64(value)) }
    public static func bool(_ value: Bool) -> SQLiteValue { .integer(value ? 1 : 0) }
    public static func optionalText(_ value: String?) -> SQLiteValue {
        value.map { .text($0) } ?? .null
    }
    public static func optionalDouble(_ value: Double?) -> SQLiteValue {
        value.map { .double($0) } ?? .null
    }
    public static func optionalBlob(_ value: Data?) -> SQLiteValue {
        value.map { .blob($0) } ?? .null
    }
}

public struct SQLiteRow {
    private let stmt: OpaquePointer

    fileprivate init(stmt: OpaquePointer) {
        self.stmt = stmt
    }

    public func isNull(at index: Int32) -> Bool {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
    }

    public func string(at index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    public func optionalString(at index: Int32) -> String? {
        guard !isNull(at: index), let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    public func int64(at index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    public func int(at index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    public func bool(at index: Int32) -> Bool {
        sqlite3_column_int64(stmt, index) != 0
    }

    public func double(at index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    public func optionalDouble(at index: Int32) -> Double? {
        isNull(at: index) ? nil : sqlite3_column_double(stmt, index)
    }

    public func blob(at index: Int32) -> Data? {
        guard !isNull(at: index) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        guard byteCount > 0, let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: byteCount)
    }
}

/// Zero-dependency, thread-safe wrapper around Apple's built-in libsqlite3 (with FTS5 support).
public final class SQLiteDatabase: @unchecked Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var db: OpaquePointer?
    private let queue: DispatchQueue
    private let queueSpecificKey = DispatchSpecificKey<UInt8>()

    public init(path: String, readOnly: Bool = false) throws {
        self.queue = DispatchQueue(label: "com.personal.caloriecounter.sqlite.\(UUID().uuidString)")
        self.queue.setSpecific(key: queueSpecificKey, value: 1)

        var handle: OpaquePointer?
        let flags = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)

        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.openFailed(msg)
        }
        self.db = opened
        sqlite3_busy_timeout(opened, 5_000)

        if !readOnly {
            try execute("PRAGMA foreign_keys = ON;")
            try execute("PRAGMA journal_mode = WAL;")
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func syncOnQueue<T>(_ block: () throws -> T) throws -> T {
        if DispatchQueue.getSpecific(key: queueSpecificKey) != nil {
            return try block()
        }
        return try queue.sync(execute: block)
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    public func execute(_ sql: String) throws {
        try syncOnQueue {
            guard let db else { throw SQLiteError.executionFailed("Database closed") }
            var errMsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
            if rc != SQLITE_OK {
                let message = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
                if let errMsg { sqlite3_free(errMsg) }
                throw SQLiteError.executionFailed(message)
            }
        }
    }

    public func run(_ sql: String, bindings: [SQLiteValue] = []) throws {
        try syncOnQueue {
            let stmt = try prepare(sql, bindings: bindings)
            defer { sqlite3_finalize(stmt) }
            let rc = sqlite3_step(stmt)
            if rc != SQLITE_DONE && rc != SQLITE_ROW {
                throw SQLiteError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func query<T>(
        _ sql: String,
        bindings: [SQLiteValue] = [],
        map: (SQLiteRow) throws -> T
    ) throws -> [T] {
        try syncOnQueue {
            let stmt = try prepare(sql, bindings: bindings)
            defer { sqlite3_finalize(stmt) }
            var results: [T] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(try map(SQLiteRow(stmt: stmt)))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteError.stepFailed(lastErrorMessage())
                }
            }
            return results
        }
    }

    public func inTransaction<T>(_ block: () throws -> T) throws -> T {
        try syncOnQueue {
            try execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let result = try block()
                try execute("COMMIT TRANSACTION;")
                return result
            } catch {
                try? execute("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    private func prepare(_ sql: String, bindings: [SQLiteValue]) throws -> OpaquePointer {
        guard let db else { throw SQLiteError.prepareFailed("Database closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw SQLiteError.prepareFailed("\(lastErrorMessage()) | SQL: \(sql)")
        }

        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let s):
                sqlite3_bind_text(prepared, index, s, -1, Self.sqliteTransient)
            case .integer(let i):
                sqlite3_bind_int64(prepared, index, i)
            case .double(let d):
                sqlite3_bind_double(prepared, index, d)
            case .blob(let data):
                data.withUnsafeBytes { rawBuf in
                    sqlite3_bind_blob(prepared, index, rawBuf.baseAddress, Int32(data.count), Self.sqliteTransient)
                }
            case .null:
                sqlite3_bind_null(prepared, index)
            }
        }
        return prepared
    }
}
