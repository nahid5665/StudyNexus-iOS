import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct SQLiteError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public enum SQLArg {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public static func text(_ value: String?) -> SQLArg { value.map { .text($0) } ?? .null }
    public static func int(_ value: Int?) -> SQLArg { value.map { .int(Int64($0)) } ?? .null }
    public static func int64(_ value: Int64?) -> SQLArg { value.map { .int($0) } ?? .null }
    public static func bool(_ value: Bool) -> SQLArg { .int(value ? 1 : 0) }
    public static func boolOrNull(_ value: Bool?) -> SQLArg { value.map { .int($0 ? 1 : 0) } ?? .null }
    public static func double(_ value: Double?) -> SQLArg { value.map { .double($0) } ?? .null }
}

public enum SQLStored {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

/// Materialised row (safe after the statement is finalised).
public struct Row {
    let cols: [String: SQLStored]
    public let order: [String]

    public func stored(_ key: String) -> SQLStored? { cols[key] }
    public var columnNames: [String] { order }

    public func string(_ key: String) -> String? {
        switch cols[key] {
        case .text(let s)?: return s
        case .int(let i)?: return String(i)
        case .double(let d)?: return String(d)
        default: return nil
        }
    }

    public func int(_ key: String) -> Int {
        switch cols[key] {
        case .int(let i)?: return Int(i)
        case .double(let d)?: return Int(d)
        case .text(let s)?: return Int(s) ?? 0
        default: return 0
        }
    }

    public func int64(_ key: String) -> Int64 {
        switch cols[key] {
        case .int(let i)?: return i
        case .double(let d)?: return Int64(d)
        default: return 0
        }
    }

    public func double(_ key: String) -> Double {
        switch cols[key] {
        case .double(let d)?: return d
        case .int(let i)?: return Double(i)
        default: return 0
        }
    }

    public func bool(_ key: String) -> Bool { int(key) != 0 }
    public func isNull(_ key: String) -> Bool {
        if case .none = cols[key] { return true }
        if case .null? = cols[key] { return true }
        return false
    }
    public func has(_ key: String) -> Bool { cols[key] != nil }
}

/// Minimal SQLite wrapper over the system library (no third-party dependency).
public final class Database {
    private var handle: OpaquePointer?
    private let queue: DispatchQueue
    public let path: String

    public init(path: String) throws {
        self.path = path
        self.queue = DispatchQueue(label: "app.studynexus.db.\(UUID().uuidString)")
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open database"
            sqlite3_close(db)
            throw SQLiteError(msg)
        }
        self.handle = db
        try queue.sync {
            try exec("PRAGMA foreign_keys = ON")
            try exec("PRAGMA journal_mode = WAL")
            try exec("PRAGMA busy_timeout = 5000")
        }
    }

    deinit {
        if let handle = handle { sqlite3_close(handle) }
    }

    // MARK: Transactions / serialisation

    @discardableResult
    public func write<T>(_ body: (Database) throws -> T) throws -> T {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                let result = try body(self)
                try exec("COMMIT")
                return result
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    public func read<T>(_ body: (Database) throws -> T) throws -> T {
        try queue.sync { try body(self) }
    }

    // MARK: Statement helpers (call inside read/write)

    public func exec(_ sql: String) throws {
        guard let handle = handle else { throw SQLiteError("Database is closed") }
        var errmsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errmsg) != SQLITE_OK {
            let msg = errmsg.map { String(cString: $0) } ?? "SQL error"
            sqlite3_free(errmsg)
            throw SQLiteError(msg)
        }
    }

    public func run(_ sql: String, _ args: [SQLArg] = []) throws {
        _ = try query(sql, args)
    }

    public func query(_ sql: String, _ args: [SQLArg] = []) throws -> [Row] {
        guard let handle = handle else { throw SQLiteError("Database is closed") }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(handle))
            sqlite3_finalize(stmt)
            throw SQLiteError("\(msg) — \(sql.prefix(120))")
        }
        defer { sqlite3_finalize(stmt) }
        guard let statement = stmt else { return [] }
        for (offset, arg) in args.enumerated() {
            let idx = Int32(offset + 1)
            switch arg {
            case .null:
                sqlite3_bind_null(statement, idx)
            case .int(let v):
                sqlite3_bind_int64(statement, idx, v)
            case .double(let v):
                sqlite3_bind_double(statement, idx, v)
            case .text(let v):
                v.withCString { ptr in
                    _ = sqlite3_bind_text(statement, idx, ptr, -1, SQLITE_TRANSIENT)
                }
            case .blob(let data):
                data.withUnsafeBytes { raw in
                    _ = sqlite3_bind_blob(statement, idx, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
                }
            }
        }
        var rows: [Row] = []
        let colCount = sqlite3_column_count(statement)
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                var cols: [String: SQLStored] = [:]
                var order: [String] = []
                for i in 0..<colCount {
                    guard let namePtr = sqlite3_column_name(statement, i) else { continue }
                    let name = String(cString: namePtr)
                    order.append(name)
                    switch sqlite3_column_type(statement, i) {
                    case SQLITE_INTEGER:
                        cols[name] = .int(sqlite3_column_int64(statement, i))
                    case SQLITE_FLOAT:
                        cols[name] = .double(sqlite3_column_double(statement, i))
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(statement, i) {
                            cols[name] = .text(String(cString: ptr))
                        } else {
                            cols[name] = .null
                        }
                    case SQLITE_BLOB:
                        let count = Int(sqlite3_column_bytes(statement, i))
                        if let ptr = sqlite3_column_blob(statement, i), count > 0 {
                            cols[name] = .blob(Data(bytes: ptr, count: count))
                        } else {
                            cols[name] = .blob(Data())
                        }
                    default:
                        cols[name] = .null
                    }
                }
                rows.append(Row(cols: cols, order: order))
            } else if step == SQLITE_DONE {
                break
            } else {
                let msg = String(cString: sqlite3_errmsg(handle))
                throw SQLiteError(msg)
            }
        }
        return rows
    }

    public var lastInsertRowId: Int64 {
        guard let handle = handle else { return 0 }
        return sqlite3_last_insert_rowid(handle)
    }

    public var changes: Int {
        guard let handle = handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }

    /// `INSERT [OR conflict] INTO table (cols…) VALUES (…)`.
    public func insertRow(_ table: String, _ values: [(String, SQLArg)], conflict: String? = nil) throws {
        guard !values.isEmpty else { return }
        let cols = values.map { $0.0 }.joined(separator: ", ")
        let marks = Array(repeating: "?", count: values.count).joined(separator: ", ")
        let verb = conflict.map { "INSERT OR \($0)" } ?? "INSERT"
        try run("\(verb) INTO \(table) (\(cols)) VALUES (\(marks))", values.map { $0.1 })
    }

    /// `UPDATE [OR conflict] table SET col = ?, … WHERE …`.
    public func updateRow(_ table: String, _ values: [(String, SQLArg)], whereClause: String, whereArgs: [SQLArg] = [], conflict: String? = nil) throws {
        guard !values.isEmpty else { return }
        let sets = values.map { "\($0.0) = ?" }.joined(separator: ", ")
        let verb = conflict.map { "UPDATE OR \(conflict)" } ?? "UPDATE"
        try run("\(verb) \(table) SET \(sets) WHERE \(whereClause)", values.map { $0.1 } + whereArgs)
    }

    /// Splits a migration script into statements (drops `--` comment lines, splits on `;`).
    public static func splitStatements(_ sql: String) -> [String] {
        let lines = sql.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("--") }
        return lines.joined(separator: "\n")
            .components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// SQLite-backed app database with the desktop-compatible schema (migrations 0001-0009).
public final class StudyNexusDatabase {
    public let db: Database

    public init(path: String) throws {
        self.db = try Database(path: path)
        try migrate()
        try ensureDefaultSettings()
    }

    public static func defaultPath() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("StudyNexus", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("studynexus.db").path
    }

    public static func inMemory() throws -> StudyNexusDatabase {
        try StudyNexusDatabase(path: ":memory:")
    }

    private func migrate() throws {
        let current: Int = try db.read { d in
            let rows = try d.query("PRAGMA user_version")
            return rows.first?.int("user_version") ?? 0
        }
        for migration in SchemaMigrations.migrations where migration.version > current {
            try db.write { d in
                for stmt in Database.splitStatements(migration.sql) {
                    try d.exec(stmt)
                }
                try d.exec("PRAGMA user_version = \(migration.version)")
            }
        }
    }

    private func ensureDefaultSettings() throws {
        try db.write { d in
            let rows = try d.query("SELECT COUNT(*) AS c FROM settings")
            let count = rows.first?.int("c") ?? 0
            if count == 0 {
                let now = IsoTime.now()
                let tz = StreakEngine.validateTimezone(TimeZone.current.identifier)
                try d.run(
                    "INSERT INTO settings (id, timezone, created_at, updated_at) VALUES (?, ?, ?, ?)",
                    [.text(UUID().uuidString), .text(tz), .text(now), .text(now)]
                )
            }
        }
    }
}
